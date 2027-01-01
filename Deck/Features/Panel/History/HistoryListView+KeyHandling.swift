// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import AppKit

extension HistoryListView {
    // MARK: - Keyboard Navigation
    
    func setupKeyboardHandlers() {
        EventDispatcher.shared.registerHandler(
            matching: [.keyDown, .flagsChanged],
            key: keyboardHandlerKey,
            priority: 100
        ) { event in
            return handleKeyEvent(event)
        }
    }
    
    func cleanupKeyboardHandlers() {
        EventDispatcher.shared.unregisterHandler(keyboardHandlerKey)
    }
    
    func relevantModifiers(for event: NSEvent) -> NSEvent.ModifierFlags {
        event.modifierFlags.intersection([.command, .control, .option, .shift])
    }

    func hasOnlyControlModifier(_ event: NSEvent) -> Bool {
        relevantModifiers(for: event) == .control
    }

    func updateQuickPasteModifierState(for event: NSEvent) {
        let shouldShow = relevantModifiers(for: event) == quickPasteModifierFlags()
        if isQuickPasteModifierHeld != shouldShow {
            isQuickPasteModifierHeld = shouldShow
        }
    }

    func clearQuickPasteModifierState() {
        if isQuickPasteModifierHeld {
            isQuickPasteModifierHeld = false
        }
    }
    
    func handleKeyEvent(_ event: NSEvent) -> NSEvent? {
        #if DEBUG
        let isPanelWindow = (event.window != nil && event.window === MemOptIsolation.panelWindow)
            || event.window === MainWindowController.shared.window
        #else
        let isPanelWindow = event.window === MainWindowController.shared.window
        #endif
        guard isPanelWindow else {
            return event
        }

        updateQuickPasteModifierState(for: event)

        if event.type == .flagsChanged {
            return event
        }

        if vm.isEditingItemTitle {
            return event
        }

        #if DEBUG
        log.debug("handleKeyEvent: keyCode=\(event.keyCode), focusArea=\(vm.focusArea)")
        #endif

        if event.modifierFlags.contains(.command), event.keyCode == KeyCode.comma {
            SettingsWindowController.shared.toggleWindow()
            return nil
        }

        let commandKey = relevantModifiers(for: event) == .command ? event.shortcutLetter : nil

        if commandKey == "v" {
            if vm.focusArea == .search || vm.isEditingTag {
                vm.pasteIntoPanelEditor(event.window?.firstResponder as? NSTextView, from: nil)
                return nil
            }
        }

        if commandKey == "a", vm.isEditingTag {
            NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: nil)
            return nil
        }
        
        if event.keyCode == KeyCode.escape {
            // Don't close if delete confirmation is showing
            if vm.isShowingDeleteConfirm {
                return event
            }
            if vm.isCreatingTag {
                vm.cancelNewTag()
                return nil
            }
            if vm.isEditingTag {
                vm.cancelEditingTag()
                return nil
            }
            if vm.focusArea == .search {
                if DeckUserDefaults.vimNavigationEnabled && DeckUserDefaults.vimStartInInsertMode {
                    vm.notePendingRestore(focusArea: .search, vimInsertMode: vm.isVimInsertModeActive)
                    vm.isVimInsertModeActive = false
                    vm.focusArea = .history
                    return nil
                }
                // First ESC: clear search query if not empty
                if !vm.query.isEmpty {
                    vm.clearQuery()
                    return nil
                }
                // Second ESC: exit search mode if in search
                vm.notePendingRestore(focusArea: .search, vimInsertMode: nil)
                vm.focusArea = .history
                return nil
            }
            if !vm.markedItemIDs.isEmpty {
                clearMarks()
                return nil
            }
            // A panel that stays open gives the keyboard back to the app that was in front.
            if vm.isPanelPinned {
                MainWindowController.shared.returnToPreviousApp()
                return nil
            }
            // Third ESC: close window
            MainWindowController.shared.dismissPanelAndRestoreFocus()
            return nil
        }
        
        // Skip if editing tag or in search field
        if vm.isCreatingTag || vm.isEditingTag {
            return event
        }

        if commandKey == "a", vm.focusArea == .history {
            selectAllItems()
            return nil
        }

