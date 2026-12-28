// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI
import Foundation

extension HistoryListView {
    func shouldLoadMore(at index: Int) -> Bool {
        HistoryViewportPagingPolicy.shouldLoadMore(
            at: index,
            itemCount: dataStore.items.count,
            hasMoreData: dataStore.hasMoreData
        )
    }

    func updateAdaptiveInitialPageSizeHint() {
        let metrics: HistoryViewportPagingPolicy.InitialPageMetrics
        if vm.layoutMode == .vertical {
            let stripViewport = interaction.verticalStrip?.currentViewportExtent ?? 0
            let fallbackViewport = Double(MainWindowController.shared.window?.frame.height ?? NSScreen.main?.visibleFrame.height ?? 1000)
            let viewport = stripViewport > 0 ? stripViewport : fallbackViewport
            let pitch = vm.usesCompactRows
                ? Double(Const.verticalCompactRowHeight + Const.verticalCompactRowSpace)
                : Double(Const.verticalRowHeight + Const.verticalRowSpace)
            let insets = Double(verticalListTopInset + verticalListBottomInset)
            metrics = .init(viewportExtent: viewport, itemPitch: pitch, insetOverhead: insets)
        } else {
            let stripViewport = interaction.historyStrip?.currentViewportExtent ?? 0
            let fallbackViewport = Double(MainWindowController.shared.window?.frame.width ?? NSScreen.main?.visibleFrame.width ?? 1440)
            let viewport = stripViewport > 0 ? stripViewport : fallbackViewport
            let pitch = Double(vm.horizontalCardSize + Const.cardSpace)
            metrics = .init(viewportExtent: viewport, itemPitch: pitch, insetOverhead: Double(Const.cardSpace * 2))
        }
        dataStore.adaptivePresentationPageSizeHint = HistoryViewportPagingPolicy.adaptiveInitialPageSize(for: metrics)
    }

    private func currentHistoryViewportMetrics(
        fallbackVisibleRange: ClosedRange<Int>?
    ) -> (visibleRange: ClosedRange<Int>?, contentExtent: Double, viewportExtent: Double) {
        if vm.layoutMode == .vertical, let strip = interaction.verticalStrip {
            return (
                visibleRange: fallbackVisibleRange ?? strip.currentVisibleRange ?? interaction.lastVisibleRange,
                contentExtent: strip.currentContentExtent,
                viewportExtent: strip.currentViewportExtent
            )
        }
        if vm.layoutMode == .horizontal, let strip = interaction.historyStrip {
            let offset = shouldShowFeedbackSurveyCard ? 1 : 0
            let adjusted = strip.currentVisibleRange.map { max(0, $0.lowerBound - offset)...max(0, $0.upperBound - offset) }
            return (
                visibleRange: fallbackVisibleRange ?? adjusted ?? interaction.lastVisibleRange,
                contentExtent: strip.currentContentExtent,
                viewportExtent: strip.currentViewportExtent
            )
        }
        return (fallbackVisibleRange ?? interaction.lastVisibleRange, 0, 0)
    }

    func reevaluateAutomaticPagingIfNeeded(
        visibleRange: ClosedRange<Int>? = nil,
        publication: UInt64? = nil
    ) {
        let currentPublication = publication ?? dataStore.searchPublicationSerial
        guard currentPublication == dataStore.searchPublicationSerial else { return }
        let metrics = currentHistoryViewportMetrics(fallbackVisibleRange: visibleRange)
        if pagingReadyPublication != currentPublication,
           HistoryViewportPagingPolicy.shouldUnlockPaging(
               visibleRange: metrics.visibleRange,
               itemCount: dataStore.items.count,
               contentExtent: metrics.contentExtent,
               viewportExtent: metrics.viewportExtent
           ) {
            allowPagingForCurrentPublication()
        }
        let decision = HistoryViewportPagingPolicy.evaluateAutomaticPaging(
            .init(
                isPanelActive: dataStore.isPanelActive,
                isLoading: dataStore.isLoading,
                hasMoreData: dataStore.hasMoreData,
                publication: currentPublication,
                pagingReadyPublication: pagingReadyPublication,
                itemCount: dataStore.items.count,
                visibleRange: metrics.visibleRange,
                contentExtent: metrics.contentExtent,
                viewportExtent: metrics.viewportExtent
            )
        )
        switch decision {
        case .none:
            break
        case .deferUntilActiveOrIdle(let deferredPub):
            if deferredPagingPublication != deferredPub {
                deferredPagingPublication = deferredPub
            }
        case .loadNextPage:
            if deferredPagingPublication != nil {
                deferredPagingPublication = nil
            }
            dataStore.loadNextPage()
        }
    }

