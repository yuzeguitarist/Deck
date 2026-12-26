// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Carbon

final class HotKeyManager {
    static let shared = HotKeyManager()
    private let builtInHotKeyKeys = ["app_launch", "ai_chat"]
    
    private var hotKeys: [String: EventHotKeyRef?] = [:]
    private var handlers: [String: () -> Void] = [:]
    private var isInitialized = false
    private var eventHandlerRef: EventHandlerRef?
    private let hotKeySignature: OSType = OSType(0x4445434B) // "DECK"
    private var hotKeyIds: [String: UInt32] = [:]
    private var handlersById: [UInt32: () -> Void] = [:]
    private var nextHotKeyId: UInt32 = 1

    // MARK: - Hotkey Throttling

    /// Prevent key-repeat / spam from piling up work on the main thread (e.g. rapid ⌘P presses).
    private let hotKeyThrottleInterval: TimeInterval = 0.22
    private var lastHotKeyFireById: [UInt32: TimeInterval] = [:]
    private var pressedHotKeyIds: Set<UInt32> = []

    // MARK: - Modifier Double-Tap

    private var enabledModifiers: CGEventFlags = []
    private var modifierDoubleTap = ModifierDoubleTap()
    private var modifierEventTap: CFMachPort?
    private var modifierRunLoopSource: CFRunLoopSource?
    private var hasLoggedModifierTapFailure = false
    /// Hears the modifier keys when the event tap does not, and counts their taps on its own.
    private var modifierMonitor: ModifierMonitor?
    private var monitoredDoubleTap = ModifierDoubleTap()
    private var lastModifierToggle: CGEventTimestamp = 0

    // MARK: - Recording Suspension

    /// Temporarily disables global hotkeys while a shortcut is being recorded, so the old shortcut cannot fire.
    private var recordingSuspendCount = 0
    private var activeRecorderToken: UUID?
    private var cancelActiveRecorder: (() -> Void)?
    var isHotKeyHandlingSuspended: Bool { recordingSuspendCount > 0 }
    
    private init() {
        registerBuiltInHandlers()
        installGlobalEventHandler()
    }
    
    private func registerBuiltInHandlers() {
        handlers["app_launch"] = {
            self.handleAppLaunchHotKey()
        }
        handlers["ai_chat"] = {
            self.handleAIChatHotKey()
        }
        // Paste Stack is intentionally NOT in `builtInHotKeyKeys` so it stays unset by default (#184/#186).
        handlers["paste_stack"] = {
            self.handlePasteStackHotKey()
        }
    }

    private func handleAppLaunchHotKey(reason: PasteQueueService.TypingPasteStopReason = .deckHotKey) {
        ClipboardService.shared.reconcileOnUserInteractionIfNeeded()
        if PasteQueueService.existing?.cancelTypingPasteIfActive(reason: reason) == true {
            MainWindowController.shared.setPresented(true, animated: true)
            return
        }
        MainWindowController.shared.toggleWindow()
    }

    private func handleAIChatHotKey() {
        if PasteQueueService.existing?.cancelTypingPasteIfActive(reason: .deckHotKey) == true {
            AIChatWindowController.shared.show()
            return
        }
        AIChatWindowController.shared.toggle()
    }

    private func handlePasteStackHotKey() {
        PasteQueueService.shared.togglePasteStackFromHotKey()
    }

    private func defaultHotKeyInfo(for key: String) -> HotKeyInfo? {
        switch key {
        case "app_launch":
            return HotKeyInfo(key: key, shortcut: .defaultAppLaunch)
        case "ai_chat":
            return HotKeyInfo(key: key, shortcut: DeckUserDefaults.aiChatShortcut)
        default:
            return nil
        }
    }

    private func clearedBuiltInHotKeyInfo(for key: String) -> HotKeyInfo? {
        guard builtInHotKeyKeys.contains(key) else { return nil }
        return HotKeyInfo(key: key, shortcut: .empty, isEnabled: false)
    }
    