        if commandKey == "f" {
            vm.suppressSearchFocusUntil = nil
            if vm.isRulePickerPresented, vm.rulePickerMode == .list {
                vm.dismissRulePicker()
            }
            if DeckUserDefaults.vimNavigationEnabled {
                vm.isVimInsertModeActive = true
            }
            vm.focusArea = .search
            vm.refreshSearchFocus()
            if !vm.query.isEmpty {
                vm.requestSearchSelectAll()
            }
            return nil
        }

        if commandKey == "w" {
            MainWindowController.shared.dismissPanelAndRestoreFocus()
            return nil
        }

        if relevantModifiers(for: event) == .option, event.shortcutLetter == "p", vm.focusArea == .history {
            MainWindowController.shared.setPinned(!vm.isPanelPinned)
            return nil
        }

        if commandKey == "e" || commandKey == "o", let id = selectedId, let item = dataStore.items.first(where: { $0.id == id }) {
            clearMarks()
            if commandKey == "e" {
                ClipItemEditing.edit(item)
            } else {
                ClipItemOpening.open(item)
            }
            return nil
        }

        // Up/Down focus switching: in vertical mode Up/Down navigate the list and do not change focus
        if event.modifierFlags.intersection([.command, .control, .option]).isEmpty {
            if vm.layoutMode == .horizontal {
                // Horizontal mode: Down moves from search to the list, Up moves from the list to search
                if vm.focusArea == .search, event.keyCode == KeyCode.downArrow {
                    vm.focusArea = .history
                    return nil
                }
                if vm.focusArea == .history, event.keyCode == KeyCode.upArrow {
                    vm.focusArea = .search
                    vm.refreshSearchFocus()
                    return nil
                }
            } else {
                // Vertical mode: Tab/Shift+Tab or / switches focus; Up/Down are all used for list navigation
                // Pressing Down in the search field first moves focus to the list, then navigates
                if vm.focusArea == .search, event.keyCode == KeyCode.downArrow {
                    vm.focusArea = .history
                    return nil
                }
                // Vertical mode does not use Up to return to search; Up navigates the list
            }
        }
        
        if vm.focusArea == .search {
            return event
        }

        if event.keyCode == KeyCode.tab {
            let modifiers = event.modifierFlags.intersection([.command, .control, .option])
            guard modifiers.isEmpty else { return event }
            let forward = !event.modifierFlags.contains(.shift)
            return cycleTags(forward: forward)
        }
        
        if commandKey == "c" {
            if let id = selectedId, let item = dataStore.items.first(where: { $0.id == id }) {
                if let text = MainWindowController.shared.preview.selectedImageText {
                    ClipboardService.shared.copyRecognizedText(text, of: item)
                    return nil
                }
                vm.copySelection(around: item)
                if !vm.isPanelPinned {
                    MainWindowController.shared.dismissPanelAndRestoreFocus()
                }
                return nil
            }
        }
        
        let keyModifiers = event.modifierFlags.intersection([.command, .control, .option])

        if keyModifiers == .option, event.shortcutLetter == "q" {
            // The selected items go into the queue in the order they were chosen.
            let marked = vm.markedItems
            let queue = PasteQueueService.shared
            queue.toggleQueueMode()
            if queue.isQueueMode {
                var admittedIDs: Set<Int64> = []
                for item in marked where queue.addToQueue(item) {
                    if let id = item.id {
                        admittedIDs.insert(id)
                    }
                }
                if !admittedIDs.isEmpty {
                    let remaining = vm.markedItemIDs.filter { !admittedIDs.contains($0) }
                    if remaining.isEmpty {
                        clearMarks()
                    } else {
                        vm.markedItemIDs = remaining
                        interaction.markAnchor = remaining.last
                        interaction.marksBeforeAnchor = Array(remaining.dropLast())
                    }
                }
            } else {
                clearMarks()
            }
            return nil
        }

        // Cmd+Q shows quit confirmation while the panel is open
        if commandKey == "q" {
            showQuitConfirmAlert()
            return nil
        }
        
