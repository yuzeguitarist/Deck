// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import CryptoKit
@preconcurrency import SQLite

extension DeckDataStore {
    /// Migrates the database encryption state
    /// - Parameter encrypt: true to encrypt, false to decrypt
    /// - Parameter key: from `SecurityService.requestKey`, before anything stops for the migration: the person may take their time
    /// - Returns: whether the migration succeeded. securityModeEnabled is updated only on success
    func resaveWithCurrentEncryption(encrypt: Bool, using key: SymmetricKey) async -> Bool {
        // When transitioning from plaintext into Security Mode, verify plaintext thumbnails can be removed
        // before migrating the DB so the database state and security flag stay consistent if cleanup fails.
        // If Security Mode is already active (e.g. re-encrypting a restored backup), always encrypt the DB
        // even if thumbnail cleanup reports an error.
        if encrypt {
            let cleanedBefore = await HistoryThumbnailStore.removeAllAndWait()
            if !cleanedBefore, !DeckUserDefaults.securityModeEnabled {
                await log.error("Failed to remove plaintext thumbnails before enabling Security Mode")
                return false
            }
        }

        var cleanedAfterMigrate = true
        let success = await sqlManager.migrateEncryption(encrypt: encrypt, using: key) { [weak self] migrationKey in
            guard let self else { return false }
            cleanedAfterMigrate = await HistoryThumbnailStore.removeAllAndWait()
            guard DeckUserDefaults.securityModeEnabled != encrypt else { return true }
            if let migrateTemplatesEncryption = self.migrateTemplatesEncryption {
                let templatesMigrated = await migrateTemplatesEncryption(encrypt, migrationKey)
                guard templatesMigrated else {
                    await log.error("Template encryption migration failed; rolling back database encryption state")
                    return false
                }
            }

            // Invalidate old-mode rollback snapshots, recovery backups, and displaced Recovered/ copies
            // before flipping the flag (and before the caller deletes the master key when turning Security Mode off) (S04).
            await StorageMaintenanceService.shared.invalidateActiveSnapshot()
            self.sqlManager.deleteDatabaseRecoveryBackup()
            self.sqlManager.deleteDisplacedRecoveryCopies()

            // Publish the new security-mode flag BEFORE releasing encryptionMigrationInProgress and
            // the exclusive lifecycle lease so no concurrent write can land in the old mode.
            DeckUserDefaults.securityModeEnabled = encrypt
            await self.finalizeTemplatesMigration?()
            return true
        }

        guard success else {
            _ = await HistoryThumbnailStore.removeAllAndWait()
            await log.error("Encryption migration failed, flag and key will not be changed")
            return false
        }

        await encryptionChanged?()
        NotificationCenter.default.post(name: .deckSecurityModeDidChange, object: nil, userInfo: ["enabled": encrypt])

        if DeckUserDefaults.databaseAutoBackupEnabled {
            sqlManager.createDatabaseRecoveryBackupNow(synchronous: false)
        }

        await loadInitialData()
        // Drop any thumbnail written concurrently from a blob under its old name before reload completed.
        let cleanedFinal = await HistoryThumbnailStore.removeAllAndWait()
        if encrypt && (!cleanedAfterMigrate || !cleanedFinal) {
            await log.error("Security Mode enabled, but some cached thumbnails could not be removed")
        }
        return true
    }

    func isDataEncrypted() -> Bool {
        return DeckUserDefaults.securityModeEnabled
    }

    func deleteItemByUniqueId(
        _ uniqueId: String,
        isUpkeep: Bool = false,
        canBeginDeletion: (@Sendable () -> Bool)? = nil
    ) async -> Bool {
        let trimmed = uniqueId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }

        if let item = items.first(where: { $0.uniqueId == trimmed }) {
            guard let id = item.id else {
                await log.warn("deleteItemByUniqueId: missing id for uniqueId=\(trimmed)")
                return false
            }

            guard let deleted = await sqlManager.delete(
                id: id,
                isUpkeep: isUpkeep,
                canBeginDeletion: canBeginDeletion
            ) else { return false }

            applyHistoryCount(await readHistoryCount())
            removeFromLoadedItems(id: id)

            await removeDeletedAttachments(deleted, lanItem: item)
            return true
        }

