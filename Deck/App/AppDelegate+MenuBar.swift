// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

extension AppDelegate: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        if menu === statusMenu {
            updatePasteStackMenuItem()
        }
    }

    func updatePasteStackIndicator() {
        let service = PasteQueueService.existing
        let isActive = service?.isCollectingCopies == true
        let remaining = service?.remainingCount ?? 0
        statusBarIcon?.isPasteStackActive = isActive
        if let button = menuBarItem?.button {
            if isActive {
                let title = NSLocalizedString("粘贴栈", comment: "Paste Stack")
                let description = remaining > 0 ? "\(title) · \(remaining)" : title
                button.toolTip = description
                button.setAccessibilityLabel("Deck — \(description)")
            } else {
                button.toolTip = nil
                button.setAccessibilityLabel("Deck")
            }
        }
    }

    func updatePasteStackMenuItem() {
        guard let item = pasteStackMenuItem else { return }
        let service = PasteQueueService.existing
        let isCollecting = service?.isCollectingCopies == true
        let remaining = service?.remainingCount ?? 0

        if isCollecting {
            if remaining > 0 {
                item.title = String.localizedStringWithFormat(
                    NSLocalizedString("关闭粘贴栈 (%lld)", comment: "Menu bar: Close Paste Stack with count"),
                    Int64(remaining)
                )
            } else {
                item.title = NSLocalizedString("关闭粘贴栈", comment: "Menu bar: Close Paste Stack")
            }
            item.image = NSImage(systemSymbolName: "xmark.circle", accessibilityDescription: nil)
        } else {
            item.title = NSLocalizedString("启动粘贴栈", comment: "Menu bar: Start Paste Stack")
            item.image = NSImage(systemSymbolName: "square.stack.3d.up", accessibilityDescription: nil)
        }

        if let hotKey = HotKeyManager.shared.getHotKey(key: "paste_stack"),
           hotKey.isEnabled,
           !hotKey.shortcut.isEmpty,
           let keyEquivalent = Self.menuKeyEquivalent(for: hotKey.shortcut) {
            let modifierMask = hotKey.shortcut.modifiers.intersection([.command, .option, .control, .shift])
            if keyEquivalent == "q" && modifierMask == .command {
                item.keyEquivalent = ""
                item.keyEquivalentModifierMask = []
            } else {
                item.keyEquivalent = keyEquivalent
                item.keyEquivalentModifierMask = modifierMask
            }
        } else {
            item.keyEquivalent = ""
            item.keyEquivalentModifierMask = []
        }

        updatePasteStackIndicator()
    }

    private static func menuKeyEquivalent(for shortcut: KeyboardShortcut) -> String? {
        switch shortcut.keyCode {
        case KeyCode.space:
            return " "
        case KeyCode.return, KeyCode.keypadEnter:
            return "\r"
        case KeyCode.tab:
            return "\t"
        case KeyCode.delete:
            return "\u{08}"
        case KeyCode.forwardDelete:
            return UnicodeScalar(NSDeleteFunctionKey).map(String.init)
        case KeyCode.leftArrow:
            return UnicodeScalar(NSLeftArrowFunctionKey).map(String.init)
        case KeyCode.rightArrow:
            return UnicodeScalar(NSRightArrowFunctionKey).map(String.init)
        case KeyCode.upArrow:
            return UnicodeScalar(NSUpArrowFunctionKey).map(String.init)
        case KeyCode.downArrow:
            return UnicodeScalar(NSDownArrowFunctionKey).map(String.init)
        case 0x7A: return UnicodeScalar(NSF1FunctionKey).map(String.init)
        case 0x78: return UnicodeScalar(NSF2FunctionKey).map(String.init)
        case 0x63: return UnicodeScalar(NSF3FunctionKey).map(String.init)
        case 0x76: return UnicodeScalar(NSF4FunctionKey).map(String.init)
        case 0x60: return UnicodeScalar(NSF5FunctionKey).map(String.init)
        case 0x61: return UnicodeScalar(NSF6FunctionKey).map(String.init)
        case 0x62: return UnicodeScalar(NSF7FunctionKey).map(String.init)
        case 0x64: return UnicodeScalar(NSF8FunctionKey).map(String.init)
        case 0x65: return UnicodeScalar(NSF9FunctionKey).map(String.init)
        case 0x6D: return UnicodeScalar(NSF10FunctionKey).map(String.init)
        case 0x67: return UnicodeScalar(NSF11FunctionKey).map(String.init)
        case 0x6F: return UnicodeScalar(NSF12FunctionKey).map(String.init)
        default:
            break
        }
        guard shortcut.displayKey.count == 1,
              let scalar = shortcut.displayKey.unicodeScalars.first,
              scalar.isASCII else {
            return nil
        }
        return shortcut.displayKey.lowercased()
    }

    @objc func togglePasteStackFromMenu() {
        if PasteQueueService.shared.isCollectingCopies {
            PasteQueueService.shared.closeQueue(style: .earlyManual)
        } else {
            PasteQueueService.shared.startPasteStackFromMenuBar()
        }
    }

    func buildPauseSubmenu() -> NSMenu {
        let submenu = NSMenu()

        let resumeItem = NSMenuItem(
            title: NSLocalizedString("恢复记录", comment: "Pause menu: Resume recording"),
            action: #selector(resumeRecording),
            keyEquivalent: ""
        )
        resumeItem.image = NSImage(systemSymbolName: "play.circle", accessibilityDescription: nil)
        submenu.addItem(resumeItem)

        submenu.addItem(NSMenuItem.separator())

        let pause5min = NSMenuItem(
            title: NSLocalizedString("暂停 5 分钟", comment: "Pause menu: Pause 5 minutes"),
            action: #selector(pause5Minutes),
            keyEquivalent: ""
        )
        submenu.addItem(pause5min)

        let pause15min = NSMenuItem(
            title: NSLocalizedString("暂停 15 分钟", comment: "Pause menu: Pause 15 minutes"),
            action: #selector(pause15Minutes),
            keyEquivalent: ""
        )
        submenu.addItem(pause15min)

        let pause30min = NSMenuItem(
            title: NSLocalizedString("暂停 30 分钟", comment: "Pause menu: Pause 30 minutes"),
            action: #selector(pause30Minutes),
            keyEquivalent: ""
        )
        submenu.addItem(pause30min)

        let pause1hour = NSMenuItem(
            title: NSLocalizedString("暂停 1 小时", comment: "Pause menu: Pause 1 hour"),
            action: #selector(pause1Hour),
            keyEquivalent: ""
        )
        submenu.addItem(pause1hour)

        submenu.addItem(NSMenuItem.separator())

        let pauseIndefinite = NSMenuItem(
            title: NSLocalizedString("暂停直到手动恢复", comment: "Pause menu: Pause indefinitely"),
            action: #selector(pauseIndefinitely),
            keyEquivalent: ""
        )
        submenu.addItem(pauseIndefinite)

        return submenu
    }

    func updatePauseState() {
        let isPaused = ClipboardService.shared.isPaused

        updateMenuBarIcon(paused: isPaused)

        if isPaused {
            if let endTime = ClipboardService.shared.pauseEndTime {
                let formatter = DateFormatter()
                formatter.timeStyle = .short
                pauseMenuItem?.title = String(format: NSLocalizedString("已暂停 (至 %@)", comment: "Pause state: Paused until time"), formatter.string(from: endTime))
            } else {
                pauseMenuItem?.title = NSLocalizedString("已暂停记录", comment: "Pause state: Recording paused")
            }
            pauseMenuItem?.image = NSImage(systemSymbolName: "pause.circle.fill", accessibilityDescription: nil)
        } else {
            pauseMenuItem?.title = NSLocalizedString("暂停记录", comment: "Menu bar: Pause recording")
            pauseMenuItem?.image = NSImage(systemSymbolName: "pause.circle", accessibilityDescription: nil)
        }
    }

    private func updateMenuBarIcon(paused: Bool) {
        statusBarIcon?.isPaused = paused
    }

    func setupMenuBar() {
        guard DeckUserDefaults.showInMenuBar else {
            removeMenuBarItem()
            return
        }

        guard menuBarItem == nil else {
            updateMenuBarIcon(paused: ClipboardService.shared.isPaused)
            updatePasteStackIndicator()
            return
        }

        menuBarItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)

        guard let menuBarItem = menuBarItem else { return }

        menuBarItem.isVisible = true

        let icon = StatusBarIcon(frame: NSRect(x: 0, y: 0, width: 22, height: 22))
        icon.translatesAutoresizingMaskIntoConstraints = false
        if let button = menuBarItem.button {
            button.image = nil
            // The icon is drawn in layers, so VoiceOver reads the item by this name.
            button.setAccessibilityLabel("Deck")
            button.addSubview(icon)
            NSLayoutConstraint.activate([
                icon.centerXAnchor.constraint(equalTo: button.centerXAnchor),
                icon.centerYAnchor.constraint(equalTo: button.centerYAnchor),
                icon.widthAnchor.constraint(equalToConstant: 22),
                icon.heightAnchor.constraint(equalToConstant: 22),
            ])
        }
        statusBarIcon = icon
        menuBarItem.button?.target = self
        menuBarItem.button?.action = #selector(statusBarClick)
        menuBarItem.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        menuBarHold = menuBarItem.button.map { button in
            TouchMonitor.holds(on: button, for: NSEvent.doubleClickInterval) { [weak self, weak button] _ in
                if let button { self?.openStatusMenu(from: button) }
            }
        }

        updateMenuBarIcon(paused: ClipboardService.shared.isPaused)
        updatePasteStackIndicator()
    }

    private func removeMenuBarItem() {
        guard let menuBarItem else { return }
        NSStatusBar.system.removeStatusItem(menuBarItem)
        self.menuBarItem = nil
        menuBarHold = nil
        statusBarIcon = nil
        StatusBarIcon.purgeCachedFilms()
    }

    func setMenuBarIconVisible(_ isVisible: Bool) {
        if isVisible {
            setupMenuBar()
        } else {
            removeMenuBarItem()
        }
    }

    @objc private func statusBarClick(sender: NSStatusBarButton) {
        // A tap with a finger is no event.
        if NSApplication.shared.currentEvent?.type == .rightMouseUp {
            openStatusMenu(from: sender)
        } else {
            showMainWindow()
        }
    }

    private func openStatusMenu(from button: NSStatusBarButton) {
        updatePasteStackMenuItem()
        menuBarItem?.menu = statusMenu
        button.performClick(nil)
        menuBarItem?.menu = nil
    }

    @objc func showMainWindow() {
        ClipboardService.shared.reconcileOnUserInteractionIfNeeded()
        mainWindowController.toggleWindow()
    }

    @objc func showSettings() {
        settingsWindowController.toggleWindow()
    }

    @objc func sendFeedback() {
        FeedbackEmailService.shared.composeFeedbackEmail(source: .clipboardPanel)
    }

    @objc func checkForUpdatesFromMenu() {
        Task { @MainActor in
            if let update = await UpdateService.shared.checkForUpdates(trigger: .settings) {
                UpdatePromptWindowController.shared.show(update: update)
                return
            }

            let alert = NSAlert()
            alert.alertStyle = .informational
            alert.messageText = NSLocalizedString("已是最新版本", comment: "Menu bar: up to date title")
            alert.informativeText = NSLocalizedString("当前已是最新版本。", comment: "Menu bar: up to date message")
            alert.addButton(withTitle: NSLocalizedString("确定", comment: "Common: OK"))
            alert.runModal()
        }
    }

    func currentVersionMenuTitle() -> String {
        let appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        return String(format: NSLocalizedString("版本 %@", comment: "Menu bar: Version info"), appVersion)
    }

    // MARK: - Pause Actions

    @objc private func resumeRecording() {
        ClipboardService.shared.resumeRecording()
    }

    @objc private func pause5Minutes() {
        ClipboardService.shared.pauseRecording(for: 5 * 60)
    }

    @objc private func pause15Minutes() {
        ClipboardService.shared.pauseRecording(for: 15 * 60)
    }

    @objc private func pause30Minutes() {
        ClipboardService.shared.pauseRecording(for: 30 * 60)
    }

    @objc private func pause1Hour() {
        ClipboardService.shared.pauseRecording(for: 60 * 60)
    }

    @objc private func pauseIndefinitely() {
        ClipboardService.shared.pauseRecording()
    }

    func triggerStatusBarPulse() {
        guard !ClipboardService.shared.isPaused else { return }
        statusBarIcon?.bounce()
    }
}
