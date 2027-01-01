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
        panelEdits.discardUndo()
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
        return await deleteOutsidePanel(.clip(trimmed), isUpkeep: isUpkeep, canBeginDeletion: canBeginDeletion)
    }

    nonisolated enum DeletionTarget: Sendable {
        case row(Int64)
        case clip(String)

        func matches(_ id: Int64?, _ uniqueId: String) -> Bool {
            switch self {
            case .row(let row): id == row
            case .clip(let key): uniqueId == key
            }
        }
    }

    /// Once a rule, a paste or another client deletes a clip, undo must not bring it back,
    /// even if the panel already removed the row. A rejected request leaves undo intact.
    func deleteOutsidePanel(
        _ target: DeletionTarget, item: ClipboardItem? = nil,
        generation: UInt64 = DeckSQLManager.shared.currentStorageGeneration, isUpkeep: Bool = false,
        canBeginDeletion: (@Sendable () -> Bool)? = nil,
        eligible: (@Sendable (DeckSQLManager.DeletionState) -> Bool)? = nil
    ) async -> Bool {
        let allowed: @Sendable () -> Bool = { [sqlManager] in
            sqlManager.currentStorageGeneration == generation && canBeginDeletion?() != false
        }
        var committed = false
        await panelEdits.submit { [self] _ in
            let matches: (ClipboardItem) -> Bool = { target.matches($0.id, $0.uniqueId) }
            let loaded = item ?? items.first(where: matches) ?? recentItemsCache.first(where: matches)
            guard let deletion = await sqlManager.delete(
                filter: { manager in
                    switch target {
                    case .row(let id): Col.id == id
                    case .clip(let key): manager.historyIdentity(key)
                    }
                },
                eligible: eligible, isUpkeep: isUpkeep, canBeginDeletion: allowed
            ) else { return }
            committed = true
            panelEdits.history.discard { batch in
                batch.snapshot.generation == generation && batch.snapshot.states.contains {
                    target.matches($0.id, $0.uniqueId) && eligible?($0) != false
                }
            }
            if !deletion.ids.isEmpty {
                let count = await readHistoryCount()
                if generation == sqlManager.currentStorageGeneration {
                    applyHistoryCount(count)
                    removeFromHistory(deletion.ids, localChange: .update)
                }
                await removeDeletedAttachments(deletion, lanItem: loaded)
            }
        }.value
        return committed
    }

    func deleteForSmartRule(_ row: HistoryRowID) async {
        _ = await deleteOutsidePanel(.row(row.id), generation: row.storageGeneration, isUpkeep: true, eligible: {
            DeckTag.autoDeleteTagIds.contains($0.tagId)
        })
    }

    func deleteAfterPaste(_ row: HistoryRowID, item: ClipboardItem) async {
        _ = await deleteOutsidePanel(.row(row.id), item: item, generation: row.storageGeneration, eligible: { [key = item.uniqueId] in
            $0.uniqueId == key && $0.isTemporary && $0.tagId != DeckTag.importantTagId
        })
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
        let actions = SmartRuleService.shared.processItem(item)
        if actions.contains(where: { if case .ignore = $0 { return true }; return false }) {
            await log.debug("Item ignored by smart rule")
            return
        }

        let isMarkedSensitive = item.tagId == 999
            || actions.contains(where: { if case .markSensitive = $0 { return true }; return false })
        let transformed = await SmartRuleService.shared.transformForHistory(item, actions: actions, sensitive: isMarkedSensitive)
        guard historyResetSerial == resetSerial else { return }
        if let text = transformed.write?.authorizedClipboardText { writeClipboard?(text) }
        let workingItem = transformed.item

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
            item.storageBinding = sqlManager.currentItemStorageBinding()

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
        // A detached paste carries the old payload, not necessarily the row's current metadata.
        func matches(_ candidate: ClipboardItem) -> Bool {
            candidate.historyRowID == item.historyRowID && candidate.uniqueId == item.uniqueId
        }
        let index = items.firstIndex(where: matches)
        guard let current = index.map({ items[$0] }) ?? recentItemsCache.first(where: matches) else {
            recentItemsCache.removeAll()
            return
        }
        if let index, index != 0, !keepsListPosition {
            items.remove(at: index)
            items.insert(current, at: 0)
            hasNewerDataBeforeCurrentWindow = false
            lastChangeType = .reset
        }
        updateRecentItemsCache(with: current)
    }

    func deleteItem(_ item: ClipboardItem) {
        guard let row = item.historyRowID else { return }
        Task {
            _ = await deleteOutsidePanel(.row(row.id), item: item, generation: row.storageGeneration)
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
        sqlManager.clearTagFromItems(tagId: tagId)
        forEachLoadedItem { item in
            if item.tagId == tagId { item.updateTag(-1) }
        }
    }

    func recordPaste(_ item: ClipboardItem) {
        guard let row = item.historyRowID, row.storageGeneration == sqlManager.currentStorageGeneration else { return }
        item.updateTimestamp()
        forEachLoadedItem(id: row.id) { copy in
            if copy.uniqueId == item.uniqueId { copy.updateTimestamp(to: item.timestamp) }
        }
        sqlManager.recordPasteTimestamp(row: row, uniqueId: item.uniqueId, timestamp: item.timestamp)
        moveItemToFirst(item)
    }

    func updateItemTag(itemId: Int64, tagId: Int) {
        let generation = sqlManager.currentStorageGeneration
        Task {
            await updateItemTagById(id: itemId, tagId: tagId, storageGeneration: generation)
        }
    }

    func updateItemTemporary(itemId: Int64, isTemporary: Bool) {
        let generation = sqlManager.currentStorageGeneration
        Task {
            guard await sqlManager.updateItemTemporary(id: itemId, isTemporary: isTemporary, storageGeneration: generation),
                  sqlManager.currentStorageGeneration == generation else { return }
            forEachLoadedItem(id: itemId) { $0.isTemporary = isTemporary }
        }
    }

    func updateItemCustomTitle(itemId: Int64, customTitle: String?) {
        let normalized = ClipboardItem.normalizedCustomTitle(customTitle)
        let updatedItem = items.first(where: { $0.id == itemId })
        forEachLoadedItem(id: itemId) { $0.customTitle = normalized }
        if isSearchCacheActive {
            searchTitleOverrides[itemId] = SearchTitleOverride(value: normalized)
        }

        if let uid = updatedItem?.uniqueId {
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

    /// Returns the saved clip, including the row and metadata that survived a merge.
    func replaceText(of item: ClipboardItem, with text: String) async -> ClipboardItem? {
        guard let original = item.historyRowID else { return nil }
        let attributed = NSAttributedString(string: text)
        let preview = attributed.length > 250 ? attributed.attributedSubstring(from: NSRange(location: 0, length: 250)) : attributed
        let edited = ClipboardItem(
            pasteboardType: .string, data: Data(text.utf8), previewData: preview.toData(with: .string),
            timestamp: item.timestamp, appPath: item.appPath, appName: item.appName, searchText: text, contentLength: attributed.length
        )
        guard let kept = await sqlManager.replaceText(original, matching: item.uniqueId, with: edited),
              let row = await sqlManager.fetch(id: kept),
              let saved = await sqlManager.items(from: [row], loadFullData: true)?.first,
              saved.uniqueId == edited.uniqueId, sqlManager.currentStorageGeneration == original.storageGeneration else { return nil }

        func replace(in list: inout [ClipboardItem]) {
            guard let index = list.firstIndex(where: { $0.id == kept }) else { return }
            list[index] = saved
        }
        lastChangeType = .update
        if kept != original.id { removeFromHistory([original.id], localChange: .update) }
        replace(in: &items)
        replace(in: &recentItemsCache)
        replace(in: &searchResultsCache)
        replace(in: &presentationLiveInserts)
        if isSearchCacheActive { searchTextOverrides[kept] = text }
        SearchService.shared.invalidatePreparedTextCache(for: item.uniqueId)
        await SmartContentCache.shared.invalidate(id: item.uniqueId)
        return saved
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
        let generation = sqlManager.currentStorageGeneration
        
        Task(priority: .utility) {
            guard let result = await sqlManager.deleteExpiredHistory(before: deadlineTimestamp) else {
                await log.warn("Expired history cleanup skipped because the database delete failed")
                return
            }
            guard result.count > 0 else { return }

            if sqlManager.currentStorageGeneration == generation {
                removeFromHistory(result.ids, localChange: .update)
                applyHistoryCount(await readHistoryCount())
            }
            await removeDeletedAttachments(result)
        }
    }

    /// Search, recent history and an opening panel can hold separate objects for the same row.
    func forEachLoadedItem(id: Int64? = nil, _ visit: (ClipboardItem) -> Void) {
        var visited = Set<ObjectIdentifier>()

        func visitOnce(_ item: ClipboardItem) {
            if let id, item.id != id { return }
            guard visited.insert(ObjectIdentifier(item)).inserted else { return }
            visit(item)
        }

        items.forEach(visitOnce)
        recentItemsCache.forEach(visitOnce)
        searchResultsCache.forEach(visitOnce)
        preparedSnapshot?.items.forEach(visitOnce)
        presentationLiveInserts.forEach(visitOnce)
    }

    func clearTransientVisualCachesForPanelDismiss() {
        forEachLoadedItem { $0.clearTransientVisualCaches() }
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
