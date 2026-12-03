// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI
import Foundation
import AppKit
import Carbon

extension HistoryListView {
    /// Items-change handling shared by horizontal and vertical layouts
    func handleItemsChanged() {
        let searchPublication = dataStore.searchPublicationSerial
        let didPublishSearch = searchPublication != interaction.appliedSearchPublication
        let suppressAutomaticSelection = interaction.suppressNextItemsChangeSelection && !didPublishSearch
        if interaction.suppressNextItemsChangeSelection {
            interaction.suppressNextItemsChangeSelection = false
        }
        defer { interaction.appliedSearchPublication = searchPublication }

        pruneHorizontalRemovalState()

        let trimmedQuery = vm.query.trimmingCharacters(in: .whitespacesAndNewlines)
        let isListTail = dataStore.lastChangeType == .listTail
        let isListHead = dataStore.lastChangeType == .listHead
        let isTailWindow = isListTail || dataStore.lastChangeType == .loadPrevious
        let shouldReorder = DeckUserDefaults.contextAwareEnabled &&
            trimmedQuery.isEmpty &&
            !pasteQueue.isQueueMode &&
            !isTailWindow
        if shouldReorder {
            refreshDisplayItems(allowSelectionRepair: !suppressAutomaticSelection)
        } else if !orderedItems.isEmpty || contextSnapshot != nil {
            orderedItems = []
            contextSnapshot = nil
        }
        guard !suppressAutomaticSelection else { return }

        if didPublishSearch || dataStore.lastChangeType == .search || dataStore.lastChangeType == .reset {
            let firstId = displayItems.first?.id
            if selectedId == firstId {
                requestScrollToSelection()
            } else {
                selectedId = firstId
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
                let id = displayItems.first?.id ?? dataStore.items.first?.id
                if selectedId == id {
                    requestScrollToSelection()
                } else {
                    selectedId = id
                }
                if isPreviewOpen, let id {
                    schedulePreviewUpdate(for: id, isRepeating: false)
                }
            }
        }
    }

    func pruneHorizontalRemovalState() {
        guard !horizontallyBlurringItemIDs.isEmpty ||
            !horizontallyFadingItemIDs.isEmpty ||
            !horizontallyCollapsingItemIDs.isEmpty else { return }
        let currentIDs = Set(dataStore.items.compactMap(\.id))
        horizontallyBlurringItemIDs.formIntersection(currentIDs)
        horizontallyFadingItemIDs.formIntersection(currentIDs)
        horizontallyCollapsingItemIDs.formIntersection(currentIDs)
    }
}
