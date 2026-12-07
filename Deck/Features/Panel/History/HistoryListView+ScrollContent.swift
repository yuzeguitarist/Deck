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
                            onHideForCurrentSession: { requestHideFeedbackSurvey(.currentSession) },
                            onHidePermanently: { requestHideFeedbackSurvey(.permanently) }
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
            LazyVStack(spacing: Const.verticalRowSpace) {
                Color.clear
                    .frame(height: verticalListTopInset)
                    .id(verticalTopSpacerID)
                    .allowsHitTesting(false)

                if shouldShowFeedbackSurveyCard {
                    FeedbackSurveyCardView(
                        cardSize: vm.horizontalCardSize,
                        isHorizontalLayout: false,
                        onOpenSurvey: openFeedbackSurvey,
                        onHideForCurrentSession: hideFeedbackSurveyForCurrentSession,
                        onHidePermanently: hideFeedbackSurveyPermanently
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
        let isItemSelected = selectedId == item.id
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
        let isItemSelected = selectedId == item.id
        let quickPasteNumber = quickPasteNumbers[item.id]

        ClipItemRowView(
            item: item,
            isSelected: isItemSelected,
            showPreview: makePreviewBinding(for: item.id),
            quickPasteNumber: quickPasteNumber,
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
