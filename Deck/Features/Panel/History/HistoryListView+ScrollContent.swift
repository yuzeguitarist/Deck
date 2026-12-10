// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI
import Foundation

extension HistoryListView {
    func shouldLoadMore(at index: Int) -> Bool {
        guard dataStore.hasMoreData, dataStore.items.indices.contains(index) else { return false }
        let triggerIndex = dataStore.items.count - 5
        return index >= triggerIndex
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
        let showsSurvey = shouldShowFeedbackSurveyCard
        let offset = showsSurvey ? 1 : 0
        var ids: [AnyHashable] = showsSurvey ? ["survey"] : []
        var collapsing: Set<Int> = isFeedbackSurveyCardCollapsing && showsSurvey ? [0] : []
        var raised: Set<Int> = []
        for (index, item) in items.enumerated() {
            ids.append(item.id.map(AnyHashable.init) ?? AnyHashable(ObjectIdentifier(item)))
            if let id = item.id, horizontallyCollapsingItemIDs.contains(id) { collapsing.insert(index + offset) }
            if quickPasteNumbers[item.id] != nil || selectionNumber(of: item) != nil { raised.insert(index + offset) }
        }
        let configuration = HistoryStripView.Configuration(
            ids: ids, cardSize: vm.horizontalCardSize, collapsing: collapsing, raised: raised
        ) { place in
            let margin = HistoryStripView.margin
            if showsSurvey, place == 0 {
                return AnyView(HorizontalCardRemovalSlot(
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
                .padding(margin))
            }
            let index = place - offset
            let item = items[index]
            return AnyView(stripCard(
                for: item, quickPasteNumbers: quickPasteNumbers,
                trailingSpacing: index == items.count - 1 ? 0 : Const.cardSpace
            )
            .padding(margin))
        }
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
                interaction.historyStrip = strip
                interaction.historyScrollView = strip.scrollView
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

    /// What `paginationVisibility` does for the stack: the first card in sight unlocks paging, and the last
    /// ones in sight load a deferred page.
    func stripVisibilityChanged(_ range: ClosedRange<Int>?, publication: UInt64) {
        guard let range, publication == dataStore.searchPublicationSerial else { return }
        if range.contains(0), pagingReadyPublication != publication {
            allowPagingForCurrentPublication()
        }
        guard deferredPagingPublication == publication, pagingReadyPublication == publication,
              dataStore.isPanelActive, !dataStore.isLoading else { return }
        if let index = range.reversed().first(where: shouldLoadMore(at:)) {
            requestAutomaticPage(at: index, publication: publication)
        }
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

        return ScrollView(.vertical, showsIndicators: false) {
            LazyVStack(spacing: vm.usesCompactRows ? Const.verticalCompactRowSpace : Const.verticalRowSpace) {
                Color.clear
                    .frame(height: verticalListTopInset)
                    .id(verticalTopSpacerID)
                    .allowsHitTesting(false)

                if shouldShowFeedbackSurveyCard {
                    FeedbackSurveyCardView(
                        cardSize: vm.horizontalCardSize,
                        isHorizontalLayout: false,
                        onOpenSurvey: openFeedbackSurvey,
                        onHide: hideFeedbackSurvey
                    )
                }

                ForEach(IndexedCollection(items), id: \.element.id) { index, item in
                    verticalRow(for: item, at: index, publication: publication, quickPasteNumbers: quickPasteNumbers)
                }

                Color.clear
                    .frame(height: verticalListBottomInset)
                    .allowsHitTesting(false)
            }
            .padding(.horizontal, Const.space8)
            .padding(.vertical, Const.space4)
            .background(
                EnclosingScrollViewFinder { scrollView in
                    interaction.historyScrollView = scrollView
                    scrollView.drawsBackground = false
                    scrollView.backgroundColor = .clear
                    scrollView.hasVerticalScroller = false
                    scrollView.horizontalScrollElasticity = .none
                    scrollView.verticalScrollElasticity = .allowed
                }
            )
        }
        .transaction(value: publication) { transaction in
            if #available(macOS 15.0, *) {
                transaction.scrollContentOffsetAdjustmentBehavior = .disabled
            }
        }
        .scrollContentBackground(.hidden)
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
        let isItemSelected = isItemSelected(item)
        let quickPasteNumber = quickPasteNumbers[item.id]
        let itemID = item.id
        let isBlurred = itemID.map { horizontallyBlurringItemIDs.contains($0) } ?? false
        let isFading = itemID.map { horizontallyFadingItemIDs.contains($0) } ?? false
        let isWidthCollapsing = itemID.map { horizontallyCollapsingItemIDs.contains($0) } ?? false

        HorizontalCardRemovalSlot(
            cardWidth: vm.horizontalCardSize,
            trailingSpacing: trailingSpacing,
            isBlurred: isBlurred,
            isFading: isFading,
            isWidthCollapsing: isWidthCollapsing
        ) {
            ClipItemCardView(
                item: item,
                isSelected: isItemSelected,
                showPreview: makePreviewBinding(for: item.id),
                cardSize: vm.horizontalCardSize,
                isHorizontalLayout: true,
                quickPasteNumber: quickPasteNumber,
                selectionNumber: selectionNumber(of: item),
                onDelete: { deleteItem(item) }
            )
            .onTapGesture {
                guard !isBlurred, !isFading, !isWidthCollapsing else { return }
                handleTap(on: item)
            }
        }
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
