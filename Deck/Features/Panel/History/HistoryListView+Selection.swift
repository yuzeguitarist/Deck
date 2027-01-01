// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI
import Foundation
import AppKit

extension HistoryListView {
    func handleTap(on item: ClipboardItem) {
        allowPagingForCurrentPublication()
        if vm.focusArea != .history {
            vm.focusArea = .history
        }

        let modifiers = (NSApp.currentEvent?.modifierFlags ?? NSEvent.modifierFlags).intersection([.command, .shift, .option, .control])
        if modifiers == .command || modifiers == .shift {
            interaction.lastTapId = nil
            extendSelection(to: item, asRange: modifiers == .shift)
            return
        }

        let now = ProcessInfo.processInfo.systemUptime
        let isDoubleTap = interaction.lastTapId == item.id &&
            now - interaction.lastTapTime <= doubleTapInterval

        if isDoubleTap {
            interaction.scrollTask?.cancel()
            interaction.pendingSelectionScrollDelay = nil
            // The first of the two clicks has ended the selection.
            if let id = item.id, interaction.marksBeforeTap.contains(id) {
                vm.markedItemIDs = interaction.marksBeforeTap
            }
            vm.pasteSelection(around: item)
            interaction.lastTapId = nil
            interaction.lastTapTime = 0
            return
        }

        interaction.marksBeforeTap = vm.markedItemIDs
        clearMarks()
        interaction.isSelectionAutomatic = false
        interaction.pendingSelectionScrollDelay = doubleTapInterval
        
        if selectedId != item.id {
            selectedId = item.id
        } else {
            requestScrollToSelection()
        }

        if isPreviewOpen, selectedId == item.id {
            updatePreviewNow(for: item.id)
        }

        interaction.lastTapId = item.id
        interaction.lastTapTime = now
    }

    // MARK: - Several items

    /// Adds or removes one item, or selects everything from the last chosen item to this one.
    func extendSelection(to item: ClipboardItem, asRange: Bool, scrolls: Bool = false) {
        guard let id = item.id else { return }
        let current = selectedId.flatMap { $0 }
        var marked = vm.markedItemIDs
        if marked.isEmpty, let current, asRange || !interaction.isSelectionAutomatic {
            marked = [current]
            interaction.markAnchor = current
            interaction.marksBeforeAnchor = []
        }

        if asRange {
            // Re-sync anchor/baseline if `vm.markedItemIDs` was pruned externally (e.g., partial queue admission).
            let currentMarkedSet = Set(marked)
            let anchorMissing = interaction.markAnchor.map { !currentMarkedSet.contains($0) } ?? false
            let baselinePruned = !interaction.marksBeforeAnchor.allSatisfy(currentMarkedSet.contains)
            if anchorMissing {
                let survivingBaseline = interaction.marksBeforeAnchor.filter(currentMarkedSet.contains)
                let baselineSet = Set(survivingBaseline)
                let newAnchor = marked.first(where: { !baselineSet.contains($0) }) ?? marked.last
                interaction.markAnchor = newAnchor
                interaction.marksBeforeAnchor = survivingBaseline.filter { $0 != newAnchor }
            } else if baselinePruned {
                interaction.marksBeforeAnchor = interaction.marksBeforeAnchor.filter(currentMarkedSet.contains)
            }
            let ids = displayItems.compactMap(\.id)
            guard let anchor = interaction.markAnchor, let start = ids.firstIndex(of: anchor), let end = ids.firstIndex(of: id) else { return }
            let range = start <= end ? Array(ids[start...end]) : ids[end...start].reversed()
            marked = interaction.marksBeforeAnchor.filter { !range.contains($0) } + range
        } else {
            if let index = marked.firstIndex(of: id) {
                marked.remove(at: index)
            } else {
                marked.append(id)
            }
            interaction.markAnchor = marked.last ?? id
            interaction.marksBeforeAnchor = Array(marked.dropLast())
        }

        interaction.isSelectionAutomatic = false
        vm.markedItemIDs = marked.count > 1 ? marked : []
        let target = asRange ? id : marked.last ?? id
        if selectedId != target {
            interaction.positionedSelectionID = scrolls ? nil : target
            selectedId = target
        }
    }

