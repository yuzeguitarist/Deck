// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

extension ClipItemCardView {

    func createDragItemProvider() -> NSItemProvider {
        MainWindowController.shared.beginClipItemDragWindowLevelRelaxation()
        // One item is dragged, so the selection becomes that item.
        if !vm.markedItemIDs.isEmpty { vm.markedItemIDs = [] }
        return item.dragItemProvider()
    }

    // MARK: - Title Editing

    func startTitleEditing() {
        titleDraft = item.displayTitle ?? ""
        isEditingTitle = true
        vm.isEditingItemTitle = true
        DispatchQueue.main.async {
            titleFieldFocused = true
        }
    }

    func commitTitleEdit() {
        let normalized = ClipboardItem.normalizedCustomTitle(titleDraft)
        titleDraft = normalized ?? ""
        isEditingTitle = false
        vm.isEditingItemTitle = false

        item.customTitle = normalized
        if let itemId = item.id {
            DeckDataStore.shared.updateItemCustomTitle(itemId: itemId, customTitle: normalized)
        }
    }

    func cancelTitleEdit() {
        titleDraft = item.displayTitle ?? ""
        isEditingTitle = false
        vm.isEditingItemTitle = false
    }

    func sanitizeTitleDraft(_ value: String) {
        let cleaned = value
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
        if cleaned != value {
            titleDraft = cleaned
        }
    }
}