        // Configurable modifier + 1-9 quick paste (uses context-aware order)
        if keyModifiers == quickPasteModifierFlags(), vm.markedItemIDs.isEmpty, let index = quickPasteIndex(for: event.keyCode) {
            if let item = DeckQuickPasteResolver.itemForQuickPasteNumber(index + 1, in: quickPasteList, selectedItemId: selectedId) {
                useQuickPasteItem(item)
                return nil
            }
            if dataStore.hasMoreData {
                // The number belongs to what the panel shows now.
                let shown = { (dataStore.searchSerial, dataStore.historyRevision, selectedId, vm.markedItemIDs, pasteQueue.isQueueMode) }
                let asked = shown()
                Task {
                    let list = await DeckQuickPasteResolver.resolvingHistory(dataStore: dataStore)
                    guard dataStore.isPanelActive, shown() == asked else { return }
                    guard let item = DeckQuickPasteResolver.itemForQuickPasteNumber(index + 1, in: list, selectedItemId: selectedId) else { return NSSound.beep() }
                    useQuickPasteItem(item)
                }
                return nil
            }
        }

        let autoSearchEnabled = !DeckUserDefaults.vimNavigationEnabled ||
            (DeckUserDefaults.vimStartInInsertMode && vm.isVimInsertModeActive)
        if autoSearchEnabled, vm.focusArea == .history, !vm.isSearchFocusSuppressed {
            // Only handle if no modifier keys (except shift) are pressed
            let modifiers = event.modifierFlags.intersection([.command, .control, .option])
            if modifiers.isEmpty,
               KeyboardShortcut.specialKeyLabel(for: event) == nil,
               let chars = event.characters,
               !chars.isEmpty {
                guard let char = chars.first else { return nil }
                if char.isLetter || char.isNumber || char.isPunctuation || char.isSymbol {
                    vm.focusArea = .search
                    // Repost the event after focus is set, so IME works correctly
                    if let cgEvent = event.cgEvent?.copy() {
                        let safeEvent = UncheckedSendable(cgEvent)
                        DispatchQueue.main.async {
                            safeEvent.value.post(tap: .cghidEventTap)
                        }
                    }
                    return nil
                }
            }
        }
        
        // Vim navigation mode (only when enabled in settings); ⌘X and the like are not Vim keys.
        if DeckUserDefaults.vimNavigationEnabled, keyModifiers.isEmpty {
            let extending = relevantModifiers(for: event) == .shift
            let isVertical = vm.layoutMode == .vertical
            let isReversedVerticalDirection = DeckUserDefaults.vimVerticalDirection == .jUpKDown
            switch event.keyCode {
            case KeyCode.h:
                guard !isVertical else { break }
                if vm.focusArea != .history {
                    vm.focusArea = .history
                }
                return moveSelection(offset: -1, isRepeating: event.isARepeat, extending: extending)
            case KeyCode.l:
                guard !isVertical else { break }
                if vm.focusArea != .history {
                    vm.focusArea = .history
                }
                return moveSelection(offset: 1, isRepeating: event.isARepeat, extending: extending)
            case KeyCode.j:
                if vm.focusArea != .history {
                    vm.focusArea = .history
                }
                // Vertical mode: follow the setting to move up/down; horizontal mode keeps the app default, j = right
                let offset: Int
                if isVertical {
                    offset = isReversedVerticalDirection ? -1 : 1
                } else {
                    offset = 1
                }
                return moveSelection(offset: offset, isRepeating: event.isARepeat, extending: extending)
            case KeyCode.k:
                if vm.focusArea != .history {
                    vm.focusArea = .history
                }
                // Vertical mode: follow the setting to move up/down; horizontal mode keeps the app default, k = left
                let offset: Int
                if isVertical {
                    offset = isReversedVerticalDirection ? 1 : -1
                } else {
                    offset = -1
                }
                return moveSelection(offset: offset, isRepeating: event.isARepeat, extending: extending)
            case KeyCode.slash:  // Focus search field
                if !vm.isSearchFocusSuppressed {
                    vm.focusArea = .search
                }
                return nil
            case KeyCode.d:  // 'd' key for dd command
                return handleVimDKey()
            default:
                break
            }

            // These Vim commands only work when focus is on history
            if vm.focusArea == .history {
                switch event.keyCode {
                case KeyCode.x:  // Delete selected item(s)
                    return deleteSelectedItems()
                case KeyCode.y:  // Copy and move to top (yank)
                    return copyAndMoveToTop()
                default:
                    break
                }
            }
        }

        guard vm.focusArea == .history else {
            log.debug("focusArea is not .history (\(vm.focusArea)), passing event through")
            return event
        }

        if commandKey == "z", !vm.isShowingDeleteConfirm, undoDeletion() {
            return nil
        }

