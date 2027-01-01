// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

extension DeckDataStore {
    func startMemoryPressureMonitoring() {
        let queue = DispatchQueue.global(qos: .utility)
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: queue)
        source.setEventHandler(handler: Self.makeMemoryPressureEventHandler(source: source))
        source.resume()
        memoryPressureSource = source
    }

    private nonisolated static func makeMemoryPressureEventHandler(
        source: DispatchSourceMemoryPressure
    ) -> () -> Void {
        { [weak source] in
            let event = source?.data ?? []
            Task { @MainActor in
                Self.shared.handleMemoryPressure(event)
            }
        }
    }

    private func handleMemoryPressure(_ event: DispatchSource.MemoryPressureEvent) {
        panelEdits.discardUndo()
        // Only drop UI items when panel is not active to avoid breaking the visible UI.
        if !isPanelActive && (event.contains(.warning) || event.contains(.critical)) {
            releaseMemory()
        } else if event.contains(.critical) {
            // Under critical pressure, at least reset in-memory search results to reduce footprint.
            resetSearchCache()
        }

        sqlManager.clearSearchCache()
        SearchRuleFilters.clearLanguageCache()
        SemanticSearchService.shared.clearCache()
        SearchService.shared.clearPreparedTextCache()
        SmartTextService.shared.clearTransientCaches()
        searchMemoryTrimTask?.cancel()
        searchMemoryTrimTask = nil
        Task(priority: .utility) {
            await SmartContentCache.shared.clearAll()
            await trimSearchDatabaseMemory()
        }
    }

    func resetToDefault() {
        cancelSupersededSearch()

        // Already on the default list with no search state: avoid a redundant full reload (clearing the search field etc. triggers this often).
        if listOrder == .importantFirst,
           !isFiltered,
           !isSearchCacheActive,
           lastSearchContext == nil,
           currentPage == 0,
           !isLoading,
           !startsAtOldest,
           currentFilter == nil,
           currentRuleFilters.isEmpty {
            resetSearchCache()
            return
        }

        resetSearchCache()
        let resetSerial = searchSerial
        isLoading = true
        searchTask = Task(priority: .userInitiated) {
            defer { if self.searchSerial == resetSerial { self.searchTask = nil } }
            await loadInitialData(publishesSearchReset: true)
        }
    }

    func cancelSupersededSearch() {
        searchSerial &+= 1
        searchTask?.cancel()
        searchTask = nil
        paginationTask?.cancel()
        paginationTask = nil
        searchCacheTask?.cancel()
        searchCacheTask = nil
    }

    /// Prepare initial data without touching published state.
    /// The prepared snapshot can be committed once the panel animation completes.
    func prepareInitialData(commitWhenReady: Bool = false) {
        setPreparingInitialPresentation(items.isEmpty)
        preparedTask?.cancel()
        preparedTask = nil
        preparedSnapshot = nil
        preparedCommitArmed = false
        preparedCommitWhenReady = commitWhenReady
        preparedCommittedDuringPresentation = false
        preparedGeneration &+= 1
        let generation = preparedGeneration

        preparedTask = Task(priority: .userInitiated) { [weak self] in
            guard let self,
                  let window = await self.readOpeningWindow(limit: self.adaptiveInitialPresentationPageSize),
                  self.preparedGeneration == generation else { return }
            self.preparedSnapshot = PreparedSnapshot(source: self.listSource, window: window)

            if self.preparedCommitWhenReady || (self.preparedCommitArmed && self.isPanelActive) {
                guard self.commitPreparedSnapshotIfAvailable() else { return }
            }

            let reading = await self.readHistoryCount(reusingUnchanged: true)
            guard !Task.isCancelled, self.preparedGeneration == generation else { return }
            self.applyHistoryCount(reading)
        }
    }

    func retryPreparedPresentation() {
        let commitWhenReady = preparedCommitWhenReady || preparedCommitArmed
        prepareInitialData(commitWhenReady: commitWhenReady)
    }

    @discardableResult
    private func commitPreparedSnapshotIfAvailable() -> Bool {
        guard let snapshot = preparedSnapshot else { return false }
        guard snapshot.source == listSource else {
            retryPreparedPresentation()
            return false
        }
        // The restarted read may precede the write of an edit already visible on a repaired card.
        if !preparedSourceRepairIDs.isEmpty {
            let live = Dictionary((items + (openingWindow?.items ?? [])).map { ($0.uniqueId, $0) }) { first, _ in first }
            for item in snapshot.items {
                guard let id = item.id, preparedSourceRepairIDs.contains(id), let current = live[item.uniqueId], current.id == id else { continue }
                item.customTitle = current.customTitle
                item.updateTag(current.tagId)
            }
            preparedSourceRepairIDs.removeAll()
        }
        preparedSnapshot = nil
        preparedCommitArmed = false
        preparedCommitWhenReady = false
        preparedCommittedDuringPresentation = true

        cancelSupersededSearch()
        resetSearchCache()
        isLoading = false
        currentFilter = nil
        currentRuleFilters = .init()
        isFiltered = false
        openingWindow = snapshot.window
        showHistory(snapshot.window)
        totalCount = max(totalCount, items.count)
        setPreparingInitialPresentation(false)
        return true
    }

    func cancelPreparedSnapshot() {
        preparedSourceRepairIDs.removeAll()
        preparedCommitArmed = false
        preparedCommitWhenReady = false
        preparedCommittedDuringPresentation = false
        preparedTask?.cancel()
        preparedTask = nil
        preparedSnapshot = nil
        setPreparingInitialPresentation(false)
    }

    /// Mark the panel as already visible to the data pipeline as soon as the
    /// presentation starts. During the slide animation `isPanelActive` remains
    /// false to avoid arming every active-panel behavior, but newly saved
    /// clipboard items still need to refresh the currently appearing UI.
    func notePanelWillPresent() {
        isPanelPresenting = true
        cancelCloseOnlySearchMemoryTrim()
        sqlManager.cancelIdleWALCheckpoint()
        sqlManager.setEmbeddingBackfillPaused(true)
    }

    /// Preload the last lightweight history snapshot before the panel becomes visible.
    /// Doing this before the animation starts avoids the "blank first, then cards" flash
    /// without forcing a fresh DB snapshot to commit during the animation.
    func primePresentationCacheIfNeeded() {
        guard !isPanelActive else { return }
        showHistory(openingWindow)
    }

    func setPanelActive(_ active: Bool) {
        if active {
            cancelCloseOnlySearchMemoryTrim()
            sqlManager.cancelIdleWALCheckpoint()
            sqlManager.setEmbeddingBackfillPaused(true)
            // Arm commit for prepared data; if already available, commit before observers fire.
            preparedCommitArmed = true
            let didCommitPrepared = commitPreparedSnapshotIfAvailable()

            isPanelPresenting = false
            isPanelActive = true
            SemanticSearchService.shared.setPanelActive(active)
            if !didCommitPrepared && !preparedCommittedDuringPresentation {
                if let openingWindow { showHistory(openingWindow) }
                if !items.isEmpty {
                    setPreparingInitialPresentation(false)
                }
            }
        } else {
            isPanelPresenting = false
            isPanelActive = false
            panelEdits.discardUndo()
            SemanticSearchService.shared.setPanelActive(active)
            cancelPreparedSnapshot()
            trimForInactivePanel()
            sqlManager.setEmbeddingBackfillPaused(false)
            sqlManager.scheduleIdleWALCheckpoint(reason: "panel inactive")
        }
    }

    /// Evicts transient binary payloads (`previewData`, deferred `inlineData`, decoded thumbnails,
    /// and loaded long deferred text) on all off-window items while preserving item count, order,
    /// identity, and metadata (implements Lean-4-proved `SlidingWindowHydration`).
    func evictOffWindowPayloads(keeping visibleIDs: Set<Int64>) {
        guard !items.isEmpty else { return }
        for item in items {
            if let id = item.id, visibleIDs.contains(id) { continue }
            item.evictTransientPayloads()
        }
    }

    /// Range-based sliding-window eviction keeping `[visibleRange.lowerBound - padding ..< visibleRange.upperBound + padding]`.
    func evictOffWindowPayloads(keeping visibleRange: Range<Int>, padding: Int = 12) {
        let count = items.count
        guard count > 0 else { return }
        let keepLow = max(0, visibleRange.lowerBound - padding)
        let keepHigh = min(count, visibleRange.upperBound + padding)
        if keepLow > 0 {
            for index in 0..<keepLow {
                items[index].evictTransientPayloads()
            }
        }
        if keepHigh < count {
            for index in keepHigh..<count {
                items[index].evictTransientPayloads()
            }
        }
    }

    /// Keep a small warm cache when the panel closes to avoid full cold rebuilds on next open.
    private func trimForInactivePanel() {
        cancelSupersededSearch()
        resetSearchCache()
        isLoading = false
        currentFilter = nil
        currentRuleFilters = .init()
        isFiltered = false

        // Keep only the first screen warm: list rows carry their full text, so a
        // closed panel holding a whole page kept tens of MB of history in memory.
        openingWindow?.narrow(to: adaptiveInitialPresentationPageSize)
        showHistory(openingWindow)
        for item in items {
            item.evictTransientPayloads()
        }

        sqlManager.clearSearchCache(revokingEncryptedSearch: true)
        SearchService.shared.clearPreparedTextCache()
        SmartTextService.shared.clearTransientCaches()
        scheduleSearchMemoryTrim(includesWriterMap: true, onlyWhileClosed: true)
        SemanticSearchService.shared.clearCache()
        Task {
            await SmartContentCache.shared.clearAll()
        }
    }

    func cancelInFlightTasksForReset() {
        panelEdits.discardUndo()
        historyResetSerial &+= 1
        captureCountRefresh?.task.cancel()
        captureCountRefresh = nil
        cancelSupersededSearch()
        cancelPreparedSnapshot()
    }

    private func releaseMemory() {
        cancelSupersededSearch()
        resetSearchCache()
        isLoading = false
        currentFilter = nil
        currentRuleFilters = .init()
        isFiltered = false
        openingWindow?.narrow(to: memoryPressurePresentationCacheLimit)
        showHistory(nil)
    }
}
