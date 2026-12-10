// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

@preconcurrency import SQLite

extension DeckDataStore {
    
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

    func updateItemTagById(id: Int64, tagId: Int, cancelAutoDeletion: Bool = true) async {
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

        if cancelAutoDeletion && tagId != -1 {
            SmartRuleService.shared.cancelAutoDeletion(itemId: id)
        }
    }

    func deleteItemById(id: Int64, isUpkeep: Bool = false) async {
        let rowItem = items.first(where: { $0.id == id })
        guard let deleted = await sqlManager.delete(id: id, isUpkeep: isUpkeep) else { return }
        applyHistoryCount(await readHistoryCount())
        removeFromLoadedItems(id: id)
        await removeDeletedAttachments(deleted, lanItem: rowItem)
    }
}
