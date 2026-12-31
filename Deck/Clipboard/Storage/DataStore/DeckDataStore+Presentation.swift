// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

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
        if !isFiltered,
           !isSearchCacheActive,
           lastSearchContext == nil,
           currentPage == 0,
           !isLoading,
           !hasNewerDataBeforeCurrentWindow,
           lastChangeType != .listTail,
           lastChangeType != .loadPrevious,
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
        let source = presentationSource

        preparedTask = Task(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            let pageLimit = self.adaptiveInitialPresentationPageSize
            let rows = await self.sqlManager.fetchListPage(limit: pageLimit, cursor: nil)
            let loaded = await self.sqlManager.preparePresentationItems(rows)
            guard !Task.isCancelled, self.preparedGeneration == generation else { return }
            guard let loaded, self.presentationSource == source else {
                self.retryPreparedPresentation()
                return
            }
            let snapshotItems = self.mergePresentationLiveInserts(into: loaded)
            let snapshotTotalCount = max(self.totalCount, snapshotItems.count)

            self.preparedSnapshot = PreparedSnapshot(
                source: source,
                items: snapshotItems,
                totalCount: snapshotTotalCount,
                hasMoreData: rows.count == pageLimit || snapshotTotalCount > snapshotItems.count,
                cursor: self.sqlManager.cursor(from: rows.last)
            )

            if self.preparedCommitWhenReady || (self.preparedCommitArmed && self.isPanelActive) {
                guard self.commitPreparedSnapshotIfAvailable() else { return }
            }

            let reading = await self.readHistoryCount(reusingUnchanged: true)
            guard !Task.isCancelled, self.preparedGeneration == generation,
                  self.presentationSource == source,
                  self.applyHistoryCount(reading) else { return }

            let totalCount = reading.count
            if let snapshot = self.preparedSnapshot {
                self.preparedSnapshot = PreparedSnapshot(
                    source: snapshot.source,
                    items: snapshot.items,
                    totalCount: max(totalCount, snapshot.items.count),
                    hasMoreData: snapshot.hasMoreData || totalCount > snapshot.items.count,
                    cursor: snapshot.cursor
                )
            } else if self.isPanelActive && self.lastChangeType == .reset {
                self.hasMoreData = totalCount > self.items.count
            }
        }
    }

    private var presentationSource: PreparedSnapshot.Source {
        .init(storageGeneration: sqlManager.currentStorageGeneration, encryptedScope: sqlManager.encryptedSearchScope)
    }

    func retryPreparedPresentation() {
        let commitWhenReady = preparedCommitWhenReady || preparedCommitArmed
        presentationLiveInserts.removeAll(keepingCapacity: true)
        prepareInitialData(commitWhenReady: commitWhenReady)
    }

    @discardableResult
    private func commitPreparedSnapshotIfAvailable() -> Bool {
        guard let snapshot = preparedSnapshot else { return false }
        guard snapshot.source == presentationSource else {
            retryPreparedPresentation()
            return false
        }
        let committedItems = mergePresentationLiveInserts(into: snapshot.items)
        // The restarted read may precede the write of an edit already visible on a repaired card.
        if !preparedSourceRepairIDs.isEmpty {
            let live = Dictionary((items + recentItemsCache).map { ($0.uniqueId, $0) }) { first, _ in first }
            for item in committedItems {
                guard let id = item.id, preparedSourceRepairIDs.contains(id), let current = live[item.uniqueId], current.id == id else { continue }
                item.customTitle = current.customTitle
                item.updateTag(current.tagId)
            }
            preparedSourceRepairIDs.removeAll()
        }
        let committedTotalCount = max(snapshot.totalCount, totalCount, committedItems.count)
        preparedSnapshot = nil
        preparedCommitArmed = false
        preparedCommitWhenReady = false
        preparedCommittedDuringPresentation = true
        presentationLiveInserts.removeAll(keepingCapacity: true)

        cancelSupersededSearch()
        resetSearchCache()
        isLoading = false
        currentPage = 0
        paginationCursor = nil
        currentFilter = nil
        currentRuleFilters = .init()
        isFiltered = false
        lastChangeType = .reset

        items = committedItems
        paginationCursor = sqlManager.cursor(from: committedItems.last) ?? snapshot.cursor
        totalCount = committedTotalCount
        cacheRecentItems(committedItems)
        hasMoreData = snapshot.hasMoreData || committedTotalCount > committedItems.count
        hasNewerDataBeforeCurrentWindow = false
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
        presentationLiveInserts.removeAll(keepingCapacity: true)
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
        presentationLiveInserts.removeAll(keepingCapacity: true)
    }

    /// Preload the last lightweight history snapshot before the panel becomes visible.
    /// Doing this before the animation starts avoids the "blank first, then cards" flash
    /// without forcing a fresh DB snapshot to commit during the animation.
    func primePresentationCacheIfNeeded() {
        guard !isPanelActive else { return }
        guard items.isEmpty else { return }
        _ = applyRecentItemsCacheIfNeeded()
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
                let appliedCache = applyRecentItemsCacheIfNeeded()
                if appliedCache || !items.isEmpty {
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
        let shouldCache = !isFiltered && !isSearchCacheActive && currentRuleFilters.isEmpty
            && lastChangeType != .search && lastChangeType != .listTail && lastChangeType != .loadPrevious
        // Keep only the first screen warm: list rows carry their full text, so a
        // closed panel holding a whole page kept tens of MB of history in memory.
        let warmLimit = adaptiveInitialPresentationPageSize
        if shouldCache && !items.isEmpty {
            cacheRecentItems(items, limit: warmLimit)
        }

        cancelSupersededSearch()
        resetSearchCache()
        isLoading = false
        currentPage = 0
        paginationCursor = nil
        currentFilter = nil
        currentRuleFilters = .init()
        isFiltered = false
        lastChangeType = .reset

        if items.count > warmLimit {
            items = Array(items.prefix(warmLimit))
        }
        for item in items {
            item.evictTransientPayloads()
        }
        for item in recentItemsCache {
            item.evictTransientPayloads()
        }
        presentationLiveInserts.removeAll(keepingCapacity: false)
        hasMoreData = HistoryViewportPagingPolicy.cachedHasMoreData(
            totalCount: totalCount,
            cachedCount: items.count,
            expectedPageSize: warmLimit
        )
        hasNewerDataBeforeCurrentWindow = false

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

    func applyLiveInsert(_ savedItem: ClipboardItem) {
        items.removeAll { $0.uniqueId == savedItem.uniqueId }
        items.insert(savedItem, at: 0)
        if items.count > Const.pageSize, !keepsListPosition {
            items = Array(items.prefix(Const.pageSize))
        }
        hasMoreData = hasMoreData || totalCount > items.count || items.count >= Const.pageSize
        hasNewerDataBeforeCurrentWindow = false
        lastChangeType = keepsListPosition ? .update : .reset
        updateRecentItemsCache(with: savedItem)
        recordPresentationLiveInsert(savedItem)
    }

    func recordPresentationLiveInsert(_ savedItem: ClipboardItem) {
        guard isPanelPresenting || isPreparingInitialPresentation || preparedSnapshot != nil else { return }

        presentationLiveInserts.removeAll { $0.uniqueId == savedItem.uniqueId }
        presentationLiveInserts.insert(savedItem, at: 0)
        if presentationLiveInserts.count > Const.pageSize {
            presentationLiveInserts = Array(presentationLiveInserts.prefix(Const.pageSize))
        }

        guard let snapshot = preparedSnapshot, snapshot.source == presentationSource else { return }
        let mergedItems = mergePresentationLiveInserts(into: snapshot.items)
        preparedSnapshot = PreparedSnapshot(
            source: snapshot.source,
            items: mergedItems,
            totalCount: max(snapshot.totalCount, totalCount, mergedItems.count),
            hasMoreData: snapshot.hasMoreData || totalCount > mergedItems.count,
            cursor: snapshot.cursor
        )
    }

    private func mergePresentationLiveInserts(into baseItems: [ClipboardItem]) -> [ClipboardItem] {
        guard !presentationLiveInserts.isEmpty else { return baseItems }

        var seen = Set<String>()
        var merged: [ClipboardItem] = []
        merged.reserveCapacity(min(Const.pageSize, presentationLiveInserts.count + baseItems.count))

        for item in presentationLiveInserts {
            guard seen.insert(item.uniqueId).inserted else { continue }
            merged.append(item)
            if merged.count >= Const.pageSize { return merged }
        }

        for item in baseItems {
            guard seen.insert(item.uniqueId).inserted else { continue }
            merged.append(item)
            if merged.count >= Const.pageSize { break }
        }

        return merged
    }

    private func releaseMemory() {
        cancelSupersededSearch()
        resetSearchCache()
        isLoading = false
        currentPage = 0
        paginationCursor = nil
        currentFilter = nil
        currentRuleFilters = .init()
        isFiltered = false
        hasMoreData = false
        hasNewerDataBeforeCurrentWindow = false
        lastChangeType = .reset
        let preservedPresentationCache = !recentItemsCache.isEmpty ? recentItemsCache : items
        cacheRecentItems(preservedPresentationCache, limit: memoryPressurePresentationCacheLimit)
        items.removeAll(keepingCapacity: false)
    }
}
