// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

@MainActor
final class AppDelegate: NSObject {
    static var shared: AppDelegate?

    // Debug: set true to always show the welcome guide on launch.
    private let forceWelcomeGuideOnLaunch = false

    var menuBarItem: NSStatusItem?
    let statusBarIconState = StatusBarIconState()
    var pauseMenuItem: NSMenuItem?
    private var pauseSubmenu: NSMenu?
    private var pauseStateObserver: NSObjectProtocol?
    private var databaseErrorObserver: NSObjectProtocol?
    private var orbitBridgeObserver: NSObjectProtocol?
    private var hasShownAccessibilityPermissionAlert = false

    lazy var statusMenu: NSMenu = {
        let menu = NSMenu(title: "Deck")

        let showItem = NSMenuItem(
            title: NSLocalizedString("显示 Deck", comment: "Menu bar: Show Deck"),
            action: #selector(showMainWindow),
            keyEquivalent: "p"
        )
        showItem.keyEquivalentModifierMask = .command
        menu.addItem(showItem)

        menu.addItem(NSMenuItem.separator())

        pauseMenuItem = NSMenuItem(
            title: NSLocalizedString("暂停记录", comment: "Menu bar: Pause recording"),
            action: nil,
            keyEquivalent: ""
        )
        pauseMenuItem?.image = NSImage(systemSymbolName: "pause.circle", accessibilityDescription: nil)
        pauseSubmenu = buildPauseSubmenu()
        pauseMenuItem?.submenu = pauseSubmenu
        if let pauseMenuItem { menu.addItem(pauseMenuItem) }

        menu.addItem(NSMenuItem.separator())

        let settingsItem = NSMenuItem(
            title: NSLocalizedString("偏好设置...", comment: "Menu bar: Preferences"),
            action: #selector(showSettings),
            keyEquivalent: ","
        )
        settingsItem.image = NSImage(systemSymbolName: "gearshape", accessibilityDescription: nil)
        menu.addItem(settingsItem)

        let feedbackItem = NSMenuItem(
            title: NSLocalizedString("反馈意见", comment: "Menu bar: Feedback"),
            action: #selector(sendFeedback),
            keyEquivalent: ""
        )
        feedbackItem.image = NSImage(systemSymbolName: "paperplane", accessibilityDescription: nil)
        menu.addItem(feedbackItem)

        menu.addItem(NSMenuItem.separator())

        let versionItem = NSMenuItem(
            title: currentVersionMenuTitle(),
            action: nil,
            keyEquivalent: ""
        )
        versionItem.image = NSImage(systemSymbolName: "info.circle", accessibilityDescription: nil)
        versionItem.isEnabled = false
        menu.addItem(versionItem)

        let checkUpdateItem = NSMenuItem(
            title: NSLocalizedString("检查更新", comment: "Menu bar: Check for updates"),
            action: #selector(checkForUpdatesFromMenu),
            keyEquivalent: ""
        )
        checkUpdateItem.image = NSImage(systemSymbolName: "arrow.down.circle", accessibilityDescription: nil)
        menu.addItem(checkUpdateItem)

        menu.addItem(NSMenuItem.separator())

        let quitItem = NSMenuItem(
            title: NSLocalizedString("退出 Deck", comment: "Menu bar: Quit Deck"),
            action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "q"
        )
        menu.addItem(quitItem)

        return menu
    }()

    lazy var mainWindowController = MainWindowController.shared
    lazy var settingsWindowController = SettingsWindowController.shared
}

// MARK: - NSApplicationDelegate