    // MARK: - Horizontal Scroll Content

    /// The AppKit strip, unless the defaults key `DeckHistoryStripDisabled` asks for the SwiftUI stack.
    static var usesHistoryStrip: Bool {
        !UserDefaults.standard.bool(forKey: "DeckHistoryStripDisabled")
    }

    @ViewBuilder
    func horizontalHistory() -> some View {
        if Self.usesHistoryStrip {
            horizontalStripContent()
        } else {
            horizontalScrollContent()
        }
    }

    func horizontalStripContent() -> some View {
        let items = displayItems
        let publication = dataStore.searchPublicationSerial
        let quickPasteNumbers = quickPasteOverlayMap(for: items)
        var queuePositions: [ClipboardItem.ID: Int] = [:]
        if !pasteQueue.queue.isEmpty {
            queuePositions.reserveCapacity(pasteQueue.queue.count)
            for (idx, queued) in pasteQueue.queue.enumerated() {
                if let id = queued.id, queuePositions[id] == nil {
                    queuePositions[id] = idx
                }
            }
        }
        let showsSurvey = shouldShowFeedbackSurveyCard
        let offset = showsSurvey ? 1 : 0

        let configuration = HistoryStripView.ClipboardConfiguration(
            showsSurvey: showsSurvey,
            surveyBlurred: isFeedbackSurveyCardBlurring,
            surveyFading: isFeedbackSurveyCardFading,
            surveyCollapsing: isFeedbackSurveyCardCollapsing,
            onOpenSurvey: openFeedbackSurvey,
            onHideSurvey: hideFeedbackSurvey,
            items: items,
            cardSize: vm.horizontalCardSize,
            selectedID: vm.areCardsFocused ? selectedId : nil,
            markedOrder: vm.markedItemIDs,
            quickPasteNumbers: quickPasteNumbers,
            queuePositions: queuePositions,
            blurringIDs: horizontallyBlurringItemIDs,
            fadingIDs: horizontallyFadingItemIDs,
            collapsingIDs: horizontallyCollapsingItemIDs,
            previewItemID: showPreviewId,
            draggedID: ClipItemDrag.shared.item?.uniqueId,
            onTap: { item in
                handleTap(on: item)
            },
            onTogglePreview: { itemId in
                let isShowing = showPreviewId == itemId && itemId != nil
                if isShowing {
                    showPreviewId = nil
                    isPreviewOpen = false
                } else {
                    showPreviewId = itemId
                    isPreviewOpen = itemId != nil
                }
            },
            onDelete: { item in
                deleteItem(item)
            }
        )
        return HistoryStrip(
            configuration: configuration,
            onAppear: { place in
                let index = place - offset
                if items.indices.contains(index) { requestAutomaticPage(at: index, publication: publication) }
            },
            onVisibleChange: { range in
                stripVisibilityChanged(range.map { ($0.lowerBound - offset)...($0.upperBound - offset) }, publication: publication)
            },
            onResolve: { strip in
                if interaction.historyStrip !== strip {
                    interaction.historyStrip = strip
                }
                if interaction.historyScrollView !== strip.scrollView {
                    interaction.historyScrollView = strip.scrollView
                }
            }
        )
        .onChange(of: pasteQueue.isQueueMode) { _, _ in
            refreshDisplayItems()
        }
    }

    /// A card of the strip: what `horizontalCard` builds, without what the strip does itself.
    func stripCard(
        for item: ClipboardItem,
        quickPasteNumbers: [ClipboardItem.ID: Int],
        trailingSpacing: CGFloat
    ) -> some View {
        let itemID = item.id
        let isBlurred = itemID.map { horizontallyBlurringItemIDs.contains($0) } ?? false
        let isFading = itemID.map { horizontallyFadingItemIDs.contains($0) } ?? false
        let isWidthCollapsing = itemID.map { horizontallyCollapsingItemIDs.contains($0) } ?? false
        return HorizontalCardRemovalSlot(
            cardWidth: vm.horizontalCardSize,
            trailingSpacing: trailingSpacing,
            isBlurred: isBlurred,
            isFading: isFading,
            isWidthCollapsing: isWidthCollapsing
        ) {
            ClipItemCardView(
                item: item,
                isSelected: isItemSelected(item),
                showPreview: makePreviewBinding(for: item.id),
                cardSize: vm.horizontalCardSize,
                isHorizontalLayout: true,
                quickPasteNumber: quickPasteNumbers[item.id],
                selectionNumber: selectionNumber(of: item),
                onDelete: { deleteItem(item) }
            )
            .onTapGesture {
                guard !isBlurred, !isFading, !isWidthCollapsing else { return }
                handleTap(on: item)
            }
        }
    }