    func selectAllItems() {
        let ids = displayItems.compactMap(\.id)
        guard ids.count > 1 else { return }
        interaction.markAnchor = ids.first
        interaction.marksBeforeAnchor = []
        interaction.isSelectionAutomatic = false
        vm.markedItemIDs = ids
    }

    func clearMarks() {
        interaction.markAnchor = nil
        interaction.marksBeforeAnchor = []
        if !vm.markedItemIDs.isEmpty {
            vm.markedItemIDs = []
        }
    }

    func isItemSelected(_ item: ClipboardItem) -> Bool {
        (vm.areCardsFocused && selectedId == item.id) || item.id.map(vm.markedItemIDs.contains) ?? false
    }

    func resetInitialSelection(force: Bool = false) {
        if !force, selectedId != nil {
            return
        }
        interaction.isSelectionAutomatic = true

        if let firstId = openingItem?.id {
            if selectedId != firstId {
                selectedId = firstId
            } else if force {
                requestScrollToSelection()
            }
            return
        }

        if force {
            selectedId = nil
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            guard let firstId = openingItem?.id else { return }
            if force || selectedId == nil {
                if selectedId != firstId {
                    selectedId = firstId
                } else if force {
                    requestScrollToSelection()
                }
            }
        }
    }

    struct SelectionScrollUpdate: Equatable {
        let id: ClipboardItem.ID?
        let token: Int
    }

    var selectionScrollUpdate: SelectionScrollUpdate {
        SelectionScrollUpdate(id: selectedId, token: scrollRequestToken)
    }

    func handleSelectionScrollUpdate(from old: SelectionScrollUpdate, to update: SelectionScrollUpdate,
                                     proxy: ScrollViewProxy) {
        guard update == selectionScrollUpdate else { return }
        if let reset = interaction.pendingSearchScroll {
            interaction.pendingSearchScroll = nil
            if reset.publication == dataStore.searchPublicationSerial, reset.id == update.id, reset.token == update.token {
                scrollToItem(id: reset.id, proxy: proxy, resettingSearch: true)
                return
            }
        }
        if old.id != update.id {
            handleSelectionChange(to: update.id, proxy: proxy)
        } else if old.token != update.token {
            scrollToItem(id: update.id, proxy: proxy)
        }
    }

    func handleVimDKey() -> NSEvent? {
        guard vm.focusArea == .history else { return nil }
        
        let now = Date()
        
        if interaction.lastVimKeyCode == KeyCode.d,
           now.timeIntervalSince(interaction.lastVimKeyTime) < vimDoubleKeyInterval {
            interaction.lastVimKeyCode = 0
            interaction.lastVimKeyTime = .distantPast
            return deleteSelectedItems()
        }
        
        interaction.lastVimKeyCode = KeyCode.d
        interaction.lastVimKeyTime = now
        return nil
    }

    func deleteSelectedItems() -> NSEvent? {
        return deleteSelectedItem()
    }

    /// Vim 'y' - Copy item to clipboard and move to top (like yank)
    func copyAndMoveToTop() -> NSEvent? {
        guard let id = selectedId,
              let item = dataStore.items.first(where: { $0.id == id }) else {
            NSSound.beep()
            return nil
        }
        vm.copySelection(around: item)
        selectedId = item.id
        return nil
    }