extension AppDelegate: NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        #if DEBUG
        let callbackStarted = DispatchTime.now().uptimeNanoseconds
        #endif
        Self.shared = self

        #if DEBUG
        // Memory-benchmark host: open an isolated database and do not start
        // clipboard monitoring, CLI install, sync, or the welcome window.
        if MemOptIsolation.isRequested {
            guard MemOptIsolation.isActive else {
                fputs("MEMOPT_FAIL storage must be inside the temporary directory\n", stderr)
                Darwin.exit(EXIT_FAILURE)
            }
            setvbuf(stdout, nil, _IONBF, 0)
            setvbuf(stderr, nil, _IONBF, 0)
            let startup = MemOptIsolation.active?.scenario == "cold-open-load"
                ? try? MemOptBenchmark.StartupProbe(callbackStarted: callbackStarted)
                : nil
            DeckSQLManager.shared.configureSensitiveCacheObservation()
            DeckDataStore.shared.setup()
            let setupFinished = startup.map { _ in DispatchTime.now().uptimeNanoseconds }
            Task { @MainActor in
                do {
                    try await MemOptBenchmark.run(startup: startup, setupFinished: setupFinished)
                    fputs("MEMOPT_OK\n", stdout)
                    fflush(stdout)
                    Darwin.exit(EXIT_SUCCESS)
                } catch {
                    fputs("MEMOPT_FAIL \(error)\n", stderr)
                    fflush(stderr)
                    Darwin.exit(EXIT_FAILURE)
                }
            }
            return
        }
        #endif

        NSApp.setActivationPolicy(.accessory)
        
        initializeApp()
        applyAppearanceSettings()
        
        let shouldForceWelcome = forceWelcomeGuideOnLaunch
        if shouldForceWelcome || !DeckUserDefaults.hasLaunchedBefore {
            if !DeckUserDefaults.hasLaunchedBefore {
                DeckUserDefaults.hasLaunchedBefore = true
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                WelcomeWindowController.shared.show()
            }
        }
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
        true
    }

    func applicationWillTerminate(_ notification: Notification) {
        ClipboardService.shared.shutdown()
        CLIBridgeService.shared.stop()
        OrbitCLIBridgeService.shared.stopMonitoringOrbit()
        DeckClipSocketService.shared.stop()
        AgentProcess.stopAll()
        IOSSyncService.shared.stop()
        if let pauseStateObserver {
            NotificationCenter.default.removeObserver(pauseStateObserver)
        }
        if let databaseErrorObserver {
            NotificationCenter.default.removeObserver(databaseErrorObserver)
        }
        if let orbitBridgeObserver {
            DistributedNotificationCenter.default().removeObserver(orbitBridgeObserver)
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            handleOpenURL(url)
        }
    }

    private func initializeApp() {
        logInputMonitoringStartupState()

        setupMenuBar()

        // Initialize early so it captures the last non-Deck app.
        _ = ContextAwareService.shared

        ClipboardService.shared.startListening()

        DeckSQLManager.shared.configureSensitiveCacheObservation()
        DeckDataStore.shared.setup()

        OrbitCLIBridgeService.shared.startMonitoringOrbit()

        DeckClipAuth.ensureTokenReady()
        DeckClipAuth.writeLocaleFile()
        DeckClipPeerValidator.shared.initialize()
        if DeckUserDefaults.cliBridgeEnabled {
            DeckClipSocketService.shared.start()
        }
        DeckCLIInstaller.installIfNeeded()

        IOSSyncService.shared.applyUserDefaultsState()

        setupMultipeerCallbacks()
        setupDirectConnectCallbacks()

        HotKeyManager.shared.initialize()

        // Touch the service so it registers the queue paste handler.
        _ = PasteQueueService.shared

        checkAccessibilityPermission()

        initializeCursorAssistant()

        // Schedule update checks (daily at Beijing 8pm)
        UpdateNotificationManager.shared.start()
        UpdateCoordinator.shared.start()
        UpdateService.shared.restoreAvailableUpdateFromPersistedRecord()
        UpdateService.shared.autoCheckIfNeeded()
        let didRemoveCurrentUpdate = UpdateService.shared.cleanupUpdateArtifactsForCurrentVersion()
        let removedBackups = UpdateService.shared.cleanupOldAppBackupsInApplications()
        let didRemovePostUpdateArtifacts = didRemoveCurrentUpdate || removedBackups > 0
        schedulePostUpdateCongratsIfNeeded(didRemoveCurrentUpdate: didRemovePostUpdateArtifacts)

        // Schedule diagnostics uploads (daily at local 3pm)
        DiagnosticsUploadService.shared.start()

        scheduleDeferredPerformanceWarmups()

        pauseStateObserver = NotificationCenter.default.addObserver(
            forName: .clipboardPauseStateChanged,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.updatePauseState()
            }
        }
        updatePauseState()

        databaseErrorObserver = NotificationCenter.default.addObserver(
            forName: .databaseError,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let userInfo = notification.userInfo,
                  let message = userInfo["message"] as? String,
                  let isCritical = userInfo["isCritical"] as? Bool else { return }
            MainActor.assumeIsolated {
                self?.handleDatabaseError(message: message, isCritical: isCritical)
            }
        }

        orbitBridgeObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("DeckOrbitBridgeAction"),
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let userInfo = notification.userInfo,
                  let action = userInfo["action"] as? String else { return }
            let uniqueIds = userInfo["uniqueIds"] as? [String] ?? []
            MainActor.assumeIsolated {
                self?.handleOrbitBridgeNotification(action: action, uniqueIds: uniqueIds)
            }
        }
    }

    private func logInputMonitoringStartupState() {
        log.info(
            "InputMonitoringStartup: inputMonitoring=energyOptimizedDefault; copyMonitor=flagsChanged -> temporary keyDown while Command is held; deckShortcuts=flagsChanged -> temporary keyDown for Deck shortcut chords"
        )
    }

    private func scheduleDeferredPerformanceWarmups() {
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1.2) {
            _ = ScriptPluginService.shared
        }
    }

    private func handleOrbitBridgeNotification(action: String, uniqueIds: [String]) {
        switch action {
        case "delete":
            guard !uniqueIds.isEmpty else { return }
            Task { @MainActor in
                for id in uniqueIds {
                    _ = await DeckDataStore.shared.deleteItemByUniqueId(id)
                }
            }
        default:
            break
        }
    }

    private func handleDatabaseError(message: String, isCritical: Bool) {
        let alert = NSAlert()
        alert.alertStyle = isCritical ? .critical : .warning
        alert.messageText = isCritical ? "数据库错误" : "数据库警告"
        alert.informativeText = """
            \(message)

            这可能导致剪贴板历史无法正常保存。
            建议检查磁盘空间或重启应用。
            """
        alert.addButton(withTitle: "知道了")
        alert.addButton(withTitle: "打开设置")

        let response = alert.runModal()
        if response == .alertSecondButtonReturn {
            SettingsWindowController.shared.toggleWindow()
        }

        // Reset the error state so the user can be notified again.
        DeckSQLManager.shared.resetErrorState()
    }

    private func schedulePostUpdateCongratsIfNeeded(didRemoveCurrentUpdate: Bool) {
        guard UpdateService.shared.shouldShowPostUpdateCongrats(didRemoveCurrentUpdate: didRemoveCurrentUpdate) else {
            return
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            SettingsWindowController.shared.showWindow()
            self.showPostUpdateCongratsAlert()
        }
    }

    private func showPostUpdateCongratsAlert() {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = NSLocalizedString("更新完成", comment: "Post update: title")
        alert.informativeText = NSLocalizedString("Deck 已更新到最新版本，感谢支持！", comment: "Post update: message")
        alert.addButton(withTitle: NSLocalizedString("好的", comment: "Post update: OK"))

        if let window = SettingsWindowController.shared.window {
            alert.beginSheetModal(for: window, completionHandler: nil)
        } else {
            alert.runModal()
        }
    }

    private func checkAccessibilityPermission() {
        guard !AXIsProcessTrusted(), !hasShownAccessibilityPermissionAlert else { return }

        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            guard let self, !AXIsProcessTrusted(), !self.hasShownAccessibilityPermissionAlert else {
                return
            }

            // After replacing the app bundle or refreshing a signed build,
            // tccd/LaunchServices can lag behind for a short moment. Confirm
            // the state one more time before telling the user the permission
            // is missing.
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
                guard let self, !AXIsProcessTrusted(), !self.hasShownAccessibilityPermissionAlert else {
                    return
                }

                self.hasShownAccessibilityPermissionAlert = true

                let alert = NSAlert()
                alert.messageText = NSLocalizedString("需要辅助功能权限", comment: "Accessibility permission required")
                alert.informativeText = NSLocalizedString(
                    "Deck 需要辅助功能权限才能自动粘贴内容到其它应用。\n\n请在系统设置中授权 Deck 访问辅助功能。如果列表里已经有 Deck 且开关是打开的（更新后签名变化会出现这种情况），请先选中它点「−」删除，再重新添加。",
                    comment: "Accessibility permission alert message"
                )
                alert.alertStyle = .informational
                alert.addButton(withTitle: NSLocalizedString("打开系统设置", comment: "Open System Settings"))
                alert.addButton(withTitle: NSLocalizedString("稍后设置", comment: "Set later"))

                let response = alert.runModal()
                if response == .alertFirstButtonReturn {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                        NSWorkspace.shared.open(url)
                    }
                }
            }
        }
    }

    private func applyAppearanceSettings() {
        let appearanceMode = AppearanceMode(rawValue: DeckUserDefaults.appearance) ?? .system

        DispatchQueue.main.async {
            switch appearanceMode {
            case .system:
                NSApp.appearance = nil
            case .light:
                NSApp.appearance = NSAppearance(named: .aqua)
            case .dark:
                NSApp.appearance = NSAppearance(named: .darkAqua)
            }
        }
    }

    private func initializeCursorAssistant() {
        // Instantiating the controller sets up its callbacks.
        _ = CursorAssistantController.shared

        CursorAssistantService.shared.isEnabled = DeckUserDefaults.cursorAssistantEnabled
    }
}

extension AppDelegate {
    func toggleWindow(_ completionHandler: (() -> Void)? = nil) {
        mainWindowController.toggleWindow(completionHandler)
    }
}