        if hasOnlyControlModifier(event) {
            switch event.keyCode {
            case KeyCode.a:
                // Emacs: line start -> the true newest page in the database (mirrors Ctrl+E; after Ctrl+E the DB head page must be reloaded, or the list stays stuck in a tail slice)
                interaction.listJumpTask?.cancel()
                let searchSerial = dataStore.searchSerial
                interaction.listJumpTask = Task { @MainActor in
                    guard !Task.isCancelled, dataStore.searchSerial == searchSerial else { return }
                    let ok = await dataStore.jumpToTrueListHead()
                    if ok, !Task.isCancelled, dataStore.searchSerial == searchSerial {
                        handleItemsChanged()
                    }
                }
                return nil
            case KeyCode.e:
                // Emacs: line end -> the true last page in the database (single query, no intermediate pages scanned)
                interaction.listJumpTask?.cancel()
                let searchSerial = dataStore.searchSerial
                interaction.listJumpTask = Task { @MainActor in
                    guard !Task.isCancelled, dataStore.searchSerial == searchSerial else { return }
                    let ok = await dataStore.jumpToTrueListTail()
                    if ok, !Task.isCancelled, dataStore.searchSerial == searchSerial {
                        // `onChange(items)` may not fire when the content is unchanged, so refresh orderedItems and move selection to the end explicitly
                        handleItemsChanged()
                    }
                }
                return nil
            case KeyCode.p:
                return moveSelection(offset: -1, isRepeating: event.isARepeat)
            case KeyCode.n:
                return moveSelection(offset: 1, isRepeating: event.isARepeat)
            case KeyCode.b:
                if vm.layoutMode == .horizontal {
                    return moveSelection(offset: -1, isRepeating: event.isARepeat)
                }
                return event
            case KeyCode.f:
                if vm.layoutMode == .horizontal {
                    return moveSelection(offset: 1, isRepeating: event.isARepeat)
                }
                return event
            default:
                break
            }
        }

        let extending = relevantModifiers(for: event) == .shift
        switch event.keyCode {
        case KeyCode.leftArrow:
            if vm.layoutMode == .horizontal {
                return moveSelection(offset: -1, isRepeating: event.isARepeat, extending: extending)
            }
            return event  // Vertical mode ignores left/right arrows
        case KeyCode.rightArrow:
            if vm.layoutMode == .horizontal {
                return moveSelection(offset: 1, isRepeating: event.isARepeat, extending: extending)
            }
            return event  // Vertical mode ignores left/right arrows
        case KeyCode.upArrow:
            if vm.layoutMode == .vertical {
                return moveSelection(offset: -1, isRepeating: event.isARepeat, extending: extending)
            }
            return event  // Up arrow in horizontal mode is handled above
        case KeyCode.downArrow:
            if vm.layoutMode == .vertical {
                return moveSelection(offset: 1, isRepeating: event.isARepeat, extending: extending)
            }
            return event  // Down arrow in horizontal mode is handled above
        case KeyCode.space:
            return togglePreview()
        case KeyCode.return, KeyCode.keypadEnter:
            guard !vm.hasPendingSearch,
                  interaction.appliedSearchPublication == dataStore.searchPublicationSerial else { return nil }
            return pasteSelectedItem(asPlainText: event.modifierFlags.contains(.shift))
        case KeyCode.delete, KeyCode.forwardDelete:
            log.info("Delete key pressed, calling deleteSelectedItem")
            return deleteSelectedItem()
        default:
            break
        }

