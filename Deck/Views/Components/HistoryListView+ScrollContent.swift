// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI
import Foundation
import AppKit
import Carbon

extension HistoryListView {
    // MARK: - Horizontal Scroll Content

    func horizontalScrollContent(proxy: ScrollViewProxy) -> some View {
        let items = displayItems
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
        .onChange(of: selectedId) { _, newId in
            handleSelectionChange(to: newId, proxy: proxy)
        }
        .onChange(of: scrollRequestToken) { _, _ in
            scrollToItem(id: selectedId, proxy: proxy)
        }
        .onChange(of: pasteQueue.isQueueMode) { _, _ in
            refreshDisplayItems()
        }
    }

    // MARK: - Vertical Scroll Content

    func verticalScrollContent(proxy: ScrollViewProxy) -> some View {
        let items = displayItems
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
                    verticalRow(for: item, at: index, quickPasteNumbers: quickPasteNumbers)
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
        .scrollContentBackground(.hidden)
        .onChange(of: selectedId) { _, newId in
            handleSelectionChange(to: newId, proxy: proxy)
        }
        .onChange(of: scrollRequestToken) { _, _ in
            scrollToItem(id: selectedId, proxy: proxy)
        }
        .onChange(of: pasteQueue.isQueueMode) { _, _ in
            refreshDisplayItems()
        }
    }

    @ViewBuilder
    func horizontalCard(
        for item: ClipboardItem,
        at index: Int,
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
        .onAppear {
            if shouldLoadMore(at: index) {
                dataStore.loadNextPage()
            }
        }
    }

    @ViewBuilder
    func verticalRow(
        for item: ClipboardItem,
        at index: Int,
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
        .onAppear {
            if shouldLoadMore(at: index) {
                dataStore.loadNextPage()
            }
        }
    }
}
