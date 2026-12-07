// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import CloudKit
import Foundation
import Observation
@preconcurrency import SQLite

enum CloudSyncError: LocalizedError, @unchecked Sendable {
    case notSignedIn
    case syncDisabled
    case encryptionFailed
    case decryptionFailed
    case networkError(Error)
    case quotaExceeded
    case recordNotFound
    case cloudPayloadTooLarge(Int)
    case fileURLNotSyncable
    case unknownError(Error)
    
    var errorDescription: String? {
        switch self {
        case .notSignedIn:
            return NSLocalizedString("未登录 iCloud 账户", comment: "Not signed in to iCloud")
        case .syncDisabled:
            return NSLocalizedString("iCloud 同步已禁用", comment: "iCloud sync disabled")
        case .encryptionFailed:
            return NSLocalizedString("数据加密失败", comment: "Data encryption failed")
        case .decryptionFailed:
            return NSLocalizedString("数据解密失败", comment: "Data decryption failed")
        case .networkError(let error):
            return String(
                format: NSLocalizedString("网络错误: %@", comment: "Network error"),
                error.localizedDescription
            )
        case .quotaExceeded:
            return NSLocalizedString("iCloud 存储空间已满", comment: "iCloud storage full")
        case .recordNotFound:
            return NSLocalizedString("记录未找到", comment: "Record not found")
        case .cloudPayloadTooLarge(let bytes):
            return String(
                format: NSLocalizedString("云同步数据过大 (%@ bytes)", comment: "Cloud payload too large"),
                "\(bytes)"
            )
        case .fileURLNotSyncable:
            return NSLocalizedString("文件类剪贴板项无法在本地解析为可同步内容", comment: "file URL item cannot be synced")
        case .unknownError(let error):
            return String(
                format: NSLocalizedString("未知错误: %@", comment: "Unknown error"),
                error.localizedDescription
            )
        }
    }
}

@Observable
final class CloudSyncService: @unchecked Sendable {
    static let shared = CloudSyncService()

    private nonisolated final class CloudFetchAccumulator: @unchecked Sendable {
        private let lock = NSLock()
        private var allChanges: [CKRecord] = []
        private var deletedRecordIDs: [CKRecord.ID] = []
        private var batchError: Error?
        private var batchMoreComing = false
        private var batchToken: CKServerChangeToken?

        func beginBatch(previousToken: CKServerChangeToken?) {
            lock.lock()
            batchError = nil
            batchMoreComing = false
            batchToken = previousToken
            lock.unlock()
        }

        func appendChangedRecord(_ record: CKRecord) {
            lock.lock()
            allChanges.append(record)
            lock.unlock()
        }

        func appendDeletedRecordID(_ recordID: CKRecord.ID) {
            lock.lock()
            deletedRecordIDs.append(recordID)
            lock.unlock()
        }

        func setBatchToken(_ token: CKServerChangeToken) {
            lock.lock()
            batchToken = token
            lock.unlock()
        }

        func setBatchResult(token: CKServerChangeToken?, moreComing: Bool) {
            lock.lock()
            batchToken = token
            batchMoreComing = moreComing
            lock.unlock()
        }

        func setBatchError(_ error: Error) {
            lock.lock()
            batchError = error
            lock.unlock()
        }

        func batchSnapshot() -> (error: Error?, moreComing: Bool, token: CKServerChangeToken?) {
            lock.lock()
            defer { lock.unlock() }
            return (batchError, batchMoreComing, batchToken)
        }

        func changesSnapshot() -> (records: [CKRecord], deletedIDs: [CKRecord.ID]) {
            lock.lock()
            defer { lock.unlock() }
            return (allChanges, deletedRecordIDs)
        }
    }
    
    private let containerIdentifier = "iCloud.com.deck.clipboard"
    private let recordType = "ClipboardRecord"
    
    /// Immutable container, to avoid concurrent reads/writes of the same backing storage during lazy loading.
    private nonisolated let container: CKContainer
    
    private nonisolated var privateDatabase: CKDatabase {
        container.privateCloudDatabase
    }
    
    // MARK: - Sync State
    
    private(set) var isSyncing = false
    private(set) var lastSyncDate: Date?
    private(set) var syncError: CloudSyncError?
    private(set) var pendingUploadCount = 0

    private let tokenLock = NSLock()
    private var cachedServerChangeToken: CKServerChangeToken?
    private var hasLoadedServerChangeToken = false

    private var serverChangeToken: CKServerChangeToken? {
        get {
            tokenLock.lock()
            defer { tokenLock.unlock() }

            if hasLoadedServerChangeToken {
                return cachedServerChangeToken
            }

            guard let data = UserDefaults.standard.data(forKey: "cloudSyncServerChangeToken") else {
                hasLoadedServerChangeToken = true
                cachedServerChangeToken = nil
                return nil
            }
            do {
                let unarchiver = try NSKeyedUnarchiver(forReadingFrom: data)
                unarchiver.requiresSecureCoding = true
                defer { unarchiver.finishDecoding() }
                let token = unarchiver.decodeObject(of: CKServerChangeToken.self, forKey: NSKeyedArchiveRootObjectKey)
                cachedServerChangeToken = token
                hasLoadedServerChangeToken = true
                return token
            } catch {
                log.warn("Failed to decode iCloud change token: \(error.localizedDescription)")
                UserDefaults.standard.removeObject(forKey: "cloudSyncServerChangeToken")
                cachedServerChangeToken = nil
                hasLoadedServerChangeToken = true
                return nil
            }
        }
        set {
            tokenLock.lock()
            cachedServerChangeToken = newValue
            hasLoadedServerChangeToken = true
            tokenLock.unlock()

            if let token = newValue,
               let data = try? NSKeyedArchiver.archivedData(withRootObject: token, requiringSecureCoding: true) {
                UserDefaults.standard.set(data, forKey: "cloudSyncServerChangeToken")
            } else {
                UserDefaults.standard.removeObject(forKey: "cloudSyncServerChangeToken")
            }
        }
    }
    