        return event
    }

    func showQuitConfirmAlert() {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = NSLocalizedString("是否要关闭本 APP", comment: "Panel Cmd+Q quit confirm title")
        alert.informativeText = NSLocalizedString("如果您想使用光标助手功能，请使用快捷键 Option + Q", comment: "Panel Cmd+Q quit confirm guidance")
        alert.addButton(withTitle: NSLocalizedString("取消", comment: "Panel Cmd+Q quit confirm: cancel"))
        alert.addButton(withTitle: NSLocalizedString("确认关闭", comment: "Panel Cmd+Q quit confirm: confirm"))

        let response = alert.runModal()
        if response == .alertSecondButtonReturn {
            NSApp.terminate(nil)
        }
    }
    
    func quickPasteIndex(for keyCode: UInt16) -> Int? {
        let keyCodes: [UInt16: Int] = [
            0x12: 0,
            0x13: 1,
            0x14: 2,
            0x15: 3,
            0x17: 4,
            0x16: 5,
            0x1A: 6,
            0x1C: 7,
            0x19: 8,
        ]
        return keyCodes[keyCode]
    }

    private func useQuickPasteItem(_ item: ClipboardItem) {
        guard PasteQueueService.shared.isQueueMode else { return vm.pasteItem(item) }
        // Queue mode: modifier + 1-9 selects/deselects queue items
        if PasteQueueService.shared.isInQueue(item) {
            PasteQueueService.shared.removeFromQueue(item)
        } else {
            PasteQueueService.shared.addToQueue(item)
        }
    }

    func quickPasteModifierFlags() -> NSEvent.ModifierFlags {
        switch DeckUserDefaults.quickPasteNumberModifier {
        case .command:
            return .command
        case .option:
            return .option
        case .control:
            return .control
        }
    }
    
    func moveSelection(offset: Int, isRepeating: Bool = false, extending: Bool = false) -> NSEvent? {
        let items = displayItems
        let count = items.count
        guard count > 0 else {
            selectedId = nil
            showPreviewId = nil
            cancelPreviewUpdateTask()
            NSSound.beep()
            return nil
        }
        
        let currentIndex = selectedId.flatMap { id in
            items.firstIndex { $0.id == id }
        } ?? 0
        
        let newIndex = max(0, min(currentIndex + offset, count - 1))
        
        if offset < 0, newIndex < HistoryViewportPagingPolicy.prefetchMargin {
            loadNewerPage(followingSelection: true)
        }
        guard newIndex != currentIndex else {
            if interaction.previousPageLoadTask == nil { NSSound.beep() }
            return nil
        }
        
        let newId = items[newIndex].id
        interaction.lastSelectionWasRepeating = isRepeating
        if extending {
            extendSelection(to: items[newIndex], asRange: true, scrolls: true)
        } else {
            clearMarks()
            selectedId = newId
        }

        // Update preview to follow selection ONLY if preview was manually opened
        if isPreviewOpen {
            schedulePreviewUpdate(for: newId, isRepeating: isRepeating)
        }
        
        if offset > 0, shouldLoadMore(at: newIndex) {
            dataStore.loadNextPage()
        }
        
        return nil
    }

    func cycleTags(forward: Bool) -> NSEvent? {
        let tagOrder = vm.tags.map(\.id)
        guard !tagOrder.isEmpty else { return nil }

        let nextIndex: Int
        if let currentIndex = tagOrder.firstIndex(of: vm.selectedTagId) {
            let delta = forward ? 1 : -1
            nextIndex = (currentIndex + delta + tagOrder.count) % tagOrder.count
        } else {
            nextIndex = forward ? 0 : tagOrder.count - 1
        }

        let nextId = tagOrder[nextIndex]
        if let nextTag = vm.tags.first(where: { $0.id == nextId }) {
            vm.selectTag(nextTag)
        }

        return nil
    }
    
    func togglePreview() -> NSEvent? {
        if let id = selectedId {
            if isPreviewOpen {
                isPreviewOpen = false
                cancelPreviewUpdateTask()
                showPreviewId = nil
            } else {
                isPreviewOpen = true
                updatePreviewNow(for: id)
            }
        }
        return nil
    }
    
    func pasteSelectedItem(asPlainText: Bool) -> NSEvent? {
        guard let id = selectedId,
              let item = dataStore.items.first(where: { $0.id == id }) else {
            return nil
        }
        if asPlainText, vm.markedItemIDs.isEmpty, item.itemType == .image || item.isFileURLImage, item.ocrTextForImage == nil {
            // The text of a new image may not be recognized yet.
            Task {
                await OCRService.shared.recognizeNow(item, evenInLowPowerMode: true)
                guard selectedId == item.id, dataStore.isPanelActive, item.ocrTextForImage != nil else {
                    NSSound.beep()
                    return
                }
                vm.pasteItem(item, asPlainText: true)
            }
            return nil
        }
        vm.pasteSelection(around: item, asPlainText: asPlainText)
        return nil
    }
    
    func deleteSelectedItem() -> NSEvent? {
        log.info("deleteSelectedItem: selectedId=\(String(describing: selectedId))")
        guard let id = selectedId,
              let item = dataStore.items.first(where: { $0.id == id }) else {
            log.warn("deleteSelectedItem: no item found for selectedId")
            NSSound.beep()
            return nil
        }
        deleteItem(item)
        return nil
    }
}
