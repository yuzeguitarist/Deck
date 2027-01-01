// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

@preconcurrency import SQLite

extension DeckDataStore {
    func setPreparingInitialPresentation(_ isPreparing: Bool) {
        guard isPreparingInitialPresentation != isPreparing else { return }
        isPreparingInitialPresentation = isPreparing
    }
    
    func setup() {
        sqlManager.setup()
        Task {
            applyHistoryCount(await readHistoryCount())
            if isPanelActive {
                await loadInitialData()
            }
        }
    }
    
    func reinitializeStorage() {
        cancelInFlightTasksForReset()
        sqlManager.reinitialize()
        NotificationCenter.default.post(name: .historyStorageChanged, object: nil)
        Task {
            await loadInitialData()
        }
    }
    
    func getStoragePath() -> String {
        sqlManager.getStorageDirectory()
    }
    
    // MARK: - Data Operations
    
    func loadInitialData(publishesSearchReset: Bool = false) async {
        let startingSearchSerial = searchSerial
        currentPage = 0
        paginationCursor = nil
        currentFilter = nil
        currentRuleFilters = .init()
        isFiltered = false
        resetSearchCache()

        guard let opening = await readOpeningWindow(limit: adaptiveInitialPresentationPageSize),
              searchSerial == startingSearchSerial else { return }
        openingWindow = opening
        guard isPanelActive else {
            if publishesSearchReset { isLoading = false }
            return
        }

        isLoading = false
        showHistory(opening)
        if publishesSearchReset {
            searchPublicationSerial = startingSearchSerial
        }

        let reading = await readHistoryCount(reusingUnchanged: publishesSearchReset)
        guard !Task.isCancelled, searchSerial == startingSearchSerial else { return }
        applyHistoryCount(reading)
    }

    func fetchRecentItems(limit: Int, types: [ClipItemType]) async -> [ClipboardItem] {
        guard limit > 0 else { return [] }
        return await fetchRecent(count: limit, typeFilter: types.map(\.rawValue))
    }

    func fetchItem(uniqueId: String, loadFullData: Bool = true) async -> ClipboardItem? {
        if let cached = items.first(where: { $0.uniqueId == uniqueId }) {
            if loadFullData {
                _ = await SecurityService.prepareKey()
                _ = cached.resolvedData()
            }
            return cached
        }

        guard let row = await sqlManager.fetchRow(uniqueId: uniqueId) else { return nil }
        return await sqlManager.items(from: [row], loadFullData: loadFullData)?.first
    }
}