    private var deviceId: String {
        if let existing = UserDefaults.standard.string(forKey: "cloudSyncDeviceId") {
            return existing
        }
        let newId = UUID().uuidString
        UserDefaults.standard.set(newId, forKey: "cloudSyncDeviceId")
        return newId
    }
    
    private var subscriptionSaved = false
    private let subscriptionID = "clipboard-changes"

    // MARK: - Upload Batching

    private nonisolated let uploadQueue = DispatchQueue(label: "deck.cloudsync.upload", qos: .utility)
    private nonisolated let fetchStateQueue = DispatchQueue(label: "deck.cloudsync.fetch-state")
    @ObservationIgnored private nonisolated(unsafe) var pendingRecords: [CKRecord.ID: CKRecord] = [:]
    @ObservationIgnored private nonisolated(unsafe) var pendingRecordOrder: [CKRecord.ID] = []
    @ObservationIgnored private nonisolated(unsafe) var pendingAssetFiles: [CKRecord.ID: [URL]] = [:]
    @ObservationIgnored private nonisolated(unsafe) var inFlightRecordIDs = Set<CKRecord.ID>()
    @ObservationIgnored private nonisolated(unsafe) var cancelledRecordIDs = Set<CKRecord.ID>()
    @ObservationIgnored private nonisolated(unsafe) var flushWorkItem: DispatchWorkItem?
    @ObservationIgnored private nonisolated(unsafe) var isFlushing = false
    /// Item ids waiting to be materialized into a `CKRecord` (`createRecord` runs just before flush, avoiding repeated encryption/temp file writes).
    @ObservationIgnored private nonisolated(unsafe) var pendingMaterializeItemIDs: [Int64] = []
    @ObservationIgnored private nonisolated(unsafe) var pendingMaterializeIDSet: Set<Int64> = []
    @ObservationIgnored private nonisolated(unsafe) var isMaterializingPendingSync = false
    private nonisolated let maxBatchSize = 50
    private nonisolated let flushDelay: TimeInterval = 2.0
    private nonisolated let lowPowerFlushDelay: TimeInterval = 5.0
    private let maxIncomingDirectBytes = 2 * 1024 * 1024 // 2MB
    private let maxIncomingAssetBytes = 25 * 1024 * 1024 // 25MB
    private let maxIncomingPreviewBytes = 512 * 1024 // 512KB
    private let maxIncomingSearchTextChars = 200_000
    private nonisolated static let inFlightUploadPersistKey = "cloudSyncInFlightUniqueIds"
    
    private init() {
        container = CKContainer(identifier: containerIdentifier)
    }
    
    // MARK: - Public API
    
    func initialize() async {
        guard DeckBuildFlags.isCloudSyncCompiledIn else { return }
        guard DeckUserDefaults.iCloudSyncEnabled else { return }
        
        do {
            let status = try await container.accountStatus()
            guard status == .available else {
                await log.warn("iCloud account not available: \(status)")
                return
            }
            
            await setupSubscription()
            await fetchRemoteChanges()
            await resumeInterruptedUploadsIfNeeded()
            
            await log.info("CloudSyncService initialized successfully")
        } catch {
            await log.error("Failed to initialize CloudSyncService: \(error)")
            syncError = .unknownError(error)
        }
    }

    func syncItem(id itemId: Int64) async {
        guard DeckBuildFlags.isCloudSyncCompiledIn else { return }
        guard DeckUserDefaults.iCloudSyncEnabled else { return }
        guard itemId > 0 else { return }

        enqueueMaterializeItemId(itemId)
    }
    
    func syncItem(_ item: ClipboardItem) async {
        guard DeckBuildFlags.isCloudSyncCompiledIn else { return }
        guard DeckUserDefaults.iCloudSyncEnabled else { return }
        guard let itemId = item.id else { return }

        enqueueMaterializeItemId(itemId)
    }
    
    func deleteItem(uniqueId: String) async {
        guard DeckBuildFlags.isCloudSyncCompiledIn else { return }
        guard DeckUserDefaults.iCloudSyncEnabled else { return }
        guard !uniqueId.isEmpty else {
            await log.warn("Skipping cloud delete for empty uniqueId")
            return
        }

        let recordID = CKRecord.ID(recordName: uniqueId)

        if let row = await DeckSQLManager.shared.fetchRow(uniqueId: uniqueId) {
            let itemId = row[Col.id]
            removePendingMaterializeItemId(itemId)
        }

        cancelPendingUpload(for: recordID)
        await deleteRecordFromCloud(recordID: recordID, logName: uniqueId)
    }
    
