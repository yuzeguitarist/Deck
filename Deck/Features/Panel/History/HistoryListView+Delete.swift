// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI
import Foundation
import AppKit

extension HistoryListView {
    func deleteItem(_ item: ClipboardItem) {
        log.info("deleteItem called: id=\(String(describing: item.id)), focusArea=\(vm.focusArea)")
        let items = vm.selection(around: item)
        // Several items are more than a slip of the finger may cost.
        if DeckUserDefaults.deleteConfirmation || items.count > 1 {
            showSystemDeleteConfirmation(for: items)
        } else {
            requestDelete(item)
        }
    }

    /// Removes several items at once and goes on with the one after them, or before them at the end of the list.
    func requestDelete(_ items: [ClipboardItem]) {
        guard items.count > 1 else { return items.forEach { requestDelete($0) } }
        let ids = Set(items.compactMap(\.id))
        let isDeleted = { (item: ClipboardItem) in item.id.map(ids.contains) ?? false }
        let list = displayItems
        let last = list.lastIndex(where: isDeleted) ?? 0
        let next = list[last...].first { !isDeleted($0) } ?? list[..<last].last { !isDeleted($0) }

        clearMarks()
        if selectedId != next?.id {
            interaction.suppressNextSelectionScroll = true
            selectedId = next?.id
        }
        let finish = {
            dataStore.deleteItems(items)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                refreshDisplayItems(allowSelectionRepair: false)
                requestScrollToSelection()
                if isPreviewOpen { updatePreviewNow(for: selectedId) }
            }
        }
        guard vm.layoutMode == .horizontal else { return finish() }
        runHorizontalSlotRemovalAnimation(
            setBlurred: { if $0 { horizontallyBlurringItemIDs.formUnion(ids) } else { horizontallyBlurringItemIDs.subtract(ids) } },
            setFading: { if $0 { horizontallyFadingItemIDs.formUnion(ids) } else { horizontallyFadingItemIDs.subtract(ids) } },
            setCollapsing: { if $0 { horizontallyCollapsingItemIDs.formUnion(ids) } else { horizontallyCollapsingItemIDs.subtract(ids) } },
            shouldContinue: { !horizontallyBlurringItemIDs.isDisjoint(with: ids) },
            commit: finish,
            rollback: {
                horizontallyBlurringItemIDs.subtract(ids)
                horizontallyFadingItemIDs.subtract(ids)
                horizontallyCollapsingItemIDs.subtract(ids)
            }
        )
    }

    func requestDelete(_ item: ClipboardItem) {
        if vm.layoutMode == .horizontal {
            performHorizontalAnimatedDelete(item)
        } else {
            performDelete(item)
        }
    }

    func showSystemDeleteConfirmation(for items: [ClipboardItem]) {
        itemToDelete = items.first
        vm.isShowingDeleteConfirm = true
        log.info("Showing delete confirmation")

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = NSLocalizedString("确认删除", comment: "Delete confirmation title")
        alert.informativeText = items.count == 1
            ? NSLocalizedString("确定要删除这条记录吗？", comment: "Delete confirmation message")
            : String.localizedStringWithFormat(
                NSLocalizedString("确定要删除这 %lld 条记录吗？", comment: "Delete confirmation message for several items"),
                Int64(items.count)
            )

        let deleteButton = alert.addButton(withTitle: NSLocalizedString("删除", comment: "Delete"))
        if #available(macOS 11.0, *) {
            deleteButton.hasDestructiveAction = true
        }

        let cancelButton = alert.addButton(withTitle: NSLocalizedString("取消", comment: "Cancel"))
        cancelButton.keyEquivalent = "\u{1b}"

        if let panelLevel = MainWindowController.shared.window?.level {
            let targetLevel = max(NSWindow.Level.modalPanel.rawValue, panelLevel.rawValue + 1)
            alert.window.level = NSWindow.Level(rawValue: targetLevel)
        }

        let response = alert.runModal()
        if response == .alertFirstButtonReturn {
            requestDelete(items)
        }

        itemToDelete = nil
        vm.isShowingDeleteConfirm = false
        restoreWindowFocus()
    }

    /// Restores main-window focus (after an alert dialog closes)
    func restoreWindowFocus() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            MainWindowController.shared.window?.makeKeyAndOrderFront(nil)
            vm.focusArea = .history
        }
    }

    func performHorizontalAnimatedDelete(_ item: ClipboardItem) {
        guard let itemID = item.id else {
            performDelete(item)
            return
        }

        guard !horizontallyBlurringItemIDs.contains(itemID) else { return }
        let targetSelectionID = horizontalSelectionTarget(afterRemoving: itemID)

        runHorizontalSlotRemovalAnimation(
            setBlurred: { isBlurred in
                if isBlurred {
                    _ = horizontallyBlurringItemIDs.insert(itemID)
                } else {
                    horizontallyBlurringItemIDs.remove(itemID)
                }
            },
            setFading: { isFading in
                if isFading {
                    _ = horizontallyFadingItemIDs.insert(itemID)
                } else {
                    horizontallyFadingItemIDs.remove(itemID)
                }
            },
            setCollapsing: { isCollapsing in
                if isCollapsing {
                    _ = horizontallyCollapsingItemIDs.insert(itemID)
                } else {
                    horizontallyCollapsingItemIDs.remove(itemID)
                }
            },
            shouldContinue: { horizontallyBlurringItemIDs.contains(itemID) },
            commit: {
                guard dataStore.items.contains(where: { $0.id == itemID }) else { return }
                commitHorizontalAnimatedDelete(item, deletedItemID: itemID, targetSelectionID: targetSelectionID)
            },
            rollback: {
                horizontallyBlurringItemIDs.remove(itemID)
                horizontallyFadingItemIDs.remove(itemID)
                horizontallyCollapsingItemIDs.remove(itemID)
            }
        )

    }

    func runHorizontalSlotRemovalAnimation(
        setBlurred: @escaping (Bool) -> Void,
        setFading: @escaping (Bool) -> Void,
        setCollapsing: @escaping (Bool) -> Void,
        shouldContinue: @escaping () -> Bool,
        commit: @escaping () -> Void,
        rollback: @escaping () -> Void
    ) {
        withAnimation(HorizontalCardRemovalAnimation.blur) {
            setBlurred(true)
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + HorizontalCardRemovalAnimation.fadeDelay) {
            guard shouldContinue() else { return }
            withAnimation(HorizontalCardRemovalAnimation.fade) {
                setFading(true)
            }
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + HorizontalCardRemovalAnimation.widthDelay) {
            guard shouldContinue() else { return }
            withAnimation(HorizontalCardRemovalAnimation.width) {
                setCollapsing(true)
            }
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + HorizontalCardRemovalAnimation.commitDelay) {
            guard shouldContinue() else { return }
            commit()
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + HorizontalCardRemovalAnimation.commitDelay + 2.0) {
            guard shouldContinue() else { return }
            rollback()
        }
    }

    func horizontalSelectionTarget(afterRemoving itemID: Int64) -> ClipboardItem.ID? {
        let visibleIDs = displayItems.compactMap(\.id)
        let remainingIDs = visibleIDs.filter { $0 != itemID }
        guard !remainingIDs.isEmpty else { return nil }

        if let currentSelectedID = selectedId.flatMap({ $0 }),
           currentSelectedID != itemID,
           remainingIDs.contains(currentSelectedID) {
            return currentSelectedID
        }

        let deletedIndex = visibleIDs.firstIndex(of: itemID) ?? 0
        return remainingIDs[min(deletedIndex, remainingIDs.count - 1)]
    }

    func commitHorizontalAnimatedDelete(
        _ item: ClipboardItem,
        deletedItemID: Int64,
        targetSelectionID: ClipboardItem.ID?
    ) {
        log.info("commitHorizontalAnimatedDelete: item.id=\(deletedItemID)")

        interaction.suppressNextItemsChangeSelection = true
        vm.deleteItem(item)

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            let currentSelectionWasDeleted = selectedId == deletedItemID
            let currentSelectionStillExists = selectedId.map { currentID in
                dataStore.items.contains(where: { $0.id == currentID })
            } ?? false

            if currentSelectionWasDeleted || !currentSelectionStillExists {
                if selectedId != targetSelectionID {
                    interaction.suppressNextSelectionScroll = true
                    selectedId = targetSelectionID
                }
            }

            refreshDisplayItems(allowSelectionRepair: false)

            if isPreviewOpen {
                updatePreviewNow(for: selectedId)
            }
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            interaction.suppressNextItemsChangeSelection = false
        }
    }
    
    func performDelete(_ item: ClipboardItem, animation: Animation? = .easeOut(duration: 0.2)) {
        log.info("performDelete: item.id=\(String(describing: item.id))")

        let deleteAction = {
            let index = dataStore.items.firstIndex(where: { $0.id == item.id })
            log.info("performDelete: found at index=\(String(describing: index)), calling vm.deleteItem")
            vm.deleteItem(item)
            
            if let index = index {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                    if dataStore.items.isEmpty {
                        selectedId = nil
                    } else {
                        let newIndex = min(index, dataStore.items.count - 1)
                        selectedId = dataStore.items[safe: newIndex]?.id
                    }
                    // Re-apply context ordering so the UI reflects the deletion immediately
                    refreshDisplayItems()
                    // If the preview is open after deletion, sync it to the new selection (or close it)
                    if isPreviewOpen {
                        updatePreviewNow(for: selectedId)
                    }
                }
            } else {
                refreshDisplayItems()
            }
        }

        if let animation = animation {
            withAnimation(animation) {
                deleteAction()
            }
        } else {
            deleteAction()
        }
    }
}
