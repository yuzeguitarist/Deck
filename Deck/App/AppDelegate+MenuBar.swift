// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

extension AppDelegate {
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

        updateMenuBarIcon(paused: ClipboardService.shared.isPaused)
    }

    private func removeMenuBarItem() {
        guard let menuBarItem else { return }
        NSStatusBar.system.removeStatusItem(menuBarItem)
        self.menuBarItem = nil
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
        guard let event = NSApplication.shared.currentEvent else { return }

        if event.type == .leftMouseUp {
            ClipboardService.shared.reconcileOnUserInteractionIfNeeded()
            mainWindowController.toggleWindow()
        } else if event.type == .rightMouseUp {
            menuBarItem?.menu = statusMenu
            sender.performClick(nil)
            menuBarItem?.menu = nil
        }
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