    func fetchRemoteChanges() async {
        guard DeckBuildFlags.isCloudSyncCompiledIn else { return }
        guard DeckUserDefaults.iCloudSyncEnabled else { return }
        await MainActor.run {
            self.isSyncing = true
            self.syncError = nil
        }
        
        // Updated on every exit path (including early return on pull failure) so Settings can show the last pull end time;
        // independent of whether `serverChangeToken` advanced (the token is not written on failure).
        defer {
            Task { @MainActor in
                self.isSyncing = false
                self.lastSyncDate = Date()
            }
        }
        
        let accumulator = CloudFetchAccumulator()
        var token = serverChangeToken
        var moreComing = true
        
        while moreComing {
            let zoneID = CKRecordZone.default().zoneID
            accumulator.beginBatch(previousToken: token)
            
            let config = CKFetchRecordZoneChangesOperation.ZoneConfiguration(
                previousServerChangeToken: token
            )
            
            let operation = CKFetchRecordZoneChangesOperation(
                recordZoneIDs: [zoneID],
                configurationsByRecordZoneID: [zoneID: config]
            )
            
            operation.recordWasChangedBlock = Self.makeCloudRecordChangedBlock(accumulator: accumulator)
            operation.recordWithIDWasDeletedBlock = Self.makeCloudRecordDeletedBlock(accumulator: accumulator)
            operation.recordZoneChangeTokensUpdatedBlock = Self.makeCloudTokenUpdatedBlock(accumulator: accumulator)
            operation.recordZoneFetchResultBlock = Self.makeCloudZoneFetchResultBlock(accumulator: accumulator)
            
            do {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                    operation.fetchRecordZoneChangesResultBlock = Self.makeCloudFetchResultBlock(continuation: continuation)
                    privateDatabase.add(operation)
                }
            } catch {
                await log.error("Failed to fetch remote changes: \(error)")
                handleCloudKitError(error)
                return
            }
            
            let batchSnapshot = accumulator.batchSnapshot()
            let opError = batchSnapshot.error
            let opMoreComing = batchSnapshot.moreComing
            let opToken = batchSnapshot.token
            
            if let opError {
                await log.error("Failed to fetch remote changes: \(opError)")
                handleCloudKitError(opError)
                return
            }
            
            token = opToken
            moreComing = opMoreComing
            
            if let token {
                self.serverChangeToken = token
            }
        }
        
