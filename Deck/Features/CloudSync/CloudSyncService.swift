// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import CloudKit
import Foundation
@preconcurrency import SQLite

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
    let recordType = "ClipboardRecord"

    /// Immutable container, to avoid concurrent reads/writes of the same backing storage during lazy loading.
    private nonisolated let container: CKContainer

    nonisolated var privateDatabase: CKDatabase {
        container.privateCloudDatabase
    }

    // MARK: - Sync State
    
    private(set) var isSyncing = false
    private(set) var lastSyncDate: Date?
    private(set) var syncError: CloudSyncError?
    var pendingUploadCount = 0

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

    var deviceId: String {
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

    nonisolated let uploadQueue = DispatchQueue(label: "deck.cloudsync.upload", qos: .utility)
    private nonisolated let fetchStateQueue = DispatchQueue(label: "deck.cloudsync.fetch-state")
    @ObservationIgnored nonisolated(unsafe) var pendingRecords: [CKRecord.ID: CKRecord] = [:]
    @ObservationIgnored nonisolated(unsafe) var pendingRecordOrder: [CKRecord.ID] = []
    @ObservationIgnored nonisolated(unsafe) var pendingAssetFiles: [CKRecord.ID: [URL]] = [:]
    @ObservationIgnored nonisolated(unsafe) var inFlightRecordIDs = Set<CKRecord.ID>()
    @ObservationIgnored nonisolated(unsafe) var cancelledRecordIDs = Set<CKRecord.ID>()
    @ObservationIgnored nonisolated(unsafe) var flushWorkItem: DispatchWorkItem?
    @ObservationIgnored nonisolated(unsafe) var isFlushing = false
    /// Item ids waiting to be materialized into a `CKRecord` (`createRecord` runs just before flush, avoiding repeated encryption/temp file writes).
    @ObservationIgnored nonisolated(unsafe) var pendingMaterializeItemIDs: [Int64] = []
    @ObservationIgnored nonisolated(unsafe) var pendingMaterializeIDSet: Set<Int64> = []
    @ObservationIgnored nonisolated(unsafe) var isMaterializingPendingSync = false
    nonisolated let maxBatchSize = 50
    nonisolated let flushDelay: TimeInterval = 2.0
    nonisolated let lowPowerFlushDelay: TimeInterval = 5.0
    let maxIncomingDirectBytes = 2 * 1024 * 1024 // 2MB
    let maxIncomingAssetBytes = 25 * 1024 * 1024 // 25MB
    let maxIncomingPreviewBytes = 512 * 1024 // 512KB
    let maxIncomingSearchTextChars = 200_000
    nonisolated static let inFlightUploadPersistKey = "cloudSyncInFlightUniqueIds"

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

    // MARK: - Error Handling
    
    nonisolated func handleCloudKitError(_ error: Error) {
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
