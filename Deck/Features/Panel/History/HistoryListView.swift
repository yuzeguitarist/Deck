// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI
import Foundation
import AppKit

struct HistoryListView: View {
    @State var vm = DeckViewModel.shared
    @State var dataStore = DeckDataStore.shared
    @State var selectedId: ClipboardItem.ID?
    @State var showPreviewId: ClipboardItem.ID?
    @State var isPreviewOpen: Bool = false  // Track if preview was manually opened
    /// Context-aware reordered snapshot.
    ///
    /// IMPORTANT: Do not keep this as a mirror of `dataStore.items` when reordering is disabled.
    /// If `orderedItems` shares the same storage with `dataStore.items`, every pagination append
    /// can trigger an expensive Copy-on-Write full-buffer copy, spiking CPU and peak memory.
    @State var orderedItems: [ClipboardItem] = []
    @State var contextSnapshot: ContextAwareService.RankingSnapshot?
    @State var workspaceObserver: NSObjectProtocol?
    @State var interaction = HistoryListInteractionState()
    @State var scrollRequestToken: Int = 0
    @State var pagingReadyPublication: UInt64?
    @State var deferredPagingPublication: UInt64?
    @State var keyboardHandlerKey = "historyNavigation-\(UUID().uuidString)"
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @State var historyEdit: HistoryEdit?
    @State var isFeedbackSurveyCardBlurring = false
    @State var isFeedbackSurveyCardFading = false
    @State var isFeedbackSurveyCardCollapsing = false
    
    let doubleTapInterval: TimeInterval = 0.25
    let previewUpdateInterval: TimeInterval = 0.12
    @State var pasteQueue = PasteQueueService.shared
    @State var isQuickPasteModifierHeld = false
    @AppStorage(PrefKey.showAmbientBar.rawValue, store: DeckUserDefaults.storage) private var showAmbientBar = DeckUserDefaults.showAmbientBar
    @State var feedbackSurveyCard = FeedbackSurveyCardController.shared
    
    // MARK: - Enhanced Vim Mode (dd delete)
    let vimDoubleKeyInterval: TimeInterval = 0.5  // Time window for dd command
    let bottomBarHeight: CGFloat = 50
    let verticalTopSpacerID = "history-list-vertical-top-spacer"

    var verticalListTopInset: CGFloat {
        Const.verticalFloatingTopBarReservedHeight
    }

    var verticalListBottomInset: CGFloat {
        bottomBarHeight
    }

    var quickPasteNumberShortcutText: String {
        "\(DeckUserDefaults.quickPasteNumberModifier.symbol)1-9"
    }

    var queueQuickSelectBarHintText: String {
        switch DeckUserDefaults.queueQuickSelectAnchor {
        case .leftmost:
            return String.localizedStringWithFormat(
                NSLocalizedString("%@ 从最左侧开始", comment: "Queue quick select hint: leftmost"),
                quickPasteNumberShortcutText
            )
        case .focused:
            return String.localizedStringWithFormat(
                NSLocalizedString("%@ 从聚焦卡片开始", comment: "Queue quick select hint: focused"),
                quickPasteNumberShortcutText
            )
        }
    }

    var queueSelectedCountText: String {
        String.localizedStringWithFormat(
            NSLocalizedString("%lld 项已选", comment: "Queue selected count"),
            Int64(pasteQueue.queue.count)
        )
    }
    
    /// Items with context-aware reordering applied
    var displayItems: [ClipboardItem] {
        // In queue mode keep chronological order so switching apps does not disturb quick-number / queue selection.
        if pasteQueue.isQueueMode {
            return dataStore.items
        }
        if dataStore.lastChangeType == .listTail || dataStore.lastChangeType == .loadPrevious {
            return dataStore.items
        }
        if DeckUserDefaults.contextAwareEnabled {
            // Fallback: if the synchronous refresh has not finished, use the original list.
            // If the context snapshot is stale, do not show the previous context's order, to avoid a jump on the first frame.
            guard contextSnapshot != nil,
                  interaction.appliedSearchPublication == dataStore.searchPublicationSerial else { return dataStore.items }
            return orderedItems.isEmpty ? dataStore.items : orderedItems
        }
        return dataStore.items
    }

    var activeHistoryEdit: HistoryEdit? {
        guard let historyEdit, dataStore.isPanelActive,
              historyEdit.publication == dataStore.searchPublicationSerial else { return nil }
        // A ranked list may still show the previous order for one update.
        if let removed = historyEdit.removing, displayItems.contains(where: { $0.id == removed }) { return nil }
        return historyEdit
    }

    /// The order in which an item of several selected ones is pasted.
    func selectionNumber(of item: ClipboardItem) -> Int? {
        item.id.flatMap(vm.markedItemIDs.firstIndex).map { $0 + 1 }
    }

    func quickPasteOverlayMap(for items: [ClipboardItem]) -> [ClipboardItem.ID: Int] {
        // With several items selected, the numbers are those of the selection.
        guard isQuickPasteModifierHeld, vm.markedItemIDs.isEmpty else { return [:] }
        return DeckQuickPasteResolver.quickPasteNumbers(in: items, selectedItemId: selectedId)
    }

    var shouldShowInitialLoadingState: Bool {
        dataStore.items.isEmpty && dataStore.isPreparingInitialPresentation
    }

    var shouldShowFeedbackSurveyCard: Bool {
        guard !dataStore.hasNewerDataBeforeCurrentWindow else { return false }
        return feedbackSurveyCard.shouldShowCard(
            itemCount: max(dataStore.totalCount, dataStore.items.count),
            query: vm.query,
            selectedTagId: vm.selectedTagId,
            isSearching: vm.isSearching,
            isQueueMode: pasteQueue.isQueueMode
        )
    }
    
