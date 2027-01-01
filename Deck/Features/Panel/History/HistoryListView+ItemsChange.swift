// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import AppKit

extension HistoryListView {
    /// Items-change handling shared by horizontal and vertical layouts
    func handleItemsChanged(from previous: [ClipboardItem] = []) {
        let searchPublication = dataStore.searchPublicationSerial
        let didPublishSearch = searchPublication != interaction.appliedSearchPublication
        let restored = interaction.restoredSelection.flatMap { $0.publication == searchPublication ? $0 : nil }
        if didPublishSearch { interaction.restoredSelection = nil }
        interaction.appliedSearchPublication = searchPublication
        guard dataStore.isPanelVisibleOrPresenting else { return }

        if !vm.markedItemIDs.isEmpty {
            let loaded = Set(dataStore.items.compactMap(\.id))
            let marked = vm.markedItemIDs.filter(loaded.contains)
            vm.markedItemIDs = marked.count > 1 && (!didPublishSearch || restored != nil) ? marked : []
        }

        let trimmedQuery = vm.query.trimmingCharacters(in: .whitespacesAndNewlines)
        let isListTail = dataStore.lastChangeType == .listTail
        let isListHead = dataStore.lastChangeType == .listHead
        let isMoved = if case .moved = dataStore.lastChangeType { true } else { false }
        let selectsFirstItem = didPublishSearch || dataStore.lastChangeType == .reset
        let shouldReorder = DeckUserDefaults.contextAwareEnabled &&
            trimmedQuery.isEmpty &&
            !pasteQueue.isQueueMode &&
            !dataStore.startsAtOldest
        if shouldReorder {
            refreshDisplayItems(allowSelectionRepair: !selectsFirstItem && !isMoved)
        } else if rankedHistory != nil || contextSnapshot != nil {
            rankedHistory = nil
            contextSnapshot = nil
        }
        if selectsFirstItem && restored == nil {
            interaction.isSelectionAutomatic = true
        }

        if didPublishSearch {
            interaction.scrollTask?.cancel()
            interaction.previousPageLoadTask?.cancel()
            interaction.listJumpTask?.cancel()
            interaction.lastSelectionWasRepeating = false
            interaction.pendingSelectionScrollDelay = nil
            interaction.positionedSelectionID = nil
            interaction.lastTapId = nil
            if let restored {
                if selectRestored(restored) { return }
                // Refreshing this filter for an undo elsewhere leaves the current selection alone.
                if let selectedId, displayItems.contains(where: { $0.id == selectedId }) { return }
                interaction.isSelectionAutomatic = true
            }
            let firstId = openingItem?.id
            let selection = firstId.map(Optional.some)
            interaction.pendingSearchScroll = firstId.map { (searchPublication, $0, scrollRequestToken + 1) }
            if selectedId != selection {
                selectedId = selection
            }
            if firstId != nil {
                requestScrollToSelection()
            }
            syncPreviewWithSelection(selection)
            return
        }

        if selectsFirstItem {
            let firstId = openingItem?.id
            if selectedId == firstId {
                requestScrollToSelection()
            } else {
                selectedId = firstId
            }
        } else if dataStore.lastChangeType == .update {
            if let selectedId, !dataStore.items.contains(where: { $0.id == selectedId }) {
                self.selectedId = openingItem?.id
            }
        } else if isListTail {
            if dataStore.items.isEmpty {
                NSSound.beep()
            } else {
                interaction.lastSelectionWasRepeating = false
                let id = displayItems.last?.id ?? dataStore.items.last?.id
                if selectedId == id {
                    requestScrollToSelection()
                } else {
                    selectedId = id
                }
                if isPreviewOpen, let id {
                    schedulePreviewUpdate(for: id, isRepeating: false)
                }
            }
        } else if isListHead {
            if dataStore.items.isEmpty {
                NSSound.beep()
            } else {
                interaction.lastSelectionWasRepeating = false
                let id = openingItem?.id
                if selectedId == id {
                    requestScrollToSelection()
                } else {
                    selectedId = id
                }
                if isPreviewOpen, let id {
                    schedulePreviewUpdate(for: id, isRepeating: false)
                }
            }
        } else if dataStore.lastChangeType == .synced {
            repairSelectionAfterSync()
        } else if isMoved {
            repairSelectionAfterMove(from: previous)
        }
    }

    /// A clip leaves the list when its new place is not loaded. As after deleting, its neighbour takes the selection.
    private func repairSelectionAfterMove(from previous: [ClipboardItem]) {
        let loaded = Set(dataStore.items.compactMap(\.id))
        guard let selected = selectedId ?? nil, !loaded.contains(selected),
              let place = previous.firstIndex(where: { $0.id == selected }) else { return }
        let isLoaded = { (item: ClipboardItem) in item.id.map(loaded.contains) ?? false }
        focusAfterEdit((previous[place...].first(where: isLoaded) ?? previous[..<place].last(where: isLoaded))?.id)
    }

    /// Selects the first clip when the selected one was deleted on another device. Deleting here
    /// chooses the next clip itself, a little later.
    private func repairSelectionAfterSync() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            guard let selected = selectedId, !displayItems.contains(where: { $0.id == selected }) else { return }
            selectedId = openingItem?.id
        }
    }
}