        guard let deleted = await sqlManager.delete(
            filter: Col.uniqueId == trimmed,
            isUpkeep: isUpkeep,
            canBeginDeletion: canBeginDeletion
        ) else { return false }
        applyHistoryCount(await readHistoryCount())
        items.removeAll { $0.uniqueId == trimmed }
        await removeDeletedAttachments(deleted)
        return true
    }

    func removeDeletedAttachments(_ deletion: DeckSQLManager.DeletionResult, lanItem: ClipboardItem? = nil) async {
        guard deletion.count > 0 else { return }

        if let paths = lanItem?.normalizedFilePaths, !paths.isEmpty {
            await Task.detached(priority: .utility) {
                LANReceivedCleanup.removeArtifactsForDeletedClipboardItem(paths: paths)
            }.value
        }

        if let directory = deletion.storageDirectory {
            _ = await BlobStorage.shared.removeUnreferenced(paths: deletion.blobPaths, in: directory)
        }
    }

    func addNewItem(_ pasteboard: NSPasteboard) {
        guard let item = ClipboardItem(with: pasteboard) else { return }
        insertItem(item)
    }

    func addNewItemWithRules(_ pasteboard: NSPasteboard) {
        guard let item = ClipboardItem(with: pasteboard) else { return }
        addParsedItemWithRules(item)
    }

    /// Adds an already-parsed item and applies rules (avoids parsing twice)
    func addParsedItemWithRules(
        _ item: ClipboardItem,
        shouldScheduleSemanticEmbedding: Bool = true,
        writeClipboard: ((String) -> Void)? = nil
    ) {
        let resetSerial = historyResetSerial
        UnfinishedWork.begin()
        Task { [weak self] in
            defer { UnfinishedWork.end() }
            await self?.processParsedItemWithRules(
                item,
                resetSerial: resetSerial,
                shouldScheduleSemanticEmbedding: shouldScheduleSemanticEmbedding,
                writeClipboard: writeClipboard
            )
        }
    }

    private func processParsedItemWithRules(
        _ item: ClipboardItem,
        resetSerial: UInt64,
        shouldScheduleSemanticEmbedding: Bool,
        writeClipboard: ((String) -> Void)?
    ) async {
        guard historyResetSerial == resetSerial else { return }
        var workingItem = item

        let actions = SmartRuleService.shared.processItem(workingItem)
        if actions.contains(where: { if case .ignore = $0 { return true }; return false }) {
            await log.debug("Item ignored by smart rule")
            return
        }

        let isMarkedSensitive = workingItem.tagId == 999
            || actions.contains(where: { if case .markSensitive = $0 { return true }; return false })

        // Apply transform before persisting so stored data matches rule result
        if let transformName = actions.compactMap({ action -> String? in
            if case .transform(let typeName) = action { return typeName }
            return nil
        }).first,
           workingItem.pasteboardType == .string {
            if let transformType = TransformType.fromStableCode(transformName) ?? TransformType(rawValue: transformName),
               let transformedText = TextTransformer.shared.transform(workingItem.searchText, type: transformType) {
                workingItem = makeTransformedItem(from: workingItem, newText: transformedText)
                await log.debug("Applied transform '\(transformName)' before saving item")
            } else if let pluginId = RuleAction.scriptPluginId(fromTransformValue: transformName) {
                // Never send sensitive-marked items to network-capable script plugins (D11).
                if isMarkedSensitive, ScriptPluginService.shared.plugin(by: pluginId)?.requiresNetwork == true {
                    await log.warn("Skipped network script plugin '\(pluginId)' for sensitive item")
                } else {
                    let result = await ScriptPluginService.shared.executeTransformAsync(
                        pluginId: pluginId,
                        input: workingItem.searchText
                    )
                    if result.success, let output = result.output {
                        workingItem = makeTransformedItem(from: workingItem, newText: output)
                        if !isMarkedSensitive, let text = result.authorizedClipboardText {
                            writeClipboard?(text)
                        }
                        await log.debug("Applied script plugin '\(pluginId)' before saving item")
                    } else if let error = result.error {
                        await log.warn("Script plugin '\(pluginId)' failed: \(error)")
                    } else {
                        await log.warn("Script plugin '\(pluginId)' returned empty output")
                    }
                }
            } else {
                await log.warn("Unknown transform '\(transformName)', skipping")
            }
        }

        // Apply non-delayed actions before saving; sensitive marking is sticky and cannot be
        // overwritten by a subsequent addTag action (CL-08 / D11).
        for action in actions {
            switch action {
            case .addTag(let tagName):
                if !isMarkedSensitive,
                   let tag = DeckUserDefaults.userTags.first(where: { $0.name == tagName }) {
                    workingItem.tagId = tag.id
                }
            case .markSensitive:
                workingItem.tagId = 999  // Sensitive tag
            default:
                break
            }
        }
        if isMarkedSensitive {
            workingItem.tagId = 999
        }

        // An asynchronous transform may finish after the user cleared or replaced the history.
        guard historyResetSerial == resetSerial else { return }

        // Prefetch link metadata ONLY after smart rules confirm the item is not ignored or marked sensitive (CL-08).
        if DeckUserDefaults.enableLinkPreview,
           !isMarkedSensitive,
           workingItem.tagId != 999,
           let url = workingItem.url {
            let includeImage = !ProcessInfo.processInfo.isLowPowerModeEnabled
                && isPanelVisibleOrPresenting
            prefetchLinkMetadata?(url, includeImage)
        }

        // Insert the item and then run actions that require a persisted id
        let ruleCompletion: ((ClipboardItem) -> Void)? = actions.isEmpty ? nil : { savedItem in
            guard let id = savedItem.id, id > 0 else { return }
            SmartRuleService.shared.applyActions(actions, to: savedItem)
        }
        insertItem(
            workingItem,
            completion: ruleCompletion,
            shouldScheduleSemanticEmbedding: shouldScheduleSemanticEmbedding
        )
    }

    func insertItem(
        _ item: ClipboardItem,
        completion: ((ClipboardItem) -> Void)? = nil,
        shouldScheduleSemanticEmbedding: Bool = true
    ) {
        let storageGeneration = sqlManager.currentStorageGeneration
        let resetSerial = historyResetSerial
        UnfinishedWork.begin()
        Task {
            defer { UnfinishedWork.end() }
            let itemId = await sqlManager.insert(
                item: item,
                scheduleSemanticEmbedding: shouldScheduleSemanticEmbedding,
                expectedStorageGeneration: storageGeneration
            )
            guard itemId > 0, sqlManager.currentStorageGeneration == storageGeneration,
                  historyResetSerial == resetSerial else {
                item.id = -1
                completion?(item)
                return
            }
            item.id = itemId

            let isImage = switch item.itemType {
            case .image: true
            default: false
            }

            var savedItem = item
            if isImage && item.data.count > Const.largeBlobThreshold,
               let trimmed = await sqlManager.fetchCapturedImageHistoryItem(
                   id: itemId, uniqueId: item.uniqueId, storageGeneration: storageGeneration
               ) {
                savedItem = trimmed
            }

            guard sqlManager.currentStorageGeneration == storageGeneration, historyResetSerial == resetSerial else {
                item.id = -1
                completion?(item)
                return
            }

            // Short-circuit before touching DeckViewModel.shared while the panel is closed.
            let panelVisibleOrPresenting = isPanelVisibleOrPresenting
            let browsingFilteredHistory = panelVisibleOrPresenting && isBrowsingFilteredHistory
            let publishesLive = panelVisibleOrPresenting && !browsingFilteredHistory
            if publishesLive {
                applyLiveInsert(savedItem)
            } else {
                if !recentItemsCache.isEmpty {
                    updateRecentItemsCache(with: savedItem)
                }
                if browsingFilteredHistory { recordPresentationLiveInsert(savedItem) }
            }
            if panelVisibleOrPresenting {
                scheduleCaptureCountRefresh(storageGeneration: storageGeneration)
            }

            if isImage {
                OCRService.shared.processImageItem(savedItem)
            }

            NotificationCenter.default.post(name: .clipboardItemSaved, object: savedItem)
            completion?(savedItem)
        }
    }

    var isBrowsingFilteredHistory: Bool {
        let viewModel = DeckViewModel.shared
        return isFiltered || isSearchCacheActive || viewModel.isSearching || viewModel.selectedTagId != 1 ||
            (viewModel.hasPendingSearch && !viewModel.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    private func scheduleCaptureCountRefresh(storageGeneration: UInt64) {
        captureCountRequestSerial &+= 1
        if captureCountRefresh?.storageGeneration == storageGeneration { return }
        captureCountRefresh?.task.cancel()
        captureCountRefresh = (storageGeneration, Task(priority: .utility) { [weak self] in
            defer { if !Task.isCancelled { self?.captureCountRefresh = nil } }
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(60), tolerance: .milliseconds(10))
                guard !Task.isCancelled, let self,
                      self.sqlManager.currentStorageGeneration == storageGeneration else { return }
                let request = self.captureCountRequestSerial
                let reading = await self.readHistoryCount(reusingUnchanged: true)
                guard !Task.isCancelled, self.sqlManager.currentStorageGeneration == storageGeneration else { return }
                // A capture can commit while the reader is still counting its earlier snapshot.
                guard self.captureCountRequestSerial == request else { continue }
                if self.applyHistoryCount(reading), self.isPanelVisibleOrPresenting,
                   self.lastChangeType == .reset, !self.isLoading, !self.hasNewerDataBeforeCurrentWindow,
                   !self.isBrowsingFilteredHistory {
                    self.hasMoreData = reading.count > self.items.count || self.items.count >= Const.pageSize
                }
                return
            }
        })
    }

    func moveItemToFirst(_ item: ClipboardItem) {
        // Keep recent cache in sync with panel ordering so Cursor Assistant
        // (which reads recentItemsCache first) stays consistent after paste.
        var cacheTarget = item

        if let index = items.firstIndex(where: { $0.uniqueId == item.uniqueId }) {
            let existing = items[index]
            cacheTarget = existing
            if index != 0, !keepsListPosition {
                items.remove(at: index)
                items.insert(existing, at: 0)
                hasNewerDataBeforeCurrentWindow = false
                lastChangeType = .reset
            }
        }

        updateRecentItemsCache(with: cacheTarget)
    }

    func removeFromLoadedItems(id: Int64) {
        items.removeAll { $0.id == id }
        searchResultsCache.removeAll { $0.id == id }
        searchResultOrder.removeAll { $0 == id }
        searchTitleOverrides[id] = nil
        searchTextOverrides[id] = nil
    }

    func deleteItem(_ item: ClipboardItem) {
        guard let id = item.id else {
            log.warn("deleteItem: item.id is nil, cannot delete")
            return
        }

        let lanItem = item.pasteboardType == .fileURL ? item : nil
        log.info("deleteItem: deleting item with id=\(id)")
        Task {
            guard let deleted = await sqlManager.delete(id: id) else { return }

            applyHistoryCount(await readHistoryCount())
            removeFromLoadedItems(id: id)
            await log.info("deleteItem: item removed from memory, remaining count=\(items.count)")

            await removeDeletedAttachments(deleted, lanItem: lanItem)
        }
    }

    /// Deletes several items and takes them out of the list in one step.
    func deleteItems(_ deleted: [ClipboardItem]) {
        Task {
            let candidates = deleted.compactMap { item -> (id: Int64, lanItem: ClipboardItem?)? in
                guard let id = item.id else { return nil }
                return (id, item.pasteboardType == .fileURL ? item : nil)
            }
            guard !candidates.isEmpty else { return }

            var attachments: [DeckSQLManager.DeletionResult] = []
            var deletedIds: [Int64] = []
            deletedIds.reserveCapacity(candidates.count)
            var lanItems: [ClipboardItem] = []

            for chunk in candidates.chunked(into: 900) {
                let chunkIds = chunk.map(\.id)
                guard let result = await sqlManager.delete(filter: chunkIds.contains(Col.id)) else { continue }
                deletedIds.append(contentsOf: chunkIds)
                attachments.append(result)
                for entry in chunk {
                    if let lanItem = entry.lanItem {
                        lanItems.append(lanItem)
                    }
                }
            }
            guard !deletedIds.isEmpty else { return }

            applyHistoryCount(await readHistoryCount())
            lastChangeType = .update
            let removed = Set(deletedIds)
            items.removeAll { $0.id.map(removed.contains) ?? false }
            searchResultsCache.removeAll { $0.id.map(removed.contains) ?? false }
            searchResultOrder.removeAll { removed.contains($0) }
            for id in deletedIds {
                searchTitleOverrides[id] = nil
                searchTextOverrides[id] = nil
            }
            for result in attachments {
                await removeDeletedAttachments(result)
            }
            for lanItem in lanItems {
                let paths = lanItem.normalizedFilePaths
                if !paths.isEmpty {
                    await Task.detached(priority: .utility) {
                        LANReceivedCleanup.removeArtifactsForDeletedClipboardItem(paths: paths)
                    }.value
                }
            }
        }
    }

    func markMissingFileItem(_ item: ClipboardItem) {
        // The card may have told of it before.
        if !item.isMissingFile { item.isMissingFile = true }
        pendingMissingFileUniqueIds.insert(item.uniqueId)
    }

    func purgeMissingFileItems() {
        guard !pendingMissingFileUniqueIds.isEmpty else { return }
        let uniqueIds = pendingMissingFileUniqueIds
        pendingMissingFileUniqueIds.removeAll()
        Task.detached(priority: .utility) {
            for uniqueId in uniqueIds {
                if let tagId = await DeckSQLManager.shared.fetchTagId(uniqueId: uniqueId),
                   tagId != -1 {
                    await log.debug("purgeMissingFileItems: skip tagged missing-file item uniqueId=\(uniqueId)")
                    continue
                }
                _ = await DeckDataStore.shared.deleteItemByUniqueId(uniqueId, isUpkeep: true)
            }
        }
    }

    func removeTagFromItems(_ tagId: Int) {
        guard tagId != -1 else { return }
        items
            .filter { $0.tagId == tagId }
            .forEach { $0.updateTag(-1) }

        Task {
            await sqlManager.clearTagFromItems(tagId: tagId)
        }
    }

    func recordPaste(_ item: ClipboardItem) {
        // Never mutate history caches or timestamps for unpersisted/ephemeral/Smart-Rule-ignored items.
        guard let id = item.id, id > 0 else { return }
        item.updateTimestamp()
        sqlManager.recordPasteTimestamp(id: id, uniqueId: item.uniqueId, timestamp: item.timestamp)
        moveItemToFirst(item)
    }

    func updateItemTag(itemId: Int64, tagId: Int) {
        if let item = items.first(where: { $0.id == itemId }) {
            if !item.canTake(tagId: tagId) {
                log.warn("updateItemTag: skip important tag for temporary item id=\(itemId)")
                return
            }
            item.updateTag(tagId)
        }

        if tagId != -1 {
            SmartRuleService.shared.cancelAutoDeletion(itemId: itemId)
        }

        Task {
            await sqlManager.updateItemTag(id: itemId, tagId: tagId)
        }
    }

    func updateItemTemporary(itemId: Int64, isTemporary: Bool) {
        if let item = items.first(where: { $0.id == itemId }) {
            if isTemporary && item.tagId == DeckTag.importantTagId {
                log.warn("updateItemTemporary: skip temporary flag for important item id=\(itemId)")
                return
            }
            item.isTemporary = isTemporary
        }

        Task {
            await sqlManager.updateItemTemporary(id: itemId, isTemporary: isTemporary)
        }
    }

    func updateItemCustomTitle(itemId: Int64, customTitle: String?) {
        let normalized = ClipboardItem.normalizedCustomTitle(customTitle)
        var updatedItem: ClipboardItem?

        if let item = items.first(where: { $0.id == itemId }) {
            item.customTitle = normalized
            updatedItem = item
        }
        if isSearchCacheActive {
            searchTitleOverrides[itemId] = SearchTitleOverride(value: normalized)
            if let index = searchResultsCache.firstIndex(where: { $0.id == itemId }) {
                searchResultsCache[index].customTitle = normalized
            }
        }
        if let index = recentItemsCache.firstIndex(where: { $0.id == itemId }) {
            recentItemsCache[index].customTitle = normalized
        }

        if let uid = updatedItem?.uniqueId ?? items.first(where: { $0.id == itemId })?.uniqueId {
            SearchService.shared.invalidatePreparedTextCache(for: uid)
        } else {
            SearchService.shared.clearPreparedTextCache()
        }

        if let updatedItem {
            let actions = SmartRuleService.shared.processItem(updatedItem)
            let applicableActions = actions.filter { action in
                switch action {
                case .ignore, .transform, .aiPrompt:
                    return false
                default:
                    return true
                }
            }
            if !applicableActions.isEmpty {
                SmartRuleService.shared.applyActions(applicableActions, to: updatedItem)
            }
        }

        Task {
            await sqlManager.updateCustomTitle(id: itemId, customTitle: normalized)
        }
    }

    /// Gives an item another text, in the place where it is. False if the item is gone or could not be saved.
    func replaceText(of item: ClipboardItem, with text: String) async -> Bool {
        guard let id = item.id else { return false }
        let attributed = NSAttributedString(string: text)
        let preview = attributed.length > 250 ? attributed.attributedSubstring(from: NSRange(location: 0, length: 250)) : attributed
        let edited = ClipboardItem(
            pasteboardType: .string, data: Data(text.utf8), previewData: preview.toData(with: .string),
            timestamp: item.timestamp, appPath: item.appPath, appName: item.appName, searchText: text, contentLength: attributed.length
        )
        guard let kept = await sqlManager.replaceText(id: id, with: edited),
              let row = await sqlManager.fetch(id: kept), let saved = await sqlManager.items(from: [row], loadFullData: true)?.first else { return false }

        func replace(in list: inout [ClipboardItem]) {
            if kept != id { list.removeAll { $0.id == id } }
            guard let index = list.firstIndex(where: { $0.id == kept }) else { return }
            list[index] = saved
        }
        lastChangeType = .update
        replace(in: &items)
        replace(in: &recentItemsCache)
        replace(in: &searchResultsCache)
        if isSearchCacheActive { searchTextOverrides[kept] = text }
        SearchService.shared.invalidatePreparedTextCache(for: item.uniqueId)
        await SmartContentCache.shared.invalidate(id: item.uniqueId)
        return true
    }

    /// Updates an item's searchText (used for OCR results)
    func updateItemSearchText(matching identity: OCRItemIdentity, searchText: String) async {
        guard identity.isCurrent, !sqlManager.encryptionMigrationInProgress else { return }
        if let item = items.first(where: { $0.id == identity.id && $0.uniqueId == identity.uniqueId }) {
            item.searchText = searchText
        }

        guard await sqlManager.updateSearchText(id: identity.id, searchText: searchText, matching: identity),
              identity.isCurrent else { return }

        if isSearchCacheActive {
            searchTextOverrides[identity.id] = searchText
        }
        SearchService.shared.invalidatePreparedTextCache(for: identity.uniqueId)
        await SmartContentCache.shared.invalidate(id: identity.uniqueId)
    }

    func clearExpiredData() {
        let retentionDays = DeckUserDefaults.historyRetentionDays
        guard retentionDays > 0 else { return }

        guard let deadlineDate = Calendar.current.date(byAdding: .day, value: -retentionDays, to: Date()) else {
            return
        }
        let deadlineTimestamp = Int64(deadlineDate.timeIntervalSince1970)
        
        Task(priority: .utility) {
            guard let result = await sqlManager.deleteExpiredHistory(before: deadlineTimestamp) else {
                await log.warn("Expired history cleanup skipped because the database delete failed")
                return
            }
            guard result.count > 0 else { return }

            applyHistoryCount(await readHistoryCount())
            items.removeAll { $0.timestamp < deadlineTimestamp && $0.tagId == -1 }
            await removeDeletedAttachments(result)
        }
    }

    func clearTransientVisualCachesForPanelDismiss() {
        var visited = Set<ObjectIdentifier>()

        func clear(_ item: ClipboardItem) {
            guard visited.insert(ObjectIdentifier(item)).inserted else { return }
            item.clearTransientVisualCaches()
        }

        items.forEach(clear)
        recentItemsCache.forEach(clear)
        searchResultsCache.forEach(clear)
        preparedSnapshot?.items.forEach(clear)
        presentationLiveInserts.forEach(clear)
    }

    func clearAllData(completion: (@MainActor () -> Void)? = nil) {
        guard let directory = clearHistoryAndReset() else {
            completion?()
            return
        }
        Task(priority: .utility) {
            await StorageMaintenanceService.shared.invalidateActiveSnapshot()
            await BlobStorage.shared.clearUnreferenced(in: directory)
            completion?()
        }
    }

    func clearHistoryAndReset() -> URL? {
        cancelInFlightTasksForReset()
        guard let directory = sqlManager.deleteAll() else { return nil }
        // Remove recovery backups, displaced recovery copies, and maintenance snapshots so cleared history cannot survive or be restored (S09).
        sqlManager.deleteDatabaseRecoveryBackup()
        sqlManager.deleteDisplacedRecoveryCopies()
        Task(priority: .utility) {
            await StorageMaintenanceService.shared.invalidateActiveSnapshot()
        }

        resetSearchCache()
        preparedGeneration &+= 1
        preparedSnapshot = nil
        pendingMissingFileUniqueIds.removeAll()
        currentFilter = nil
        currentRuleFilters = .init()
        isFiltered = false
        isLoading = false
        hasMoreData = false
        hasNewerDataBeforeCurrentWindow = false
        currentPage = 0
        paginationCursor = nil
        lastChangeType = .reset
        totalCount = 0
        items = []
        recentItemsCache.removeAll(keepingCapacity: false)
        return directory
    }
}
