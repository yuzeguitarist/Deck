// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CloudKit
import Foundation

extension CloudSyncService {
    // MARK: - Upload Batching

    nonisolated func removePendingMaterializeItemId(_ itemId: Int64) {
        uploadQueue.async { [weak self] in
            guard let self else { return }
            self.pendingMaterializeItemIDs.removeAll { $0 == itemId }
            self.pendingMaterializeIDSet.remove(itemId)
        }
    }

    nonisolated func enqueueMaterializeItemId(_ itemId: Int64) {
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

    nonisolated func cancelPendingUpload(for recordID: CKRecord.ID) {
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

    func deleteRecordFromCloud(recordID: CKRecord.ID, logName: String? = nil) async {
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
    func resumeInterruptedUploadsIfNeeded() async {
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
}
