// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

@MainActor
final class AppDelegate: NSObject {
    static var shared: AppDelegate?

    // Debug: set true to always show the welcome guide on launch.
    private let forceWelcomeGuideOnLaunch = false

    var menuBarItem: NSStatusItem?
    var statusBarIcon: StatusBarIcon?
    var menuBarHold: TouchMonitor?
    var pasteStackMenuItem: NSMenuItem?
    var pauseMenuItem: NSMenuItem?
    private var pauseSubmenu: NSMenu?
    private var pauseStateObserver: NSObjectProtocol?
    private var pasteStackStateObserver: NSObjectProtocol?
    private var databaseErrorObserver: NSObjectProtocol?
    private var agentTermSignalSource: DispatchSourceSignal?
    private var hasShownAccessibilityPermissionAlert = false
    var isInitialized = false
    private var wasReopenedEarly = false

    lazy var statusMenu: NSMenu = {
        let menu = NSMenu(title: "Deck")
        menu.delegate = self

        let showItem = NSMenuItem(
            title: NSLocalizedString("显示 Deck", comment: "Menu bar: Show Deck"),
            action: #selector(showMainWindow),
            keyEquivalent: "p"
        )
        showItem.keyEquivalentModifierMask = .command
        menu.addItem(showItem)

        menu.addItem(NSMenuItem.separator())

        pasteStackMenuItem = NSMenuItem(
            title: NSLocalizedString("启动粘贴栈", comment: "Menu bar: Start Paste Stack"),
            action: #selector(togglePasteStackFromMenu),
            keyEquivalent: ""
        )
        pasteStackMenuItem?.image = NSImage(systemSymbolName: "square.stack.3d.up", accessibilityDescription: nil)
        if let pasteStackMenuItem { menu.addItem(pasteStackMenuItem) }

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
        ScrollGestureGuard.shared.start()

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

        // A renewed process waits for the one it replaces, which was asked to quit.
        if let previous = ProcessRenewal.previousProcess {
            hasShownAccessibilityPermissionAlert = true
            ProcessRenewal.whenExited(previous) {
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        self.initializeApp()
                        self.applyAppearanceSettings()
                    }
                }
            }
            return
        }

        initializeApp()
        applyAppearanceSettings()
        
        if forceWelcomeGuideOnLaunch || !DeckUserDefaults.hasLaunchedBefore {
            DeckUserDefaults.hasLaunchedBefore = true
            // The guide asks for the permission itself.
            hasShownAccessibilityPermissionAlert = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                WelcomeWindowController.shared.show()
            }
        }
    }

    /// Opening Deck again always shows something, also when its shortcut does not work and its menu bar icon is hidden.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        // AppKit brings these to the front.
        if sender.windows.contains(where: { !($0 is DeckPanel) && $0.canBecomeMain && ($0.isVisible || $0.isMiniaturized) }) {
            return true
        }
        // A click on a notification reopens Deck as well, just before or after macOS tells about the click.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            guard !UpdateNotificationManager.shared.wasJustClicked else { return }
            self.showPanelAfterReopening()
        }
        return false
    }

    private func showPanelAfterReopening() {
        guard isInitialized else {
            wasReopenedEarly = true
            return
        }
        showPanel()
    }

    private func showPanel() {
        ClipboardService.shared.reconcileOnUserInteractionIfNeeded()
        mainWindowController.showIfClosed()
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
        true
    }

    func applicationWillTerminate(_ notification: Notification) {
        PasteQueueService.existing?.closeQueue(style: .immediate)
        if DeckUserDefaults.lanSharingEnabled {
            LANSharingAlertController.shared.dismissPendingReceive()
        }
        ClipboardService.shared.shutdown()
        ProcessRenewal.releaseAgentLeaseIfNeeded(changeCount: ClipboardService.shared.changeCount)
        OrbitCLIBridgeService.shared.stopMonitoringOrbit()
        if DeckUserDefaults.cliBridgeEnabled {
            DeckClipSocketService.shared.stop()
        }
        RemoteAIService.shared.quit()
        AgentProcess.stopAll()
        if let pauseStateObserver {
            NotificationCenter.default.removeObserver(pauseStateObserver)
        }
        if let pasteStackStateObserver {
            NotificationCenter.default.removeObserver(pasteStackStateObserver)
        }
        if let databaseErrorObserver {
            NotificationCenter.default.removeObserver(databaseErrorObserver)
        }
        agentTermSignalSource?.cancel()
        agentTermSignalSource = nil
        if Diagnostics.current != nil { DiagnosticsUploadService.shared.stop(discard: false) }
    }

    /// Routes POSIX SIGTERM through clean `DeckAgent` lease handback before termination
    /// so both interactive Quit and daemon-managed SIGTERM execute `RELEASE_LEASE`.
    private func installAgentTermHandler() {
        guard agentTermSignalSource == nil else { return }
        signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        source.setEventHandler {
            MainActor.assumeIsolated {
                PasteQueueService.existing?.closeQueue(style: .immediate)
                ClipboardService.shared.shutdown()
                ProcessRenewal.releaseAgentLeaseIfNeeded(changeCount: ClipboardService.shared.changeCount)
                NSApp.terminate(nil)
                Darwin.exit(EXIT_SUCCESS)
            }
        }
        source.resume()
        agentTermSignalSource = source
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            handleOpenURL(url)
        }
    }

    func application(_ application: NSApplication, didReceiveRemoteNotification userInfo: [String: Any]) {
        CloudSyncService.shared.remoteNotification()
    }

    private func initializeApp() {
        if DeckUserDefaults.diagnosticsUploadEnabled { DiagnosticsUploadService.shared.start() }
        let initialization = Diagnostics.begin(ProcessRenewal.previousProcess == nil ? .startup : .renewal)
        defer {
            isInitialized = true
            initialization?.finish()
        }
        logInputMonitoringStartupState()

        setupMenuBar()

        // Initialize ContextAware lazily only when the user actually enabled it.
        if DeckUserDefaults.contextAwareEnabled {
            _ = ContextAwareService.shared
        }

        // What was copied while the previous process handed over is recorded now.
        if let state = ProcessRenewal.takePreviousClipboardState() {
            ClipboardService.shared.changeCount = state.changeCount
            if let copied = state.copied { ClipboardService.shared.contents = (state.changeCount, copied) }
            if state.isUniversalClipboardUnrecorded {
                ClipboardService.shared.universalClipboardUnrecorded = state.changeCount
            }
        } else if let agentHandoff = ProcessRenewal.acquireAgentLease() {
            ClipboardService.shared.changeCount = agentHandoff
            ClipboardService.shared.onGenerationAcknowledged = { count in
                ProcessRenewal.notifyAgentCommitted(changeCount: count)
            }
            installAgentTermHandler()
        }
        ClipboardService.shared.startListening()
        // Keep the public poller running when only the displays are asleep.
        if ProcessRenewal.screensWereAsleep, CGDisplayIsAsleep(CGMainDisplayID()) != 0 {
            ClipboardService.shared.suspendPrivatePasteboardBridgeForSystemTransition(reason: "screen sleep before launch")
        }

        // It also forgets the keys when the screen locks. Nothing waits for them here: what is copied while macOS asks the person goes
        // to the history that is open already.
        _ = SecurityService.shared
        Task { _ = await SecurityService.prepareKey() }
        DeckSQLManager.shared.configureSensitiveCacheObservation()
        DeckDataStore.shared.migrateTemplatesEncryption = { encrypt, key in
            TemplateLibraryService.shared.migrateEncryption(encrypt: encrypt, using: key)
        }
        DeckDataStore.shared.finalizeTemplatesMigration = {
            TemplatePayloadStore.shared.clearPendingMigrationMarker()
        }
        TemplateLibraryService.prepareLegacyStorageIfNeeded()
        DeckDataStore.shared.prefetchLinkMetadata = { url, includeImage in
            // Avoid spinning up URLSession or fetching HTML/favicons during background copies while panel is closed.
            guard NSApp.windows.contains(where: { $0 is DeckPanel && $0.isVisible }) else { return }
            LinkMetadataService.shared.prefetch(for: url, includeImage: includeImage)
        }
        DeckDataStore.shared.setup()
        if DeckUserDefaults.cloudSyncEnabled || DeckUserDefaults.nearbySyncEnabled {
            CloudSyncService.shared.start()
        } else {
            DeckSQLManager.shared.stopSyncRecording()
        }

        OrbitCLIBridgeService.shared.startMonitoringOrbit()

        DeckClipAuth.writeLocaleFile()
        if DeckUserDefaults.cliBridgeEnabled {
            DeckClipSocketService.shared.start()
        }
        DeckCLIInstaller.installIfNeeded()

        removeRetiredSyncData()

        if DeckUserDefaults.lanSharingEnabled {
            setupLANSharingIfNeeded()
        }

        HotKeyManager.shared.initialize()
        BackgroundActivity.update()

        // Touch the service so it registers the queue paste handler.
        _ = PasteQueueService.shared

        checkAccessibilityPermission()

        if DeckUserDefaults.cursorAssistantEnabled {
            initializeCursorAssistant()
        }
        SettingsWindowController.onPreferencesChangedWhileOpen = { [weak self] in
            self?.wireEnabledLazyServicesIfNeeded()
        }

        // Schedule update checks (daily at Beijing 8pm)
        UpdateNotificationManager.shared.start()
        UpdateCoordinator.shared.start()
        UpdateService.shared.restoreAvailableUpdateFromPersistedRecord()
        UpdateService.shared.autoCheckIfNeeded()
        if UpdateService.shared.shouldRunStartupArtifactCleanup() {
            let didRemoveCurrentUpdate = UpdateService.shared.cleanupUpdateArtifactsForCurrentVersion()
            let removedBackups = UpdateService.shared.cleanupOldAppBackupsInApplications()
            UpdateService.shared.markStartupArtifactCleanupCompleted()
            let didRemovePostUpdateArtifacts = didRemoveCurrentUpdate || removedBackups > 0
            schedulePostUpdateCongratsIfNeeded(didRemoveCurrentUpdate: didRemovePostUpdateArtifacts)
        }

        ProcessRenewal.shared.start()
        OCRBacklog.shared.resume()
        if ProcessRenewal.shouldOpenPanelOnLaunch || wasReopenedEarly {
            showPanel()
        }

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

        pasteStackStateObserver = NotificationCenter.default.addObserver(
            forName: .pasteStackStateChanged,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.updatePasteStackIndicator()
            }
        }
        updatePasteStackIndicator()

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
    }

    /// Deck 1.4.7 and earlier kept these for sync with iPhone and iCloud.
    private func removeRetiredSyncData() {
        let defaults = UserDefaults.standard
        let keys = [
            "iosSyncEnabled", "iosSyncPortHints", "iosSyncLastSuccessfulPort", "iosSyncLastSyncAt", "iosSyncOnboardingCompleted",
            "iCloudSyncEnabled", "iCloudEncryptionEnabled", "iCloudLastSyncDate",
            "cloudSyncServerChangeToken", "cloudSyncDeviceId", "cloudSyncInFlightUniqueIds"
        ].filter { defaults.object(forKey: $0) != nil }
        guard !keys.isEmpty else { return }

        keys.forEach(defaults.removeObject)
        SecItemDelete([
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: "com.deck.ios-sync.pairing",
            kSecAttrAccount: "active"
        ] as CFDictionary)
    }

    private func logInputMonitoringStartupState() {
        log.info(
            "InputMonitoringStartup: inputMonitoring=adaptivePollingWithOptionalPush; copyMonitor=commandModifier; deckShortcuts=flagsChanged -> temporary keyDown for Deck shortcut chords"
        )
    }

    private func handleDatabaseError(message: String, isCritical: Bool) {
        let alert = NSAlert()
        alert.alertStyle = isCritical ? .critical : .warning
        alert.messageText = isCritical
            ? NSLocalizedString("数据库错误", comment: "Database alert: critical")
            : NSLocalizedString("数据库警告", comment: "Database alert: warning")
        alert.informativeText = message + "\n\n" + NSLocalizedString(
            "Deck 可能无法保存剪贴板历史。请检查磁盘空间，或重新打开 Deck。",
            comment: "Database alert: what it means and what to do"
        )
        alert.addButton(withTitle: NSLocalizedString("好", comment: "Database alert: OK"))
        alert.addButton(withTitle: NSLocalizedString("打开设置", comment: "Go to settings"))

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

                AccessibilityPermission.ask()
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

    func initializeCursorAssistant() {
        // Instantiating the controller sets up its callbacks.
        _ = CursorAssistantController.shared

        CursorAssistantService.shared.isEnabled = DeckUserDefaults.cursorAssistantEnabled
    }

    /// Called by Settings when the user enables lazily-initialized features during a session.
    func wireEnabledLazyServicesIfNeeded() {
        if DeckUserDefaults.contextAwareEnabled {
            _ = ContextAwareService.shared
        }
        if DeckUserDefaults.lanSharingEnabled {
            setupLANSharingIfNeeded()
        }
        if DeckUserDefaults.cursorAssistantEnabled {
            initializeCursorAssistant()
        }
    }
}

extension AppDelegate {
    func toggleWindow(_ completionHandler: (() -> Void)? = nil) {
        ClipboardService.shared.reconcileOnUserInteractionIfNeeded()
        mainWindowController.toggleWindow(completionHandler)
    }
}