    private func installGlobalEventHandler() {
        let eventTypes: [EventTypeSpec] = [
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))
        ]

        let status: OSStatus = eventTypes.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return OSStatus(paramErr) }
            return InstallEventHandler(
                GetEventDispatcherTarget(),
                { _, event, userData in
                    guard let userData, let event else { return noErr }

                    var hotKeyID = EventHotKeyID()
                    GetEventParameter(
                        event,
                        UInt32(kEventParamDirectObject),
                        UInt32(typeEventHotKeyID),
                        nil,
                        MemoryLayout<EventHotKeyID>.size,
                        nil,
                        &hotKeyID
                    )

                    let manager = Unmanaged<HotKeyManager>.fromOpaque(userData).takeUnretainedValue()

                    guard hotKeyID.signature == manager.hotKeySignature else {
                        return noErr
                    }

                    let kind = GetEventKind(event)
                    DispatchQueue.main.async {
                        switch kind {
                        case UInt32(kEventHotKeyPressed):
                            manager.handleHotKeyPressed(id: hotKeyID.id)
                        case UInt32(kEventHotKeyReleased):
                            manager.handleHotKeyReleased(id: hotKeyID.id)
                        default:
                            break
                        }
                    }

                    return noErr
                },
                buffer.count,
                base,
                Unmanaged.passUnretained(self).toOpaque(),
                &eventHandlerRef
            )
        }

        if status != noErr {
            eventHandlerRef = nil
            log.error("Failed to install global hotkey event handler (status: \(status))")
        }
    }

    private func handleHotKeyPressed(id: UInt32) {
        guard !isHotKeyHandlingSuspended else { return }

        // Ignore key-repeat while the hotkey is held down.
        // Safety: if we somehow miss the release event, allow recovery after a short timeout.
        let now = ProcessInfo.processInfo.systemUptime
        if pressedHotKeyIds.contains(id) {
            if let last = lastHotKeyFireById[id], now - last > 2.0 {
                pressedHotKeyIds.remove(id)
            } else {
                return
            }
        }
        pressedHotKeyIds.insert(id)

        // Throttle bursts (e.g. rapid ⌘P presses) so we don't overload the main thread with toggles.
        if let last = lastHotKeyFireById[id], now - last < hotKeyThrottleInterval {
            return
        }
        lastHotKeyFireById[id] = now

        handlersById[id]?()
    }

    private func handleHotKeyReleased(id: UInt32) {
        pressedHotKeyIds.remove(id)
    }


    // MARK: - Lifecycle

    func initialize() {
        guard !isInitialized else { return }
        isInitialized = true
        loadHotKeys()
        if DeckUserDefaults.doubleOptionToToggle { enabledModifiers.insert(.maskAlternate) }
        if DeckUserDefaults.doubleCommandToToggle { enabledModifiers.insert(.maskCommand) }
        syncModifierTap()

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(applicationWillTerminate),
            name: NSApplication.willTerminateNotification,
            object: nil
        )
    }

    func updateModifierTapEnabled(_ enabled: Bool) {
        if enabled { enabledModifiers.insert(.maskAlternate) } else { enabledModifiers.remove(.maskAlternate) }
        syncModifierTap()
    }

    func updateCommandModifierTapEnabled(_ enabled: Bool) {
        if enabled { enabledModifiers.insert(.maskCommand) } else { enabledModifiers.remove(.maskCommand) }
        syncModifierTap()
    }

    private func syncModifierTap() {
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.removeObserver(self)
        guard !enabledModifiers.isEmpty, !isHotKeyHandlingSuspended else {
            stopModifierTap()
            modifierMonitor?.stop()
            modifierMonitor = nil
            return
        }

        modifierDoubleTap = ModifierDoubleTap()
        monitoredDoubleTap = ModifierDoubleTap()
        // A double tap that still waits for its confirmation was made before this change of the settings.
        lastModifierToggle = DispatchTime.now().uptimeNanoseconds
        if modifierMonitor == nil {
            modifierMonitor = ModifierMonitor(onPress: { [weak self] in self?.monitoredDoubleTap = ModifierDoubleTap() }) { [weak self] event in
                self?.handleMonitoredEvent(event)
            }
        }
        for name in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.didWakeNotification] {
            workspace.addObserver(self, selector: #selector(recoverModifierTap), name: name, object: nil)
        }
        recoverModifierTap()
    }

    @objc private func applicationWillTerminate() {
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        stopModifierTap()
        unregisterAllHotKeys()
        if let eventHandlerRef {
            let status = RemoveEventHandler(eventHandlerRef)
            if status != noErr {
                log.error("Failed to remove global hotkey event handler (status: \(status))")
            }
            self.eventHandlerRef = nil
        }
    }
    
    private func loadHotKeys() {
        var infos = getAllHotKeys()
        
        // Add default hotkeys if none exists
        if infos.isEmpty {
            // Fresh install: Cmd+Shift+V opens Deck and queue paste uses Ctrl+Cmd+V (existing users unaffected).
            if !DeckUserDefaults.hasQueuePasteShortcutPreference {
                DeckUserDefaults.queuePasteShortcut = .defaultQueuePasteForNewInstall
            }
            infos = builtInHotKeyKeys
                .sorted()
                .compactMap(defaultHotKeyInfo(for:))
                .map { info in
                    guard info.key == "app_launch",
                          DeckUserDefaults.queuePasteShortcut != .defaultAppLaunchForNewInstall else { return info }
                    return HotKeyInfo(key: info.key, shortcut: .defaultAppLaunchForNewInstall)
                }
            saveHotKeys(infos)
        } else {
            var changed = false
            for key in builtInHotKeyKeys.sorted() {
                guard !infos.contains(where: { $0.key == key }),
                      let info = defaultHotKeyInfo(for: key) else { continue }
                infos.append(info)
                changed = true
            }
            if changed {
                saveHotKeys(infos)
            }
        }
        
        for info in infos where info.isEnabled {
            if let handler = handlers[info.key] {
                _ = registerSystemHotKey(info: info, handler: handler)
            }
        }
    }
    
    func getAllHotKeys() -> [HotKeyInfo] {
        DeckUserDefaults.globalHotKeys
    }
    
    private func saveHotKeys(_ hotKeys: [HotKeyInfo]) {
        DeckUserDefaults.globalHotKeys = hotKeys
    }
    
    // MARK: - CRUD
    
    @discardableResult
    func addHotKey(key: String, shortcut: KeyboardShortcut) -> HotKeyInfo? {
        guard !shortcut.isEmpty else { return nil }
        
        var hotKeyList = getAllHotKeys()
        
        if let conflict = hotKeyList.first(where: { $0.shortcut == shortcut || $0.key == key }) {
            log.warn("Hotkey conflict with \(conflict.key)")
            return nil
        }
        
        guard let handler = handlers[key] else {
            log.warn("No handler for key \(key)")
            return nil
        }
        
        let info = HotKeyInfo(key: key, shortcut: shortcut, isEnabled: true)
        guard registerSystemHotKey(info: info, handler: handler) else {
            return nil
        }
        hotKeyList.append(info)
        saveHotKeys(hotKeyList)
        return info
    }
    
    @discardableResult
    func updateHotKey(key: String, shortcut: KeyboardShortcut? = nil, isEnabled: Bool? = nil) -> HotKeyInfo? {
        var hotKeyList = getAllHotKeys()
        guard let index = hotKeyList.firstIndex(where: { $0.key == key }) else { return nil }
        
        let oldInfo = hotKeyList[index]
        let newShortcut = shortcut ?? oldInfo.shortcut
        
        if let shortcut = shortcut, shortcut.isEmpty { return nil }
        
        let newInfo = HotKeyInfo(
            key: key,
            shortcut: newShortcut,
            isEnabled: isEnabled ?? oldInfo.isEnabled
        )
        
        if let otherIndex = hotKeyList.firstIndex(where: { $0.key != key && $0.shortcut == newShortcut }) {
            log.warn("Hotkey conflict with \(hotKeyList[otherIndex].key)")
            return nil
        }

        // Disable without risking hotkey loss.
        if !newInfo.isEnabled {
            if oldInfo.isEnabled {
                unregisterSystemHotKey(key: key)
            }
            hotKeyList[index] = newInfo
            saveHotKeys(hotKeyList)
            return newInfo
        }

        // Swap hotkey registration; rollback on failure to keep the old hotkey alive.
        if oldInfo.isEnabled {
            unregisterSystemHotKey(key: key)
        }

        if let handler = handlers[key], registerSystemHotKey(info: newInfo, handler: handler) {
            hotKeyList[index] = newInfo
            saveHotKeys(hotKeyList)
            return newInfo
        }

        if oldInfo.isEnabled, let handler = handlers[key] {
            _ = registerSystemHotKey(info: oldInfo, handler: handler)
        }
        return nil
    }
    
    @discardableResult
    func deleteHotKey(key: String) -> Bool {
        var hotKeyList = getAllHotKeys()
        if let clearedInfo = clearedBuiltInHotKeyInfo(for: key) {
            if let index = hotKeyList.firstIndex(where: { $0.key == key }) {
                hotKeyList[index] = clearedInfo
            } else {
                hotKeyList.append(clearedInfo)
            }
        } else {
            hotKeyList.removeAll(where: { $0.key == key })
        }
        saveHotKeys(hotKeyList)
        unregisterSystemHotKey(key: key)
        return true
    }
    
    func getHotKey(key: String) -> HotKeyInfo? {
        getAllHotKeys().first(where: { $0.key == key })
    }
    
    // MARK: - System Registration
    
    private func registerSystemHotKey(info: HotKeyInfo, handler: @escaping () -> Void) -> Bool {
        var hotKeyRef: EventHotKeyRef?
        let hotKeyId = hotKeyId(for: info.key)
        let hotKeyID = EventHotKeyID(
            signature: hotKeySignature,
            id: hotKeyId
        )
        
        let status = RegisterEventHotKey(
            UInt32(info.shortcut.keyCode),
            info.carbonModifierFlags,
            hotKeyID,
            GetEventDispatcherTarget(),
            0,
            &hotKeyRef
        )
        
        guard status == noErr else {
            log.error("Failed to register hotkey \(info.key): \(status)")
            hotKeyIds.removeValue(forKey: info.key)
            handlersById.removeValue(forKey: hotKeyId)
            return false
        }

        guard let hotKeyRef else {
            log.error("RegisterEventHotKey returned noErr but hotKeyRef was nil for \(info.key)")
            hotKeyIds.removeValue(forKey: info.key)
            handlersById.removeValue(forKey: hotKeyId)
            return false
        }

        hotKeys[info.key] = hotKeyRef
        handlersById[hotKeyId] = handler
        log.info("Registered hotkey \(info.key) - \(info.displayText)")
        return true
    }
    
    private func unregisterSystemHotKey(key: String) {
        if let hotKeyRef = hotKeys[key], let ref = hotKeyRef {
            UnregisterEventHotKey(ref)
            hotKeys.removeValue(forKey: key)
            if let hotKeyId = hotKeyIds.removeValue(forKey: key) {
                handlersById.removeValue(forKey: hotKeyId)
            }
            log.debug("Unregistered hotkey \(key)")
        }
    }
    
    private func unregisterAllHotKeys() {
        for key in Array(hotKeys.keys) {
            unregisterSystemHotKey(key: key)
        }
    }
    
    func clearAllHotKeys() {
        unregisterAllHotKeys()
        saveHotKeys([])
    }

    @discardableResult
    func beginShortcutRecordingSession(onCancel: (() -> Void)? = nil) -> UUID {
        let previousCancel = cancelActiveRecorder
        let token = UUID()
        activeRecorderToken = token
        cancelActiveRecorder = onCancel

        recordingSuspendCount += 1
        if recordingSuspendCount == 1 {
            unregisterAllHotKeys()
            syncModifierTap()
            log.debug("Hotkey handling suspended for shortcut recording")
        }

        previousCancel?()
        return token
    }

    func endShortcutRecordingSession(token: UUID? = nil) {
        if let token {
            if activeRecorderToken == token {
                activeRecorderToken = nil
                cancelActiveRecorder = nil
            }
        } else {
            activeRecorderToken = nil
            cancelActiveRecorder = nil
        }

        guard recordingSuspendCount > 0 else { return }
        recordingSuspendCount -= 1
        guard recordingSuspendCount == 0 else { return }

        restoreEnabledHotKeys()
        syncModifierTap()
        log.debug("Hotkey handling restored after shortcut recording")
    }

    private func restoreEnabledHotKeys() {
        let infos = getAllHotKeys()
        for info in infos where info.isEnabled {
            guard hotKeys[info.key] == nil else { continue }
            guard let handler = handlers[info.key] else { continue }
            _ = registerSystemHotKey(info: info, handler: handler)
        }
    }

    private func hotKeyId(for key: String) -> UInt32 {
        if let existing = hotKeyIds[key] {
            return existing
        }
        while handlersById[nextHotKeyId] != nil {
            nextHotKeyId &+= 1
        }
        let id = nextHotKeyId
        nextHotKeyId &+= 1
        hotKeyIds[key] = id
        return id
    }

    // MARK: - Modifier Tap Handling

    /// macOS tells Deck about no modifier keys at all.
    var isModifierListeningBlocked: Bool { modifierMonitor?.isBlocked == true }

    @objc private func recoverModifierTap() {
        guard !enabledModifiers.isEmpty, !isHotKeyHandlingSuspended else { return }
        if let tap = modifierEventTap {
            if CFMachPortIsValid(tap) {
                if CGEvent.tapIsEnabled(tap: tap) { return }
                modifierDoubleTap = ModifierDoubleTap()
                CGEvent.tapEnable(tap: tap, enable: true)
                if CGEvent.tapIsEnabled(tap: tap) { return }
            }
            stopModifierTap()
        }

        guard InputMonitoringPermission.mayAllowTap(.listenOnly), let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: ModifierDoubleTap.eventMask,
            callback: { _, type, event, refcon in
                guard let refcon = refcon else { return Unmanaged.passUnretained(event) }
                let manager = Unmanaged<HotKeyManager>.fromOpaque(refcon).takeUnretainedValue()
                manager.handleModifierEvent(type: type, event: event)
                return Unmanaged.passUnretained(event)
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ), let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            reportModifierTapFailure()
            return
        }

        modifierEventTap = tap
        modifierRunLoopSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        guard CGEvent.tapIsEnabled(tap: tap), Self.hasEventTap(.listenOnly, for: ModifierDoubleTap.eventMask) else {
            stopModifierTap()
            reportModifierTapFailure()
            return
        }
        hasLoggedModifierTapFailure = false
    }

    /// Whether an enabled tap of Deck gets all of these events. macOS leaves out the ones that it does not permit.
    static func hasEventTap(_ options: CGEventTapOptions, for events: CGEventMask) -> Bool {
        var count: UInt32 = 0
        guard CGGetEventTapList(0, nil, &count) == .success else { return false }
        var taps = Array(repeating: CGEventTapInformation(), count: Int(count))
        guard CGGetEventTapList(count, &taps, &count) == .success else { return false }
        return taps.contains {
            $0.tappingProcess == getpid() && $0.tapPoint == .cgSessionEventTap && $0.options == options
                && $0.enabled && $0.eventsOfInterest == events
        }
    }

    private func reportModifierTapFailure() {
        guard !hasLoggedModifierTapFailure else { return }
        hasLoggedModifierTapFailure = true
        log.warn("Modifier event tap unavailable; a monitor hears the modifier keys. Will retry on app switch or wake.")
    }

    private func stopModifierTap() {
        if let source = modifierRunLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            modifierRunLoopSource = nil
        }
        if let tap = modifierEventTap {
            CFMachPortInvalidate(tap)
            modifierEventTap = nil
        }
        modifierDoubleTap = ModifierDoubleTap()
    }

    private func handleModifierEvent(type: CGEventType, event: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            modifierDoubleTap = ModifierDoubleTap()
            recoverModifierTap()
            return
        }
        if type == .flagsChanged { modifierMonitor?.heardFromTap(event) }
        // While a password is typed, macOS tells a tap the modifier keys but not the others, so ⌘A and ⌘V look like a double tap.
        if IsSecureEventInputEnabled() {
            modifierDoubleTap = ModifierDoubleTap()
            return
        }
        guard !isHotKeyHandlingSuspended,
              modifierDoubleTap.handle(event, enabled: enabledModifiers, interval: NSEvent.doubleClickInterval) else { return }
        toggleForModifiers(event)
    }

    private var monitorStandsIn: Bool {
        guard let modifierMonitor else { return false }
        return modifierEventTap == nil || modifierMonitor.isTapSilent || IsSecureEventInputEnabled()
    }

    private func handleMonitoredEvent(_ event: CGEvent) {
        modifierMonitor?.watchesPresses = monitorStandsIn
        guard monitoredDoubleTap.handle(event, enabled: enabledModifiers, interval: NSEvent.doubleClickInterval),
              monitorStandsIn else { return }
        modifierMonitor?.confirmDoubleTap { [weak self] in self?.toggleForModifiers(event) }
    }

    /// The tap and the monitor give the same event the same time, so a tap that was only late does not toggle again.
    private func toggleForModifiers(_ event: CGEvent) {
        guard event.timestamp > lastModifierToggle else { return }
        lastModifierToggle = event.timestamp
        DispatchQueue.main.async {
            guard !self.isHotKeyHandlingSuspended else { return }
            self.handleAppLaunchHotKey(reason: .deckModifierTap)
        }
    }
}