    /// What `paginationVisibility` does for the stack: the first card in sight unlocks paging, and an
    /// under-filled viewport or tail visibility immediately triggers or defers loading the next page.
    func stripVisibilityChanged(_ range: ClosedRange<Int>?, publication: UInt64) {
        guard let range, publication == dataStore.searchPublicationSerial else { return }
        interaction.lastVisibleRange = range
        if !dataStore.items.isEmpty {
            let clampedLo = max(0, min(range.lowerBound, dataStore.items.count))
            let clampedHi = max(clampedLo, min(range.upperBound + 1, dataStore.items.count))
            // Throttle full-list eviction scans to 12-item window steps (matches padding = 12, zero extra RAM).
            if interaction.lastPayloadEvictionPublication != publication
                || (interaction.lastPayloadEvictionLower.map { abs(clampedLo - $0) >= 12 } ?? true) {
                interaction.lastPayloadEvictionPublication = publication
                interaction.lastPayloadEvictionLower = clampedLo
                dataStore.evictOffWindowPayloads(keeping: clampedLo..<clampedHi, padding: 12)
            }
        }
        reevaluateAutomaticPagingIfNeeded(visibleRange: range, publication: publication)
    }

    func horizontalScrollContent() -> some View {
        let items = displayItems
        let publication = dataStore.searchPublicationSerial
        let quickPasteNumbers = quickPasteOverlayMap(for: items)

        return ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: 0) {
                if shouldShowFeedbackSurveyCard {
                    HorizontalCardRemovalSlot(
                        cardWidth: vm.horizontalCardSize,
                        trailingSpacing: items.isEmpty ? 0 : Const.cardSpace,
                        isBlurred: isFeedbackSurveyCardBlurring,
                        isFading: isFeedbackSurveyCardFading,
                        isWidthCollapsing: isFeedbackSurveyCardCollapsing
                    ) {
                        FeedbackSurveyCardView(
                            cardSize: vm.horizontalCardSize,
                            isHorizontalLayout: true,
                            onOpenSurvey: openFeedbackSurvey,
                            onHide: hideFeedbackSurvey
                        )
                    }
                }

                ForEach(IndexedCollection(items), id: \.element.id) { index, item in
                    let isLast = items.index(after: index) == items.endIndex
                    horizontalCard(
                        for: item,
                        at: index,
                        publication: publication,
                        quickPasteNumbers: quickPasteNumbers,
                        trailingSpacing: isLast ? 0 : Const.cardSpace
                    )
                }
            }
            .padding(.horizontal, Const.cardSpace)
            .padding(.vertical, Const.space4)
            .background(
                EnclosingScrollViewFinder { scrollView in
                    interaction.historyScrollView = scrollView
                    scrollView.drawsBackground = false
                    scrollView.backgroundColor = .clear
                    scrollView.verticalScrollElasticity = .none
                    scrollView.horizontalScrollElasticity = .allowed
                }
            )
        }
        .scrollContentBackground(.hidden)
        // The cards' soft shadows reach past the 4pt vertical padding; let them draw instead of cutting them off.
        .scrollClipDisabled()
        .onChange(of: pasteQueue.isQueueMode) { _, _ in
            refreshDisplayItems()
        }
    }

    // MARK: - Vertical Scroll Content

    func verticalScrollContent() -> some View {
        let items = displayItems
        let publication = dataStore.searchPublicationSerial
        let quickPasteNumbers = quickPasteOverlayMap(for: items)
        var queuePositions: [ClipboardItem.ID: Int] = [:]
        if !pasteQueue.queue.isEmpty {
            queuePositions.reserveCapacity(pasteQueue.queue.count)
            for (idx, queued) in pasteQueue.queue.enumerated() {
                if let id = queued.id, queuePositions[id] == nil {
                    queuePositions[id] = idx
                }
            }
        }

        let configuration = VerticalHistoryStripView.Configuration(
            items: items,
            isCompact: vm.usesCompactRows,
            topInset: verticalListTopInset,
            bottomInset: verticalListBottomInset,
            selectedID: vm.areCardsFocused ? selectedId : nil,
            markedOrder: vm.markedItemIDs,
            quickPasteNumbers: quickPasteNumbers,
            queuePositions: queuePositions,
            draggedID: ClipItemDrag.shared.item?.uniqueId,
            showsSurvey: shouldShowFeedbackSurveyCard,
            surveyCardSize: vm.horizontalCardSize,
            onOpenSurvey: openFeedbackSurvey,
            onHideSurvey: hideFeedbackSurvey,
            onTap: { item in
                handleTap(on: item)
            },
            onTogglePreview: { itemId in
                let isShowing = showPreviewId == itemId && itemId != nil
                if isShowing {
                    showPreviewId = nil
                    isPreviewOpen = false
                } else {
                    showPreviewId = itemId
                    isPreviewOpen = itemId != nil
                }
            },
            onDelete: { item in
                deleteItem(item)
            }
        )

        return VerticalHistoryStrip(
            configuration: configuration,
            onAppear: { index in
                if items.indices.contains(index) {
                    requestAutomaticPage(at: index, publication: publication)
                }
            },
            onVisibleChange: { range in
                stripVisibilityChanged(range, publication: publication)
            },
            onResolve: { strip in
                if interaction.verticalStrip !== strip {
                    interaction.verticalStrip = strip
                }
                if interaction.historyScrollView !== strip.scrollView {
                    interaction.historyScrollView = strip.scrollView
                }
            }
        )
        .onChange(of: pasteQueue.isQueueMode) { _, _ in
            refreshDisplayItems()
        }
    }

    @ViewBuilder
    func horizontalCard(
        for item: ClipboardItem,
        at index: Int,
        publication: UInt64,
        quickPasteNumbers: [ClipboardItem.ID: Int],
        trailingSpacing: CGFloat
    ) -> some View {
        stripCard(
            for: item,
            quickPasteNumbers: quickPasteNumbers,
            trailingSpacing: trailingSpacing
        )
        .background { paginationVisibility(at: index, axis: .horizontal, publication: publication) }
        .onAppear { requestAutomaticPage(at: index, publication: publication) }
    }

    @ViewBuilder
    func verticalRow(
        for item: ClipboardItem,
        at index: Int,
        publication: UInt64,
        quickPasteNumbers: [ClipboardItem.ID: Int]
    ) -> some View {
        let isItemSelected = isItemSelected(item)
        let quickPasteNumber = quickPasteNumbers[item.id]

        ClipItemRowView(
            item: item,
            isSelected: isItemSelected,
            showPreview: makePreviewBinding(for: item.id),
            quickPasteNumber: quickPasteNumber,
            selectionNumber: selectionNumber(of: item),
            onDelete: { deleteItem(item) }
        )
        .onTapGesture {
            handleTap(on: item)
        }
        .background { paginationVisibility(at: index, axis: .vertical, publication: publication) }
        .onAppear { requestAutomaticPage(at: index, publication: publication) }
    }

    func allowPagingForCurrentPublication() {
        let publication = dataStore.searchPublicationSerial
        if pagingReadyPublication != publication {
            pagingReadyPublication = publication
            deferredPagingPublication = dataStore.hasMoreData ? publication : nil
        }
    }

    func requestAutomaticPage(at index: Int, publication: UInt64) {
        guard publication == dataStore.searchPublicationSerial, pagingReadyPublication == publication,
              shouldLoadMore(at: index) else { return }
        guard dataStore.isPanelActive, !dataStore.isLoading else {
            if deferredPagingPublication != publication {
                deferredPagingPublication = publication
            }
            return
        }
        if deferredPagingPublication != nil {
            deferredPagingPublication = nil
        }
        dataStore.loadNextPage()
    }

    @ViewBuilder
    func paginationVisibility(at index: Int, axis: Axis, publication: UInt64) -> some View {
        // Lazy rows can appear at the old offset before the first item of a new result is visible.
        if index == 0, pagingReadyPublication != publication {
            Color.clear
                .onGeometryChange(for: UInt64?.self) { geometry in
                    Self.isVisibleInHistoryViewport(geometry, axis: axis) ? publication : nil
                } action: { visiblePublication in
                    if visiblePublication == dataStore.searchPublicationSerial {
                        allowPagingForCurrentPublication()
                    }
                }
        } else if deferredPagingPublication == publication, shouldLoadMore(at: index) {
            let ready = pagingReadyPublication == publication && dataStore.isPanelActive && !dataStore.isLoading
            Color.clear
                .onGeometryChange(for: Bool.self) { geometry in
                    ready && Self.isVisibleInHistoryViewport(geometry, axis: axis)
                } action: { visible in
                    if visible, deferredPagingPublication == publication {
                        requestAutomaticPage(at: index, publication: publication)
                    }
                }
        }
    }

    nonisolated static func isVisibleInHistoryViewport(_ geometry: GeometryProxy, axis: Axis) -> Bool {
        guard let bounds = geometry.bounds(of: .scrollView(axis: axis)) else { return false }
        let frame = geometry.frame(in: .scrollView(axis: axis))
        return frame.intersects(CGRect(origin: .zero, size: bounds.size))
    }
}