    var body: some View {
        Group {
            // Bottom bar:
            // - Vertical mode: queue bar and action bar are mutually exclusive (same slot)
            // - Horizontal mode: queue bar has priority, otherwise ambient bar
            if vm.layoutMode == .vertical {
                contentSection
                    .overlay(alignment: .bottom) {
                        verticalBottomOverlay
                    }
            } else {
                contentSection
                    .padding(.bottom, max(0, vm.roomBelowCards - Const.space4))
                    .overlay(alignment: .bottom) {
                        Group {
                            if pasteQueue.isQueueMode {
                                queueStatusBar
                            } else if !vm.markedItemIDs.isEmpty {
                                selectionStatusBar
                            } else if !dataStore.items.isEmpty && showAmbientBar {
                                AmbientBarView(selectedID: selectedId)
                            }
                        }
                        .transition(.opacity)
                        .animation(.easeOut(duration: 0.16), value: pasteQueue.isQueueMode)
                        .animation(.easeOut(duration: 0.16), value: vm.markedItemIDs.isEmpty)
                    }
                    .onChange(of: pasteQueue.isQueueMode || !vm.markedItemIDs.isEmpty || showAmbientBar, initial: true) { _, isNeeded in
                        vm.barBelowCards.set(isNeeded: isNeeded, on: dataStore.isPanelActive ? interaction.historyStrip?.window?.screen : nil)
                    }
            }
        }
        .onChange(of: SecurityService.shared.needsAccess) { _, needsAccess in
            // What was asked for in vain comes now, wherever the person allowed access.
            if !needsAccess { Task { await dataStore.loadInitialData() } }
        }
        .onAppear {
            setupKeyboardHandlers()
            setupScrollWheelHandler()
            resetPreviewState()
            interaction.lastSelectionWasRepeating = false

            // Refresh context-aware ordering based on the app before Deck was activated
            refreshDisplayItems(usePreAppContext: true)
            observeFrontmostAppChanges()

            // Always select first item when panel appears to ensure focus ring is visible
            resetInitialSelection(force: interaction.appliedSearchPublication != dataStore.searchPublicationSerial)
            interaction.appliedSearchPublication = dataStore.searchPublicationSerial
            vm.focusedHistoryItemID = selectedId ?? nil
            updateAdaptiveInitialPageSizeHint()
            reevaluateAutomaticPagingIfNeeded()
        }
        .onChange(of: activeHistoryEdit?.id) { _, edit in
            if edit != nil { historyEdit = nil }
        }
        .onChange(of: selectedId) { _, newId in
            vm.focusedHistoryItemID = newId ?? nil
        }
        .onChange(of: dataStore.isPanelActive) { _, isActive in
            if isActive {
                // Force refresh using the app before Deck was activated.
                refreshDisplayItems(usePreAppContext: true)
                resetInitialSelection(force: true)
                resetPreviewState()
                updateAdaptiveInitialPageSizeHint()
                reevaluateAutomaticPagingIfNeeded()
            } else {
                historyEdit = nil
                orderedItems = []
                contextSnapshot = nil
                interaction.lastVisibleRange = nil
                clearMarks()
                clearQuickPasteModifierState()
                resetPreviewState()
            }
        }
        .onChange(of: dataStore.isLoading) { _, isLoading in
            if !isLoading, dataStore.isPanelActive {
                reevaluateAutomaticPagingIfNeeded()
            }
        }
        .onChange(of: vm.usesCompactRows) { _, _ in
            updateAdaptiveInitialPageSizeHint()
            if dataStore.isPanelActive {
                reevaluateAutomaticPagingIfNeeded()
            }
        }
        .onChange(of: vm.layoutMode) { _, _ in
            updateAdaptiveInitialPageSizeHint()
            if dataStore.isPanelActive {
                reevaluateAutomaticPagingIfNeeded()
            }
        }
        .onChange(of: dataStore.items.count) { _, _ in
            if dataStore.isPanelActive {
                reevaluateAutomaticPagingIfNeeded()
            }
        }
        // Keep selection updates active while the list switches to or from the empty state.
        .onChange(of: dataStore.historySelectionUpdate) { _, _ in
            handleItemsChanged()
        }
        .onChange(of: showPreviewId) { _, newId in
            if let id = newId, let item = dataStore.items.first(where: { $0.id == id }) {
                PreviewWindowController.shared.show(item: item, relativeTo: MainWindowController.shared.window)
            } else if PreviewWindowController.isInitialized {
                PreviewWindowController.shared.hide()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
            // A pinned panel stays open and does not hear when the key is released.
            clearQuickPasteModifierState()
        }
        .onDisappear {
            cleanupKeyboardHandlers()
            cleanupScrollWheelHandler()
            interaction.scrollTask?.cancel()
            interaction.scrollTask = nil
            interaction.pendingSearchScroll = nil
            deferredPagingPublication = nil
            pagingReadyPublication = nil
            interaction.listJumpTask?.cancel()
            interaction.listJumpTask = nil
            interaction.previousPageLoadTask?.cancel()
            interaction.previousPageLoadTask = nil
            clearQuickPasteModifierState()
            if let observer = workspaceObserver {
                NSWorkspace.shared.notificationCenter.removeObserver(observer)
                workspaceObserver = nil
            }
            resetPreviewState()
            vm.focusedHistoryItemID = nil
            vm.isShowingDeleteConfirm = false
        }
    }

}

#Preview {
    HistoryListView()
        .frame(width: 800, height: 250)
        .background(Color.black.opacity(0.3))
}
