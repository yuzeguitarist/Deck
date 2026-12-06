// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Dispatch
import Observation
@preconcurrency import SQLite

extension DeckDataStore {
    /// Migrates the database encryption state
    /// - Parameter encrypt: true to encrypt, false to decrypt
    /// - Returns: whether the migration succeeded. securityModeEnabled is updated only on success
    func resaveWithCurrentEncryption(encrypt: Bool) async -> Bool {
        let success = await sqlManager.migrateEncryption(encrypt: encrypt)

        guard success else {
            await log.error("Encryption migration failed, flag and key will not be changed")
            return false
        }

        // Important: update the security-mode flag only when the migration succeeded
        // Update the flag first, then reload data; otherwise loadInitialData would try to decrypt/encrypt using the old securityModeEnabled value
        DeckUserDefaults.securityModeEnabled = encrypt

        await loadInitialData()
        return true
    }
    
    func isDataEncrypted() -> Bool {
        return DeckUserDefaults.securityModeEnabled
    }
    
    // MARK: - App Intents Support
    
    func fetchRecent(count: Int, typeFilter: [String]? = nil) async -> [ClipboardItem] {
        var filter: Expression<Bool>?
        
        if let types = typeFilter, !types.isEmpty {
            filter = types.contains(Col.itemType)
        }
        
        let rows = await sqlManager.fetchListPage(filter: filter, limit: count, cursor: nil)
        return rows.compactMap { sqlManager.rowToClipboardItem($0, loadFullData: false) }
    }

    /// Fetches all items under a tag, for group sharing
    func fetchAllItemsForTag(_ tagId: Int) async -> [ClipboardItem] {
        let rows = await sqlManager.search(filter: Col.tagId == tagId)
        return rows.compactMap { sqlManager.rowToClipboardItem($0, loadFullData: false) }
    }
    
    func fetchItems(ids: [Int64]) async -> [ClipboardItem] {
        // One batched query instead of N separate queries
        let rows = await sqlManager.fetchBatch(ids: ids)
        let items = rows.compactMap { sqlManager.rowToClipboardItem($0, loadFullData: false) }

        // Sort the results by the original ids order
        let idToItem = Dictionary(uniqueKeysWithValues: items.compactMap { item -> (Int64, ClipboardItem)? in
            guard let id = item.id else { return nil }
            return (id, item)
        })
        return ids.compactMap { idToItem[$0] }
    }
    
    func searchItems(keyword: String, limit: Int) async -> [ClipboardItem] {
        let pattern = "%\(keyword)%"
        let customTitleLike = Expression<String>("IFNULL(custom_title, '')").like(pattern)
        let filter = Col.searchText.like(pattern) || Col.appName.like(pattern) || customTitleLike
        let rows = await sqlManager.fetchListPage(filter: filter, limit: limit, cursor: nil)
        return rows.compactMap { sqlManager.rowToClipboardItem($0, loadFullData: false) }
    }

    /// Fetches clipboard records by source app (for Shortcuts)
    func fetchByApp(appName: String, limit: Int) async -> [ClipboardItem] {
        let pattern = "%\(appName)%"
        let filter = Col.appName.like(pattern)
        let rows = await sqlManager.fetchListPage(filter: filter, limit: limit, cursor: nil)
        return rows.compactMap { sqlManager.rowToClipboardItem($0, loadFullData: false) }
    }
    
    func clearAll() async {
        guard let directory = clearHistoryAndReset() else { return }
        await BlobStorage.shared.clearUnreferenced(in: directory)
    }
    
    func getCount(typeFilter: [String]? = nil) async -> Int {
        return await sqlManager.count(typeFilter: typeFilter)
    }
    
    func updateItemTagById(id: Int64, tagId: Int) async {
        if let index = items.firstIndex(where: { $0.id == id }) {
            if tagId == DeckTag.importantTagId && items[index].isTemporary {
                await log.warn("updateItemTagById: skip important tag for temporary item id=\(id)")
                return
            }
        }
        await sqlManager.updateItemTag(id: id, tagId: tagId)
        if let index = items.firstIndex(where: { $0.id == id }) {
            items[index].tagId = tagId
        }

        if tagId != -1 {
            SmartRuleService.shared.cancelAutoDeletion(itemId: id)
        }
    }
    
    func deleteItemById(id: Int64) async {
        let rowItem = items.first(where: { $0.id == id })
        guard let deleted = await sqlManager.delete(id: id) else { return }
        applyHistoryCount(await readHistoryCount())
        removeFromLoadedItems(id: id)
        await removeDeletedAttachments(deleted, lanItem: rowItem)
    }

    func deleteItemByUniqueId(_ uniqueId: String, shouldSyncToCloud: Bool = true) async -> Bool {
        let trimmed = uniqueId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }

        if let item = items.first(where: { $0.uniqueId == trimmed }) {
            guard let id = item.id else {
                await log.warn("deleteItemByUniqueId: missing id for uniqueId=\(trimmed)")
                return false
            }

            guard let deleted = await sqlManager.delete(id: id) else { return false }

            applyHistoryCount(await readHistoryCount())
            removeFromLoadedItems(id: id)

            if DeckBuildFlags.isCloudSyncCompiledIn,
               DeckUserDefaults.iCloudSyncEnabled && shouldSyncToCloud {
                let uniqueId = item.uniqueId
                Task.detached(priority: .utility) {
                    await CloudSyncService.shared.deleteItem(uniqueId: uniqueId)
                }
            }

            await removeDeletedAttachments(deleted, lanItem: item)
            return true
        }

        guard let deleted = await sqlManager.delete(filter: Col.uniqueId == trimmed) else { return false }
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

    // MARK: - LAN Group Sharing

    /// Receives a group shared over the LAN
    func receiveGroup(name groupName: String, colorHex: String, items receivedItems: [ClipboardItem]) async {
        // 1. Find or create the group on the main thread (cheap)
        let targetTag = ensureTagExists(name: groupName, colorHex: colorHex)
        let receivingSearchSerial = searchSerial
        let shouldUpdateMemory = !isFiltered && !DeckViewModel.shared.isSearching
        let tagId = targetTag.id

        // 2. Set tagId on the main thread (ClipboardItem is MainActor-isolated)
        for item in receivedItems {
            item.tagId = tagId
            item.receivedFromLAN = true
        }

        // 3. Insert into the database off the main thread (does not block the UI)
        // Returns a (uniqueId, insertedId) mapping
        var idMap: [String: Int64] = [:]
        idMap.reserveCapacity(receivedItems.count)

        for item in receivedItems {
            let itemId = await sqlManager.insert(item: item)
            idMap[item.uniqueId] = itemId
        }

        // 4. Set ids and update the in-memory list in one main-thread pass (O(n) rather than O(n^2))
        for item in receivedItems {
            item.id = idMap[item.uniqueId]
        }

        applyHistoryCount(await readHistoryCount())

        if shouldUpdateMemory, searchSerial == receivingSearchSerial {
            let newIds = Set(receivedItems.map(\.uniqueId))
            var merged = self.items.filter { !newIds.contains($0.uniqueId) }
            merged.insert(contentsOf: receivedItems, at: 0)
            if merged.count > Const.pageSize {
                merged = Array(merged.prefix(Const.pageSize))
            }
            self.items = merged
            hasMoreData = merged.count >= Const.pageSize
            hasNewerDataBeforeCurrentWindow = false
            lastChangeType = .reset
        }

        await log.info("Received group '\(groupName)' with \(receivedItems.count) items")
    }

    /// Finds or creates the tag with the given name
    /// - Returns: the found or newly created tag
    private func ensureTagExists(name: String, colorHex: String) -> DeckTag {
        var existingTags = DeckUserDefaults.userTags

        if let existing = existingTags.first(where: { $0.name == name }) {
            log.debug("receiveGroup: Using existing tag '\(name)' with id \(existing.id)")
            return existing
        }

        let maxId = (existingTags.map { $0.id }.max() ?? 4) + 1
        let colorIndex = DeckTag.colorIndex(from: colorHex)
        let newTag = DeckTag(
            id: maxId,
            name: name,
            colorIndex: colorIndex,
            isSystem: false
        )
        existingTags.append(newTag)
        DeckUserDefaults.userTags = existingTags

        log.info("receiveGroup: Created new tag '\(name)' with id \(maxId), colorIndex \(colorIndex)")

        DeckViewModel.shared.reloadTags()

        return newTag
    }

    func makeTransformedItem(from item: ClipboardItem, newText: String) -> ClipboardItem {
        let attributed = NSAttributedString(string: newText)
        let previewAttr = attributed.length > 250
            ? attributed.attributedSubstring(from: NSMakeRange(0, 250))
            : attributed
        let previewData = previewAttr.toData(with: item.pasteboardType)
        
        return ClipboardItem(
            pasteboardType: item.pasteboardType,
            data: newText.data(using: .utf8) ?? item.data,
            previewData: previewData,
            timestamp: item.timestamp,
            appPath: item.appPath,
            appName: item.appName,
            sourceAnchor: item.sourceAnchor,
            searchText: newText,
            contentLength: attributed.length,
            tagId: item.tagId,
            isTemporary: item.isTemporary,
            receivedFromLAN: item.receivedFromLAN,
            id: item.id,
            uniqueId: nil,
            blobPath: nil
        )
    }
}
