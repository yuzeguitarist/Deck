// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Dispatch
import Observation
@preconcurrency import SQLite

extension DeckDataStore {
    func addNewItem(_ pasteboard: NSPasteboard) {
        guard let item = ClipboardItem(with: pasteboard) else { return }
        insertItem(item)
    }
    
    func addNewItemWithRules(_ pasteboard: NSPasteboard) {
        guard let item = ClipboardItem(with: pasteboard) else { return }
        addParsedItemWithRules(item)
    }
    
    /// Adds an already-parsed item and applies rules (avoids parsing twice)
    func addParsedItemWithRules(_ item: ClipboardItem, shouldScheduleSemanticEmbedding: Bool = true) {
        Task { [weak self] in
            await self?.processParsedItemWithRules(
                item,
                shouldScheduleSemanticEmbedding: shouldScheduleSemanticEmbedding
            )
        }
    }

    private func processParsedItemWithRules(
        _ item: ClipboardItem,
        shouldScheduleSemanticEmbedding: Bool = true
    ) async {
        var workingItem = item

        let actions = SmartRuleService.shared.processItem(workingItem)
        if actions.contains(where: { if case .ignore = $0 { return true }; return false }) {
            await log.debug("Item ignored by smart rule")
            return
        }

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
                let result = await ScriptPluginService.shared.executeTransformAsync(
                    pluginId: pluginId,
                    input: workingItem.searchText
                )
                if result.success, let output = result.output {
                    workingItem = makeTransformedItem(from: workingItem, newText: output)
                    await log.debug("Applied script plugin '\(pluginId)' before saving item")
                } else if let error = result.error {
                    await log.warn("Script plugin '\(pluginId)' failed: \(error)")
                } else {
                    await log.warn("Script plugin '\(pluginId)' returned empty output")
                }
            } else {
                await log.warn("Unknown transform '\(transformName)', skipping")
            }
        }

        // Apply non-delayed actions before saving
        for action in actions {
            switch action {
            case .addTag(let tagName):
                if let tag = DeckUserDefaults.userTags.first(where: { $0.name == tagName }) {
                    workingItem.tagId = tag.id
                }
            case .markSensitive:
                workingItem.tagId = 999  // Sensitive tag
            default:
                break
            }
        }

        // Insert the item and then run actions that require a persisted id
        insertItem(
            workingItem,
            completion: { savedItem in
                SmartRuleService.shared.applyActions(actions, to: savedItem)
            },
            shouldScheduleSemanticEmbedding: shouldScheduleSemanticEmbedding
        )
    }
    
    func insertItem(
        _ item: ClipboardItem,
        completion: ((ClipboardItem) -> Void)? = nil,
        shouldSyncToCloud: Bool = true,
        shouldScheduleSemanticEmbedding: Bool = true
    ) {
        Task {
            let itemId = await sqlManager.insert(
                item: item,
                scheduleSemanticEmbedding: shouldScheduleSemanticEmbedding
            )
            item.id = itemId

            // Note: a very large image (e.g. 100MB) keeps `item.data` resident in memory.
            // The SQL layer may already have spilled it to a blob (keeping only previewData in the DB).
            // Fetch a slimmed ClipboardItem again with loadFullData=false,
            // so the full Data is not stored in the `items` array and held long-term.
            var savedItem = item
            if item.itemType == .image && savedItem.data.count > Const.largeBlobThreshold {
                if let row = await sqlManager.fetch(id: itemId),
                   let trimmed = sqlManager.rowToClipboardItem(row, loadFullData: false) {
                    savedItem = trimmed
                }
            }

            totalCount = await sqlManager.count()

            if item.itemType == .image {
                OCRService.shared.processImageItem(savedItem)
            }

            if DeckViewModel.shared.isSearching { 
                updateRecentItemsCache(with: savedItem)
                recordPresentationLiveInsert(savedItem)
                completion?(savedItem)
                return 
            }

            if !isPanelVisibleOrPresenting {
                updateRecentItemsCache(with: savedItem)
                completion?(savedItem)
                return
            }

            applyLiveInsert(savedItem)

            if DeckBuildFlags.isCloudSyncCompiledIn,
               DeckUserDefaults.iCloudSyncEnabled && shouldSyncToCloud {
                if itemId > 0 {
                    Task.detached(priority: .utility) {
                        await CloudSyncService.shared.syncItem(id: itemId)
                    }
                }
            }

            completion?(savedItem)
        }
    }
    
    func moveItemToFirst(_ item: ClipboardItem) {
        // Keep recent cache in sync with panel ordering so Cursor Assistant
        // (which reads recentItemsCache first) stays consistent after paste.
        var cacheTarget = item

        if let index = items.firstIndex(where: { $0.uniqueId == item.uniqueId }) {
            let existing = items[index]
            cacheTarget = existing
            if index != 0 {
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

    func deleteItem(_ item: ClipboardItem, shouldSyncToCloud: Bool = true) {
        guard let id = item.id else {
            log.warn("deleteItem: item.id is nil, cannot delete")
            return
        }

        let uniqueId = item.uniqueId
        let lanItem = item.pasteboardType == .fileURL ? item : nil
        log.info("deleteItem: deleting item with id=\(id)")
        Task {
            guard let deleted = await sqlManager.delete(id: id) else { return }

            totalCount = await sqlManager.count()
            removeFromLoadedItems(id: id)
            await log.info("deleteItem: item removed from memory, remaining count=\(items.count)")

            if DeckBuildFlags.isCloudSyncCompiledIn,
               DeckUserDefaults.iCloudSyncEnabled && shouldSyncToCloud {
                Task.detached(priority: .utility) {
                    await CloudSyncService.shared.deleteItem(uniqueId: uniqueId)
                }
            }
            await removeDeletedAttachments(deleted, lanItem: lanItem)
        }
    }

    func markMissingFileItem(_ item: ClipboardItem) {
        guard !item.isMissingFile else { return }
        item.isMissingFile = true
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
                _ = await DeckDataStore.shared.deleteItemByUniqueId(uniqueId)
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
    
    func updateItem(id: Int64, item: ClipboardItem) {
        Task {
            await sqlManager.update(id: id, item: item)
        }
    }
    
    func updateItemTag(itemId: Int64, tagId: Int) {
        if let item = items.first(where: { $0.id == itemId }) {
            if tagId == DeckTag.importantTagId && item.isTemporary {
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

    /// Updates an item's searchText (used for OCR results)
    func updateItemSearchText(itemId: Int64, searchText: String) async {
        searchTextOverrides[itemId] = searchText
        if let item = items.first(where: { $0.id == itemId }) {
            item.searchText = searchText
            let ocrLength = item.ocrTextForImage?.count ?? 0
            await log.debug(
                "OCR: In-memory update id=\(itemId) len=\(searchText.count) type=\(item.itemType.rawValue) pasteboard=\(item.pasteboardType.rawValue) fileURLImage=\(item.isFileURLImage) ocrLen=\(ocrLength)"
            )
            SearchService.shared.invalidatePreparedTextCache(for: item.uniqueId)
            await SmartContentCache.shared.invalidate(id: item.uniqueId)
        }

        await sqlManager.updateSearchText(id: itemId, searchText: searchText)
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

            totalCount = await sqlManager.count()
            items.removeAll { $0.timestamp < deadlineTimestamp && $0.tagId == -1 }
            await removeDeletedAttachments(result)
        }
    }

    func clearTransientVisualCachesForPanelDismiss() {
        var visited = Set<String>()

        func clear(_ item: ClipboardItem) {
            guard visited.insert(item.uniqueId).inserted else { return }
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
            await BlobStorage.shared.clearUnreferenced(in: directory)
            completion?()
        }
    }

    func clearHistoryAndReset() -> URL? {
        cancelInFlightTasksForReset()
        guard let directory = sqlManager.deleteAll() else { return nil }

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