        let changesSnapshot = accumulator.changesSnapshot()
        await processRemoteChanges(records: changesSnapshot.records, deletedIDs: changesSnapshot.deletedIDs)
        await log.info("Fetched \(changesSnapshot.records.count) changes, \(changesSnapshot.deletedIDs.count) deletions from iCloud")
    }

    private nonisolated static func makeCloudRecordChangedBlock(
        accumulator: CloudFetchAccumulator
    ) -> @Sendable (CKRecord.ID, Swift.Result<CKRecord, any Error>) -> Void {
        { _, result in
            switch result {
            case .success(let record):
                accumulator.appendChangedRecord(record)
            case .failure(let error):
                accumulator.setBatchError(error)
            }
        }
    }

    private nonisolated static func makeCloudRecordDeletedBlock(
        accumulator: CloudFetchAccumulator
    ) -> @Sendable (CKRecord.ID, CKRecord.RecordType) -> Void {
        { recordID, _ in
            accumulator.appendDeletedRecordID(recordID)
        }
    }

    private nonisolated static func makeCloudTokenUpdatedBlock(
        accumulator: CloudFetchAccumulator
    ) -> @Sendable (CKRecordZone.ID, CKServerChangeToken?, Data?) -> Void {
        { _, updatedToken, _ in
            guard let updatedToken else { return }
            accumulator.setBatchToken(updatedToken)
        }
    }

    private nonisolated static func makeCloudZoneFetchResultBlock(
        accumulator: CloudFetchAccumulator
    ) -> @Sendable (
        CKRecordZone.ID,
        Swift.Result<(serverChangeToken: CKServerChangeToken, clientChangeTokenData: Data?, moreComing: Bool), any Error>
    ) -> Void {
        { _, result in
            switch result {
            case .success(let fetchResult):
                accumulator.setBatchResult(
                    token: fetchResult.serverChangeToken,
                    moreComing: fetchResult.moreComing
                )
            case .failure(let error):
                accumulator.setBatchError(error)
            }
        }
    }

    private nonisolated static func makeCloudFetchResultBlock(
        continuation: CheckedContinuation<Void, Error>
    ) -> @Sendable (Swift.Result<Void, any Error>) -> Void {
        let continuationBox = UncheckedSendable(continuation)
        return { result in
            switch result {
            case .success:
                continuationBox.value.resume()
            case .failure(let error):
                continuationBox.value.resume(throwing: error)
            }
        }
    }
    
    func forceSyncAll() async {
        guard DeckBuildFlags.isCloudSyncCompiledIn else { return }
        guard DeckUserDefaults.iCloudSyncEnabled else { return }

        await MainActor.run {
            self.syncError = nil
        }

        // Reset change token to fetch all records
        serverChangeToken = nil

        await fetchRemoteChanges()
    }

    // MARK: - Upload Batching

    private nonisolated func removePendingMaterializeItemId(_ itemId: Int64) {
        uploadQueue.async { [weak self] in
            guard let self else { return }
            self.pendingMaterializeItemIDs.removeAll { $0 == itemId }
            self.pendingMaterializeIDSet.remove(itemId)
        }
    }

    private nonisolated func enqueueMaterializeItemId(_ itemId: Int64) {
        uploadQueue.async { [weak self] in
            guard let self else { return }
            if self.pendingMaterializeIDSet.contains(itemId) {
                self.pendingMaterializeItemIDs.removeAll { $0 == itemId }
            }
            self.pendingMaterializeItemIDs.append(itemId)
            self.pendingMaterializeIDSet.insert(itemId)
            self.scheduleFlushIfNeeded()
        }
    }

    /// Defers `createRecord` to the flush batch, merging multiple sync intents for the same item.
    private func materializePendingSyncBatchThenContinue() async {
        let batch = await takePendingMaterializeBatch()

        defer {
            // Strong `self`: matches the `shared` singleton lifetime, so a nil weak reference does not leave the flag unreset when hopping to uploadQueue.
            finishMaterializingPendingSyncOnUploadQueue()
        }

        guard !batch.isEmpty else { return }
        guard DeckUserDefaults.iCloudSyncEnabled else { return }

        for itemId in batch {
            guard let row = await DeckSQLManager.shared.fetch(id: itemId),
                  let item = DeckSQLManager.shared.rowToClipboardItem(row) else {
                await log.warn("Failed to load item \(itemId) for iCloud sync")
                continue
            }
            do {
                let result = try await createRecord(from: item)
                await enqueueMaterializedRecordWithoutScheduling(result.record, tempFiles: result.tempFileURLs)
                await log.info("Queued item \(itemId) for iCloud sync")
            } catch CloudSyncError.fileURLNotSyncable {
                await log.warn("Skipping iCloud sync for item \(itemId): fileURL payload not materialized locally")
                clearPersistedInFlightUploadNames([item.uniqueId])
            } catch {
                await log.error("Failed to sync item \(itemId): \(error)")
                handleCloudKitError(error)
            }
        }
    }

    private nonisolated func takePendingMaterializeBatch() async -> [Int64] {
        await withCheckedContinuation { cont in
            uploadQueue.async { [weak self] in
                guard let self else {
                    cont.resume(returning: [])
                    return
                }
                let n = min(self.maxBatchSize, self.pendingMaterializeItemIDs.count)
                guard n > 0 else {
                    cont.resume(returning: [])
                    return
                }
                let slice = Array(self.pendingMaterializeItemIDs.prefix(n))
                self.pendingMaterializeItemIDs.removeFirst(n)
                for id in slice { self.pendingMaterializeIDSet.remove(id) }
                cont.resume(returning: slice)
            }
        }
    }

    private nonisolated func finishMaterializingPendingSyncOnUploadQueue() {
        uploadQueue.async { [self] in
            self.isMaterializingPendingSync = false
            self.scheduleFlushIfNeeded()
            self.flushPendingRecords()
        }
    }

    private nonisolated func enqueueMaterializedRecordWithoutScheduling(_ record: CKRecord, tempFiles: [URL]) async {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            uploadQueue.async { [weak self] in
                self?.enqueueRecord(record, tempFiles: tempFiles, scheduleFlush: false)
                cont.resume()
            }
        }
    }

    private nonisolated func enqueueRecord(_ record: CKRecord, tempFiles: [URL], scheduleFlush: Bool = true) {
        uploadQueue.async { [weak self] in
            guard let self else { return }
            let recordID = record.recordID

            if let existingTempFiles = self.pendingAssetFiles[recordID] {
                self.cleanupTempFiles(existingTempFiles)
            }

            if self.pendingRecords[recordID] == nil {
                self.pendingRecordOrder.append(recordID)
            }

            self.pendingRecords[recordID] = record
            if !tempFiles.isEmpty {
                self.pendingAssetFiles[recordID] = tempFiles
            }

            self.updatePendingUploadCount()
            if scheduleFlush {
                self.scheduleFlushIfNeeded()
            }
        }
    }

    private nonisolated func cancelPendingUpload(for recordID: CKRecord.ID) {
        uploadQueue.async { [weak self] in
            guard let self else { return }

            if let tempFiles = self.pendingAssetFiles.removeValue(forKey: recordID) {
                self.cleanupTempFiles(tempFiles)
            }

            self.pendingRecords.removeValue(forKey: recordID)
            self.pendingRecordOrder.removeAll { $0 == recordID }

            if self.inFlightRecordIDs.contains(recordID) {
                self.cancelledRecordIDs.insert(recordID)
            }

            self.updatePendingUploadCount()
        }
    }

    private nonisolated func scheduleFlushIfNeeded() {
        flushWorkItem?.cancel()

        guard !pendingRecords.isEmpty || !pendingMaterializeItemIDs.isEmpty else { return }

        if pendingRecords.count >= maxBatchSize, !isFlushing, pendingMaterializeItemIDs.isEmpty {
            flushWorkItem = nil
            flushPendingRecords()
            return
        }

        if pendingMaterializeItemIDs.count >= maxBatchSize, !isFlushing {
            flushWorkItem = nil
            flushPendingRecords()
            return
        }

        let workItem = DispatchWorkItem { [weak self] in
            self?.flushPendingRecords()
        }
        flushWorkItem = workItem
        let delay = ProcessInfo.processInfo.isLowPowerModeEnabled ? lowPowerFlushDelay : flushDelay
        uploadQueue.asyncAfter(deadline: .now() + delay, execute: workItem)
    }

    private nonisolated func flushPendingRecords() {
        guard !isFlushing else { return }
        guard !pendingRecordOrder.isEmpty || !pendingMaterializeItemIDs.isEmpty else { return }

        if !pendingMaterializeItemIDs.isEmpty {
            guard !isMaterializingPendingSync else { return }
            isMaterializingPendingSync = true
            // Strong `self`: with `[weak self]` and a deallocated instance, materialization would never run and `defer` would not either, leaving the flag stuck at true.
            Task { [self] in
                await self.materializePendingSyncBatchThenContinue()
            }
            return
        }

        guard !pendingRecordOrder.isEmpty else { return }

        let batchIDs = Array(pendingRecordOrder.prefix(maxBatchSize))
        var batchRecords: [CKRecord] = []
        var batchRecordsByID: [CKRecord.ID: CKRecord] = [:]
        var batchTempFiles: [CKRecord.ID: [URL]] = [:]

        for recordID in batchIDs {
            if let record = pendingRecords.removeValue(forKey: recordID) {
                batchRecords.append(record)
                batchRecordsByID[recordID] = record
            }
            if let tempFiles = pendingAssetFiles.removeValue(forKey: recordID) {
                batchTempFiles[recordID] = tempFiles
            }
        }

        if batchIDs.count <= pendingRecordOrder.count {
            pendingRecordOrder.removeFirst(batchIDs.count)
        } else {
            pendingRecordOrder.removeAll()
        }

        inFlightRecordIDs.formUnion(batchIDs)
        persistInFlightUploadNames(batchIDs.map(\.recordName))
        updatePendingUploadCount()
        isFlushing = true

        let operation = CKModifyRecordsOperation(recordsToSave: batchRecords, recordIDsToDelete: nil)
        operation.savePolicy = .changedKeys
        operation.isAtomic = false
        operation.qualityOfService = .utility
        var perRecordResults: [CKRecord.ID: Swift.Result<CKRecord, Error>] = [:]
        let perRecordResultsLock = NSLock()
        operation.perRecordSaveBlock = { recordID, saveResult in
            perRecordResultsLock.lock()
            perRecordResults[recordID] = saveResult
            perRecordResultsLock.unlock()
        }

        operation.modifyRecordsResultBlock = { [weak self] result in
            guard let self else { return }
            perRecordResultsLock.lock()
            let savedResults = perRecordResults
            perRecordResultsLock.unlock()
            let workItem = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.isFlushing = false
                switch result {
                case .success:
                    break
                case .failure(let error):
                    log.error("Batch sync failed: \(error)")
                    self.handleCloudKitError(error)
                }

                var failedRecordIDs: [CKRecord.ID] = []
                var cancelledIDsToDelete: [CKRecord.ID] = []

                for recordID in batchIDs {
                    let isCancelled = self.cancelledRecordIDs.contains(recordID)
                    if isCancelled {
                        self.cancelledRecordIDs.remove(recordID)
                    }

                    guard let saveResult = savedResults[recordID] else {
                        if isCancelled {
                            if let tempFiles = batchTempFiles[recordID] {
                                self.cleanupTempFiles(tempFiles)
                            }
                            cancelledIDsToDelete.append(recordID)
                        } else {
                            failedRecordIDs.append(recordID)
                        }
                        continue
                    }

                    switch saveResult {
                    case .success:
                        if let tempFiles = batchTempFiles[recordID] {
                            self.cleanupTempFiles(tempFiles)
                        }
                        if isCancelled {
                            cancelledIDsToDelete.append(recordID)
                        }
                    case .failure(let error):
                        if isCancelled {
                            if let tempFiles = batchTempFiles[recordID] {
                                self.cleanupTempFiles(tempFiles)
                            }
                            cancelledIDsToDelete.append(recordID)
                        } else {
                            failedRecordIDs.append(recordID)
                            log.error("Failed to save record \(recordID.recordName): \(error)")
                        }
                    }
                }

                for recordID in batchIDs {
                    self.inFlightRecordIDs.remove(recordID)
                }
                // Remove only entries that succeeded (or were cancelled and won't retry); those about to be re-enqueued after failure stay in UserDefaults,
                // so a crash before the next flush cannot hide them from resumeInterruptedUploadsIfNeeded.
                let failedIDSet = Set(failedRecordIDs)
                let namesToClearFromPersist = batchIDs
                    .filter { !failedIDSet.contains($0) }
                    .map(\.recordName)
                self.clearPersistedInFlightUploadNames(namesToClearFromPersist)

                for recordID in failedRecordIDs {
                    if let record = batchRecordsByID[recordID] {
                        let tempFiles = batchTempFiles[recordID] ?? []
                        self.enqueueRecord(record, tempFiles: tempFiles)
                    }
                }

                for recordID in cancelledIDsToDelete {
                    Task { [weak self] in
                        await self?.deleteRecordFromCloud(recordID: recordID)
                    }
                }

                self.updatePendingUploadCount()
                self.scheduleFlushIfNeeded()
            }
            self.uploadQueue.async(execute: workItem)
        }

        privateDatabase.add(operation)
    }

    private nonisolated func cleanupTempFiles(_ urls: [URL]) {
        for url in urls {
            do {
                try FileManager.default.removeItem(at: url)
            } catch {
                log.debug("Failed to remove temp file: \(url.lastPathComponent)")
            }
        }
    }

    private nonisolated func updatePendingUploadCount() {
        let count = pendingRecords.count + inFlightRecordIDs.count
        Task { @MainActor in
            self.pendingUploadCount = count
        }
    }

    private func deleteRecordFromCloud(recordID: CKRecord.ID, logName: String? = nil) async {
        let name = logName ?? recordID.recordName
        do {
            try await privateDatabase.deleteRecord(withID: recordID)
            await log.info("Deleted item \(name) from iCloud")
        } catch let error as CKError where error.code == .unknownItem {
            // Item doesn't exist in cloud, that's fine
            await log.debug("Item \(name) not found in iCloud, skipping delete")
        } catch {
            await log.error("Failed to delete item \(name) from iCloud: \(error)")
            handleCloudKitError(error)
        }
    }
    
    // MARK: - Private Methods

    private nonisolated func persistInFlightUploadNames(_ names: [String]) {
        guard !names.isEmpty else { return }
        var existing = Set(UserDefaults.standard.stringArray(forKey: Self.inFlightUploadPersistKey) ?? [])
        existing.formUnion(names)
        UserDefaults.standard.set(Array(existing), forKey: Self.inFlightUploadPersistKey)
    }

    private nonisolated func clearPersistedInFlightUploadNames(_ names: [String]) {
        guard !names.isEmpty else { return }
        var existing = Set(UserDefaults.standard.stringArray(forKey: Self.inFlightUploadPersistKey) ?? [])
        names.forEach { existing.remove($0) }
        UserDefaults.standard.set(Array(existing), forKey: Self.inFlightUploadPersistKey)
    }

    /// Records possibly left in the "uploading" state after an abnormal exit last time; re-enqueued after launch
    private func resumeInterruptedUploadsIfNeeded() async {
        let names = UserDefaults.standard.stringArray(forKey: Self.inFlightUploadPersistKey) ?? []
        guard !names.isEmpty else { return }
        await log.info("Resuming \(names.count) possibly interrupted iCloud upload(s)")
        for name in names {
            guard let item = await DeckDataStore.shared.fetchItem(uniqueId: name, loadFullData: true) else {
                clearPersistedInFlightUploadNames([name])
                continue
            }
            await syncItem(item)
        }
    }
    
    private func setupSubscription() async {
        guard !subscriptionSaved else { return }
        
        let subscription = CKQuerySubscription(
            recordType: recordType,
            predicate: NSPredicate(value: true),
            subscriptionID: subscriptionID,
            options: [.firesOnRecordCreation, .firesOnRecordUpdate, .firesOnRecordDeletion]
        )
        
        let notificationInfo = CKSubscription.NotificationInfo()
        notificationInfo.shouldSendContentAvailable = true
        subscription.notificationInfo = notificationInfo
        
        do {
            _ = try await privateDatabase.save(subscription)
            subscriptionSaved = true
            await log.info("CloudKit subscription set up successfully")
        } catch let error as CKError where error.code == .serverRejectedRequest {
            // Subscription might already exist
            subscriptionSaved = true
            await log.debug("Subscription may already exist")
        } catch {
            await log.error("Failed to set up subscription: \(error)")
        }
    }
    
    private func createRecord(from item: ClipboardItem) async throws -> (record: CKRecord, tempFileURLs: [URL]) {
        let safeUniqueId = await DeckSQLManager.shared.ensureNonEmptyUniqueId(for: item)
        let recordID = CKRecord.ID(recordName: safeUniqueId)
        let record = CKRecord(recordType: recordType, recordID: recordID)
        var tempFileURLs: [URL] = []

        let fullData: Data
        let typeStringForRecord: String
        if item.pasteboardType == .fileURL {
            let resolved = item.resolvedData() ?? item.data
            guard resolved != item.data, !resolved.isEmpty else {
                throw CloudSyncError.fileURLNotSyncable
            }
            fullData = resolved
            if item.itemType == .image {
                typeStringForRecord = item.imagePasteboardType.rawValue
            } else {
                typeStringForRecord = item.pasteboardType.rawValue
            }
        } else {
            fullData = item.resolvedData() ?? item.data
            typeStringForRecord = item.pasteboardType.rawValue
        }
        
        let dataToStore: Data
        let previewToStore: Data?
        let searchTextToStore: String
        let customTitleToStore: String?
        let sourceAnchorToStore: String?
        let appPathForRecord: String
        let appNameForRecord: String
        let encryptAppMeta: Bool
        
        if DeckUserDefaults.iCloudEncryptionEnabled {
            guard let encryptedData = encryptForCloud(fullData) else {
                throw CloudSyncError.encryptionFailed
            }
            dataToStore = encryptedData
            
            if let preview = item.previewData, !preview.isEmpty {
                if let enc = encryptForCloud(preview) {
                    previewToStore = enc
                } else {
                    await log.warn("iCloud sync: preview encryption failed; omitting preview to avoid plaintext leak")
                    previewToStore = nil
                }
            } else {
                previewToStore = nil
            }
            
            if let searchData = item.searchText.data(using: .utf8) {
                if let encryptedSearch = encryptForCloud(searchData) {
                    searchTextToStore = encryptedSearch.base64EncodedString()
                } else {
                    await log.warn("iCloud sync: searchText encryption failed; omitting to avoid plaintext leak")
                    searchTextToStore = ""
                }
            } else {
                searchTextToStore = ""
            }

            if let customTitle = item.customTitle,
               let titleData = customTitle.data(using: .utf8) {
                if let encryptedTitle = encryptForCloud(titleData) {
                    customTitleToStore = encryptedTitle.base64EncodedString()
                } else {
                    await log.warn("iCloud sync: customTitle encryption failed; omitting to avoid plaintext leak")
                    customTitleToStore = nil
                }
            } else {
                customTitleToStore = nil
            }

            if let anchorString = item.sourceAnchor?.toJSON() {
                guard let anchorData = anchorString.data(using: .utf8),
                      let encryptedAnchor = encryptForCloud(anchorData) else {
                    throw CloudSyncError.encryptionFailed
                }
                sourceAnchorToStore = encryptedAnchor.base64EncodedString()
            } else {
                sourceAnchorToStore = nil
            }

            // appPath / appName: like preview and searchText, cleared with a log entry if encryption fails; never upload plaintext.
            if item.appPath.isEmpty {
                appPathForRecord = ""
            } else if let pathBytes = item.appPath.data(using: .utf8) {
                if let encPath = encryptForCloud(pathBytes) {
                    appPathForRecord = encPath.base64EncodedString()
                } else {
                    await log.warn("iCloud sync: appPath encryption failed; omitting to avoid plaintext leak")
                    appPathForRecord = ""
                }
            } else {
                await log.warn("iCloud sync: appPath is not valid UTF-8; omitting to avoid plaintext leak")
                appPathForRecord = ""
            }

            if item.appName.isEmpty {
                appNameForRecord = ""
            } else if let nameBytes = item.appName.data(using: .utf8) {
                if let encName = encryptForCloud(nameBytes) {
                    appNameForRecord = encName.base64EncodedString()
                } else {
                    await log.warn("iCloud sync: appName encryption failed; omitting to avoid plaintext leak")
                    appNameForRecord = ""
                }
            } else {
                await log.warn("iCloud sync: appName is not valid UTF-8; omitting to avoid plaintext leak")
                appNameForRecord = ""
            }

            // With iCloud encryption on, these two are either empty or Base64 ciphertext; the receiver always decrypts per encryptAppMeta, avoiding a half-encrypted OR flag.
            encryptAppMeta = true
        } else {
            dataToStore = fullData
            previewToStore = item.previewData
            searchTextToStore = item.searchText
            customTitleToStore = item.customTitle
            sourceAnchorToStore = item.sourceAnchor?.toJSON()
            appPathForRecord = item.appPath
            appNameForRecord = item.appName
            encryptAppMeta = false
        }
        
        record["uniqueId"] = safeUniqueId
        record["type"] = typeStringForRecord
        record["itemType"] = item.itemType.rawValue
        record["timestamp"] = item.timestamp
        record["appPath"] = appPathForRecord
        record["appName"] = appNameForRecord
        record["encryptAppMeta"] = encryptAppMeta as NSNumber
        record["searchText"] = searchTextToStore
        record["customTitle"] = customTitleToStore
        if let sourceAnchorToStore {
            record["sourceAnchor"] = sourceAnchorToStore
        }
        record["contentLength"] = item.contentLength
        record["tagId"] = item.tagId
        record["isTemporary"] = item.isTemporary
        record["deviceId"] = deviceId
        record["isEncrypted"] = DeckUserDefaults.iCloudEncryptionEnabled
        
        if dataToStore.count > 100_000 {
            let tempURL = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString)
            try dataToStore.write(to: tempURL)
            record["dataAsset"] = CKAsset(fileURL: tempURL)
            tempFileURLs.append(tempURL)
        } else {
            record["data"] = dataToStore
        }
        
        if let preview = previewToStore {
            record["previewData"] = preview
        }
        
        return (record: record, tempFileURLs: tempFileURLs)
    }
    
    private func processRemoteChanges(records: [CKRecord], deletedIDs: [CKRecord.ID]) async {
        // Process deletions first to avoid flicker/duplication.
        for recordID in deletedIDs {
            _ = await DeckDataStore.shared.deleteItemByUniqueId(recordID.recordName, shouldSyncToCloud: false)
        }
        
        for record in records {
            // Skip records from this device to avoid sync loops.
            if let recordDeviceId = record["deviceId"] as? String,
               recordDeviceId == deviceId {
                continue
            }
            
            guard let item = try? createItem(from: record) else {
                continue
            }
            
            if let existing = await DeckDataStore.shared.fetchItem(uniqueId: item.uniqueId, loadFullData: false),
               let existingId = existing.id {
                let shouldMoveToTop = item.timestamp > existing.timestamp
                mergeLocalMetadataIfNeeded(incoming: item, existing: existing)
                item.id = existingId
                if existing.hasRepresentationData {
                    item.setDeferredRepresentationDataLoader {
                        DeckSQLManager.shared.fetchRepresentations(for: existingId)
                    }
                }
                await DeckSQLManager.shared.update(id: existingId, item: item)
                
                await MainActor.run {
                    let dataStore = DeckDataStore.shared
                    if let idx = dataStore.items.firstIndex(where: { $0.uniqueId == item.uniqueId }) {
                        dataStore.items[idx] = item
                        if shouldMoveToTop {
                            dataStore.moveItemToFirst(item)
                        }
                    }
                }
            } else {
                await MainActor.run {
                    DeckDataStore.shared.insertItem(item, shouldSyncToCloud: false)
                }
            }
        }
    }

    /// Keep user-managed metadata when cloud payload is less specific.
    /// Example: remote `tagId = -1` should not wipe a local manual tag.
    private func mergeLocalMetadataIfNeeded(incoming item: ClipboardItem, existing: ClipboardItem) {
        if item.tagId == -1, existing.tagId != -1 {
            item.tagId = existing.tagId
        }
        if item.tagId == DeckTag.importantTagId {
            item.isTemporary = false
        }
    }
    
    private func createItem(from record: CKRecord) throws -> ClipboardItem {
        let uniqueId = record["uniqueId"] as? String ?? record.recordID.recordName
        let typeString = record["type"] as? String ?? PasteboardType.string.rawValue
        var appPath = record["appPath"] as? String ?? ""
        var appName = record["appName"] as? String ?? ""
        var customTitle = record["customTitle"] as? String
        func int64Value(_ value: Any?) -> Int64? {
            if let value = value as? Int64 { return value }
            if let value = value as? Int { return Int64(value) }
            if let value = value as? NSNumber { return value.int64Value }
            return nil
        }
        func intValue(_ value: Any?) -> Int? {
            if let value = value as? Int { return value }
            if let value = value as? Int64 { return Int(value) }
            if let value = value as? NSNumber { return value.intValue }
            return nil
        }
        let timestamp = int64Value(record["timestamp"]) ?? Int64(Date().timeIntervalSince1970)
        let contentLength = intValue(record["contentLength"]) ?? 0
        let tagId = intValue(record["tagId"]) ?? -1
        let isTemporary = record["isTemporary"] as? Bool ?? false
        let isEncrypted = record["isEncrypted"] as? Bool ?? false
        let encryptAppMeta = record["encryptAppMeta"] as? Bool ?? false
        
        var data: Data
        if let asset = record["dataAsset"] as? CKAsset,
           let assetURL = asset.fileURL {
            let attrs = try FileManager.default.attributesOfItem(atPath: assetURL.path)
            let assetSize = (attrs[.size] as? NSNumber)?.intValue ?? 0
            if assetSize <= 0 || assetSize > maxIncomingAssetBytes {
                throw CloudSyncError.cloudPayloadTooLarge(assetSize)
            }
            data = try Data(contentsOf: assetURL, options: [.mappedIfSafe])
        } else if let directData = record["data"] as? Data {
            let contentLength = record["contentLength"] as? Int ?? directData.count
            let maxSize = max(contentLength, directData.count)
            if maxSize > maxIncomingDirectBytes {
                throw CloudSyncError.cloudPayloadTooLarge(maxSize)
            }
            data = directData
        } else {
            throw CloudSyncError.recordNotFound
        }
        
        var previewData = record["previewData"] as? Data
        if let previewBytes = previewData, previewBytes.count > maxIncomingPreviewBytes {
            previewData = nil
        }
        var searchText = record["searchText"] as? String ?? ""
        if searchText.count > maxIncomingSearchTextChars {
            searchText = isEncrypted ? "" : String(searchText.prefix(maxIncomingSearchTextChars))
        }
        var sourceAnchorString = record["sourceAnchor"] as? String
        
        if isEncrypted {
            guard let decryptedData = decryptFromCloud(data) else {
                throw CloudSyncError.decryptionFailed
            }
            data = decryptedData
            
            previewData = previewData.flatMap { decryptFromCloud($0) }
            if let previewBytes = previewData, previewBytes.count > maxIncomingPreviewBytes {
                previewData = nil
            }
            
            if !searchText.isEmpty,
               let searchData = Data(base64Encoded: searchText),
               let decryptedSearch = decryptFromCloud(searchData),
               let decryptedString = String(data: decryptedSearch, encoding: .utf8) {
                if decryptedString.count > maxIncomingSearchTextChars {
                    searchText = String(decryptedString.prefix(maxIncomingSearchTextChars))
                } else {
                    searchText = decryptedString
                }
            }

            if let encodedTitle = customTitle,
               let titleData = Data(base64Encoded: encodedTitle),
               let decryptedTitle = decryptFromCloud(titleData),
               let decodedTitle = String(data: decryptedTitle, encoding: .utf8) {
                customTitle = decodedTitle
            }

            if let encodedAnchor = sourceAnchorString,
               let anchorData = Data(base64Encoded: encodedAnchor),
               let decryptedAnchor = decryptFromCloud(anchorData),
               let decoded = String(data: decryptedAnchor, encoding: .utf8) {
                sourceAnchorString = decoded
            }
        }

        if isEncrypted, encryptAppMeta {
            if let pathB64 = Data(base64Encoded: appPath),
               let decPath = decryptFromCloud(pathB64),
               let s = String(data: decPath, encoding: .utf8) {
                appPath = s
            }
            if let nameB64 = Data(base64Encoded: appName),
               let decName = decryptFromCloud(nameB64),
               let s = String(data: decName, encoding: .utf8) {
                appName = s
            }
        }

        let sourceAnchor = SourceAnchor.fromJSON(sourceAnchorString)
        
        return ClipboardItem(
            pasteboardType: PasteboardType(rawValue: typeString),
            data: data,
            previewData: previewData,
            timestamp: timestamp,
            appPath: appPath,
            appName: appName,
            customTitle: customTitle,
            sourceAnchor: sourceAnchor,
            searchText: searchText,
            contentLength: contentLength,
            tagId: tagId,
            isTemporary: isTemporary,
            id: nil,
            uniqueId: uniqueId,
            blobPath: nil
        )
    }
    
    // MARK: - Encryption
    
    private func encryptForCloud(_ data: Data) -> Data? {
        return SecurityService.shared.encrypt(data)
    }
    
    private func decryptFromCloud(_ data: Data) -> Data? {
        return SecurityService.shared.decrypt(data)
    }
    
    // MARK: - Error Handling
    
    private nonisolated func handleCloudKitError(_ error: Error) {
        let mapped: CloudSyncError
        if let ckError = error as? CKError {
            switch ckError.code {
            case .notAuthenticated:
                mapped = .notSignedIn
            case .networkFailure, .networkUnavailable, .serviceUnavailable, .requestRateLimited, .zoneBusy:
                mapped = .networkError(error)
            case .quotaExceeded:
                mapped = .quotaExceeded
            default:
                mapped = .unknownError(error)
            }
        } else {
            mapped = .unknownError(error)
        }
        
        DispatchQueue.main.async {
            self.syncError = mapped
        }
    }
}
