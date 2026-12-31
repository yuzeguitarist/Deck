// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#if DEBUG
import Foundation

extension CloudSyncCheck {
    func expandingHistory(tag: Int) async throws {
        try await checkExpansion(tag: tag, keyword: "")
        try await checkExpansion(tag: tag, keyword: "canyon")
        try await checkExpansion(tag: tag, keyword: "valley", windowSize: Const.pageSize)
    }

    private func checkExpansion(tag: Int, keyword: String, windowSize: Int? = nil) async throws {
        var rules = SearchRuleFilters()
        if keyword.isEmpty { rules.excludeLanguages = [.swift] }
        func search() async throws {
            store.search(keyword: keyword, typeFilter: nil, tagId: tag, ruleFilters: rules, searchMode: .exact)
            try await store.searchTask?.value
        }
        try await search()
        let window = windowSize ?? store.searchCacheCandidateLimit
        guard window > 1, store.items.isEmpty else { throw Failure(description: "expected a new filtered history") }
        let ids = await database.insertBatch((0..<(window + 3)).map { clip("trail marker \(keyword) \($0)", age: Int64($0), tagId: tag) })
        try await search()
        while store.items.count < window && store.hasMoreData {
            store.loadNextPage()
            await store.paginationTask?.value
        }
        guard ids.count == window + 3, store.items.compactMap(\.id) == Array(ids.prefix(window)), store.hasMoreData else {
            throw Failure(description: "missing full first search window")
        }

        // Between reading the next batch and displaying it, a visible result merges with its
        // neighbour and a different clip in the pending batch disappears.
        store.benchmarkBeforeSearchPublication = { [store] _ in
            store.benchmarkBeforeSearchPublication = nil
            _ = await store.replaceText(of: store.items[1], with: store.items[0].searchText)
            await store.deleteItemById(id: ids[window + 1])
        }
        defer { store.benchmarkBeforeSearchPublication = nil }
        store.loadNextPage()
        await store.paginationTask?.value
        await store.searchCacheTask?.value
        guard await database.fetch(id: ids[1]) == nil, await database.fetch(id: ids[window + 1]) == nil else {
            throw Failure(description: "the two removals did not commit during expansion")
        }
        let expected = ids.filter { $0 != ids[1] && $0 != ids[window + 1] }
        let loaded = store.items.compactMap(\.id)
        try await expect(loaded == expected && !store.hasMoreData,
                         "expanding a filtered search after a merge (window \(window)) ended in \(loaded.suffix(3)) instead of \(expected.suffix(3))")
    }
}
#endif
