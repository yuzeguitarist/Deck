// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

@preconcurrency import SQLite

extension DeckDataStore {
    
    func fetchRecent(count: Int, typeFilter: [String]? = nil) async -> [ClipboardItem] {
        var filter: Expression<Bool>?
        
        if let types = typeFilter, !types.isEmpty {
            filter = types.contains(Col.itemType)
        }
        
        let rows = await sqlManager.fetchListPage(filter: filter, limit: count, cursor: nil)
        return await mapRowsToItems(rows)
    }

    /// Fetches all items under a tag, for group sharing
    func fetchAllItemsForTag(_ tagId: Int) async -> [ClipboardItem] {
        let rows = await sqlManager.search(filter: Col.tagId == tagId)
        return await mapRowsToItems(rows)
    }

    func fetchItems(ids: [Int64]) async -> [ClipboardItem] {
        // One batched query instead of N separate queries
        let rows = await sqlManager.fetchBatch(ids: ids)
        let items = await mapRowsToItems(rows)

        // Sort the results by the original ids order
        let idToItem = Dictionary(uniqueKeysWithValues: items.compactMap { item -> (Int64, ClipboardItem)? in
            guard let id = item.id else { return nil }
            return (id, item)
        })
        return ids.compactMap { idToItem[$0] }
    }

    func searchItems(keyword: String, limit: Int) async -> [ClipboardItem] {
        guard limit > 0 else { return [] }
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return await fetchRecent(count: limit)
        }
        let parsed = SearchRuleParser.parseUserQuery(trimmed)
        guard !parsed.keyword.isEmpty || !parsed.ruleFilters.isEmpty else { return [] }
        let result = await searchItemsForAI(
            keyword: parsed.keyword,
            typeFilter: nil,
            tagId: -1,
            ruleFilters: parsed.ruleFilters,
            preferredMode: DeckUserDefaults.searchMode,
            useAutoMode: false,
            limit: limit
        )
        return result?.items ?? []
    }

    /// Fetches clipboard records by source app (for Shortcuts)
    func fetchByApp(appName: String, limit: Int) async -> [ClipboardItem] {
        let trimmed = appName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard limit > 0, !trimmed.isEmpty else { return [] }
        let filters = SearchRuleFilters(appNames: [trimmed])
        let result = await searchItemsForAI(
            keyword: "",
            typeFilter: nil,
            tagId: -1,
            ruleFilters: filters,
            preferredMode: .exact,
            useAutoMode: false,
            limit: limit
        )
        return result?.items ?? []
    }

    func clearAll() async {
        guard let directory = clearHistoryAndReset() else { return }
        await BlobStorage.shared.clearUnreferenced(in: directory)
    }

    func getCount(typeFilter: [String]? = nil) async -> Int {
        return await sqlManager.count(typeFilter: typeFilter)
    }

    func updateItemTagById(
        id: Int64, tagId: Int, cancelAutoDeletion: Bool = true,
        storageGeneration: UInt64 = DeckSQLManager.shared.currentStorageGeneration
    ) async {
        guard await sqlManager.updateItemTag(id: id, tagId: tagId, storageGeneration: storageGeneration),
              sqlManager.currentStorageGeneration == storageGeneration else { return }
        forEachLoadedItem(id: id) { $0.updateTag(tagId) }

        if cancelAutoDeletion && tagId != -1 {
            SmartRuleService.shared.cancelAutoDeletion(itemId: id)
        }
    }

    func deleteItemById(id: Int64, isUpkeep: Bool = false) async {
        _ = await deleteOutsidePanel(.row(id), isUpkeep: isUpkeep)
    }
}
