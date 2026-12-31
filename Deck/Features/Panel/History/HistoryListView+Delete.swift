// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI
import Foundation
import AppKit

extension HistoryListView {
    func deleteItem(_ item: ClipboardItem) {
        let selection = vm.selection(around: item)
        let ids = Set(selection.compactMap(\.id))
        guard !ids.isEmpty else { return }
        let count = selection.count
        if DeckUserDefaults.deleteConfirmation || count > 1 {
            guard confirmDeletion(count: count) else { return }
        }
        vm.focusArea = .history
        dataStore.deleteFromPanel(selection, confirmPermanent: {
            confirmDeletion(count: count, permanent: true)
        }, beforeRemoval: {
            await removeFromList(ids)
        })
    }

    /// Keep a selection that moved meanwhile. Otherwise prefer the next visible neighbour.
    private func removeFromList(_ ids: Set<Int64>) async {
        let publication = dataStore.searchPublicationSerial
        if !reduceMotion {
            let views = vm.layoutMode == .horizontal
                ? interaction.historyStrip?.visibleViews(for: ids)
                : interaction.verticalStrip?.visibleViews(for: ids)
            await HistoryEditAnimation.fadeOut(views ?? [])
        }
        guard dataStore.isPanelActive, dataStore.searchPublicationSerial == publication else { return }
        let visible = displayItems.compactMap(\.id)
        guard let last = visible.lastIndex(where: ids.contains) else { return }
        var edit = HistoryEdit(publication: publication, animated: !reduceMotion, removing: visible[last])
        let remaining = { (id: Int64) in !ids.contains(id) }
        if let selected = selectedId ?? nil, ids.contains(selected) {
            clearMarks()
            let next: Int64? = visible[last...].first(where: remaining) ?? visible[..<last].last(where: remaining)
            if let next { edit.selection = [next] }
            focusAfterEdit(next)
        }
        historyEdit = edit
    }

    /// The native strips include the reveal in their new layout, before calculating the slide.
    private func focusAfterEdit(_ id: Int64?) {
        let target = id.map(Optional.some)
        if selectedId != target {
            interaction.positionedSelectionID = vm.layoutMode == .vertical || Self.usesHistoryStrip ? id : nil
            selectedId = target
        }
        syncPreviewWithSelection(target)
    }

    func undoDeletion() -> Bool {
        dataStore.undoPanelDeletion { ids in
            if dataStore.isBrowsingFilteredHistory {
                // A different filter may now be active. Ask the same query to rank the restored rows.
                vm.cancelPendingSearch()
                vm.onSearchChanged(debounceInput: false)
                vm.flushPendingSearch()
                let edit = HistoryEdit(publication: dataStore.searchSerial, animated: !reduceMotion, selection: ids)
                historyEdit = edit
                interaction.restoredSelection = edit
            } else {
                let edit = HistoryEdit(publication: dataStore.searchPublicationSerial, animated: !reduceMotion, selection: ids)
                historyEdit = edit
                refreshDisplayItems(allowSelectionRepair: false)
                selectRestored(edit)
            }
        }
    }

    @discardableResult
    func selectRestored(_ edit: HistoryEdit) -> Bool {
        let visible = edit.visibleSelection(in: dataStore.items)
        guard let focus = visible.last else { return false }
        clearMarks()
        interaction.isSelectionAutomatic = false
        if visible.count > 1 {
            vm.markedItemIDs = visible
            interaction.markAnchor = focus
            interaction.marksBeforeAnchor = Array(visible.dropLast())
        }
        focusAfterEdit(focus)
        return true
    }

    private func confirmDeletion(count: Int, permanent: Bool = false) -> Bool {
        vm.isShowingDeleteConfirm = true
        defer {
            vm.isShowingDeleteConfirm = false
            MainWindowController.shared.window?.makeKeyAndOrderFront(nil)
        }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = NSLocalizedString("确认删除", comment: "Delete confirmation title")
        let question = count == 1
            ? NSLocalizedString("确定要删除这条记录吗？", comment: "Delete confirmation message")
            : String.localizedStringWithFormat(
                NSLocalizedString("确定要删除这 %lld 条记录吗？", comment: "Delete confirmation message for several items"),
                Int64(count)
            )
        alert.informativeText = permanent
            ? question + "\n" + NSLocalizedString("此次删除无法撤销，也会清除之前的撤销记录。", comment: "History deletion cannot be undone")
            : question

        let deleteButton = alert.addButton(withTitle: NSLocalizedString("删除", comment: "Delete"))
        deleteButton.hasDestructiveAction = true

        let cancelButton = alert.addButton(withTitle: NSLocalizedString("取消", comment: "Cancel"))
        cancelButton.keyEquivalent = "\u{1b}"

        if let panelLevel = MainWindowController.shared.window?.level {
            let targetLevel = max(NSWindow.Level.modalPanel.rawValue, panelLevel.rawValue + 1)
            alert.window.level = NSWindow.Level(rawValue: targetLevel)
        }

        return alert.runModal() == .alertFirstButtonReturn
    }

    func animateHorizontalRemoval(blur: () -> Void, fade: () -> Void, collapse: () -> Void) async {
        let start = ContinuousClock.now
        withAnimation(HorizontalCardRemovalAnimation.blur, blur)
        try? await Task.sleep(until: start + .seconds(HorizontalCardRemovalAnimation.fadeDelay))
        withAnimation(HorizontalCardRemovalAnimation.fade, fade)
        try? await Task.sleep(until: start + .seconds(HorizontalCardRemovalAnimation.widthDelay))
        withAnimation(HorizontalCardRemovalAnimation.width, collapse)
        try? await Task.sleep(until: start + .seconds(HorizontalCardRemovalAnimation.commitDelay))
    }
}