    func scrollToItem(id: ClipboardItem.ID?, proxy: ScrollViewProxy, resettingSearch: Bool = false) {
        guard let id = id else {
            interaction.lastSelectionWasRepeating = false
            return
        }
        let items = displayItems
        guard let first = items.first?.id,
              let last = items.last?.id,
              id == first || id == last || items.contains(where: { $0.id == id }) else {
            interaction.lastSelectionWasRepeating = false
            return
        }

        let anchor: UnitPoint
        let performScroll: () -> Void
        if vm.layoutMode == .vertical {
            if id == first {
                anchor = .top
                performScroll = {
                    proxy.scrollTo(verticalTopSpacerID, anchor: .top)
                }
            } else if id == last {
                anchor = UnitPoint(x: 0.5, y: 0.74)
                performScroll = {
                    proxy.scrollTo(id, anchor: anchor)
                }
            } else {
                anchor = .center
                performScroll = {
                    proxy.scrollTo(id, anchor: anchor)
                }
            }
        } else {
            if id == first {
                anchor = .trailing
            } else if id == last {
                anchor = .leading
            } else {
                anchor = .center
            }
            performScroll = {
                proxy.scrollTo(id, anchor: anchor)
            }
        }
        // The strip scrolls itself, with the same curve SwiftUI uses for the stack.
        let opens = id == openingItem?.id
        var scrollStrip: ((Bool) -> Void)?
        if vm.layoutMode == .horizontal, let strip = interaction.historyStrip, Self.usesHistoryStrip,
           let item = items.first(where: { $0.id == id }) {
            let stripAnchor: HistoryStripView.Anchor = opens ? .opening : id == first ? .trailing : id == last ? .leading : .center
            // Key nil-ID cards by object identity (matching `horizontalStripContent`) so lookup stays at run time.
            let key = item.id.map(AnyHashable.init) ?? AnyHashable(ObjectIdentifier(item))
            scrollStrip = { [weak strip] animated in strip?.scroll(toID: key, anchor: stripAnchor, animated: animated) }
        } else if vm.layoutMode == .vertical, let strip = interaction.verticalStrip {
            let vAnchor: VerticalHistoryStripView.Anchor = opens ? .opening : id == first ? .top : id == last ? .bottom : .center
            scrollStrip = { [weak strip] animated in strip?.scroll(toID: id, anchor: vAnchor, animated: animated) }
        }

        let publication = dataStore.searchPublicationSerial
        let shouldAnimate = !reduceMotion && !resettingSearch && !interaction.lastSelectionWasRepeating
        interaction.lastSelectionWasRepeating = false
        let scrollDelay = resettingSearch ? nil : interaction.pendingSelectionScrollDelay
        interaction.pendingSelectionScrollDelay = nil

        interaction.scrollTask?.cancel()
        interaction.scrollTask = Task { @MainActor in
            await Task.yield()
            if let scrollDelay {
                try? await Task.sleep(nanoseconds: UInt64(scrollDelay * 1_000_000_000))
            }
            guard !Task.isCancelled, selectedId == id, dataStore.searchPublicationSerial == publication else { return }
            if let scrollStrip {
                scrollStrip(shouldAnimate)
            } else if resettingSearch {
                var transaction = Transaction(animation: nil)
                transaction.disablesAnimations = true
                withTransaction(transaction, performScroll)
            } else if shouldAnimate {
                withAnimation(.easeOut(duration: 0.2)) {
                    performScroll()
                }
            } else {
                performScroll()
            }
        }
    }

    func handleSelectionChange(to id: ClipboardItem.ID?, proxy: ScrollViewProxy) {
        let positioned = interaction.positionedSelectionID
        interaction.positionedSelectionID = nil
        if let positioned, positioned == (id ?? nil) {
            interaction.lastSelectionWasRepeating = false
            interaction.pendingSelectionScrollDelay = nil
            interaction.scrollTask?.cancel()
        } else {
            scrollToItem(id: id, proxy: proxy)
        }
        syncPreviewWithSelection(id)
    }

    func requestScrollToSelection() {
        scrollRequestToken += 1
    }

    func syncPreviewWithSelection(_ id: ClipboardItem.ID?) {
        guard isPreviewOpen else { return }
        guard id == nil || interaction.deferredPreviewSelectionId != id else { return }

        cancelPreviewUpdateTask()

        guard showPreviewId != id else { return }
        updatePreviewNow(for: id)
    }
}
