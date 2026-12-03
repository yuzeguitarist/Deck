// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Carbon
import CoreGraphics

// MARK: - KeyboardShortcut Model

struct KeyboardShortcut: Codable, Equatable, Hashable {
    var modifiersRawValue: UInt = 0
    var keyCode: UInt16 = 0
    var displayKey: String = ""
    
    var modifiers: NSEvent.ModifierFlags {
        get { NSEvent.ModifierFlags(rawValue: modifiersRawValue) }
        set { modifiersRawValue = newValue.rawValue }
    }
    
    var isEmpty: Bool { displayKey.isEmpty && modifiersRawValue == 0 }
    
    var displayString: String {
        guard !isEmpty else { return "" }
        return modifiers.symbols + displayKey
    }
    
    static var empty = KeyboardShortcut()
    
    static var defaultAppLaunch: KeyboardShortcut {
        var shortcut = KeyboardShortcut()
        shortcut.modifiers = .command
        shortcut.keyCode = UInt16(kVK_ANSI_P)
        shortcut.displayKey = "P"
        return shortcut
    }

    // New-install default: Command + Shift + V (matches Paste; see #186/#184/#169)
    static var defaultAppLaunchForNewInstall: KeyboardShortcut {
        var shortcut = KeyboardShortcut()
        shortcut.modifiers = [.command, .shift]
        shortcut.keyCode = UInt16(kVK_ANSI_V)
        shortcut.displayKey = "V"
        return shortcut
    }

    // Existing users keep: queue "paste in order" / link-card paste on Command + Shift + V
    static var defaultQueuePaste: KeyboardShortcut {
        var shortcut = KeyboardShortcut()
        shortcut.modifiers = [.command, .shift]
        shortcut.keyCode = UInt16(kVK_ANSI_V)
        shortcut.displayKey = "V"
        return shortcut
    }

    // New-install default: queue "paste in order" gives up Cmd+Shift+V and uses Control + Command + V
    static var defaultQueuePasteForNewInstall: KeyboardShortcut {
        var shortcut = KeyboardShortcut()
        shortcut.modifiers = [.command, .control]
        shortcut.keyCode = UInt16(kVK_ANSI_V)
        shortcut.displayKey = "V"
        return shortcut
    }

    static var defaultTypingPaste: KeyboardShortcut {
        var shortcut = KeyboardShortcut()
        shortcut.modifiers = [.command, .option]
        shortcut.keyCode = UInt16(kVK_ANSI_V)
        shortcut.displayKey = "V"
        return shortcut
    }
}

extension NSEvent.ModifierFlags {
    var symbols: String {
        var s = ""
        if contains(.command) { s += "⌘" }
        if contains(.option) { s += "⌥" }
        if contains(.control) { s += "⌃" }
        if contains(.shift) { s += "⇧" }
        return s
    }
    
    var carbonModifierFlags: UInt32 {
        var flags: UInt32 = 0
        if contains(.command) { flags |= UInt32(cmdKey) }
        if contains(.option) { flags |= UInt32(optionKey) }
        if contains(.control) { flags |= UInt32(controlKey) }
        if contains(.shift) { flags |= UInt32(shiftKey) }
        return flags
    }

}

// MARK: - HotKeyInfo Model

struct HotKeyInfo: Codable, Identifiable, Equatable {
    let key: String
    let shortcut: KeyboardShortcut
    let isEnabled: Bool
    let isGlobal: Bool
    
    var id: String { key }
    
    init(key: String, shortcut: KeyboardShortcut, isEnabled: Bool = true, isGlobal: Bool = true) {
        self.key = key
        self.shortcut = shortcut
        self.isEnabled = isEnabled
        self.isGlobal = isGlobal
    }
    
    var displayText: String { shortcut.displayString }
    var carbonModifierFlags: UInt32 { shortcut.modifiers.carbonModifierFlags }
}

// MARK: - HotKeyManager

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

    private let modifierTapThreshold: TimeInterval = 0.3
    private let modifierTapRequiredCount = 2
    private let modifierTapCooldown: TimeInterval = 0.1

    private var lastOptionTapTime: Date?
    private var optionTapCount = 0
    private var optionCooldownEnd: Date?
    private var optionDoubleTapEnabled = false
    /// Whether an Option key (either side) was already down at the previous flagsChanged event.
    private var optionKeyWasDown = false

    private var lastCommandTapTime: Date?
    private var commandTapCount = 0
    private var commandCooldownEnd: Date?
    private var commandDoubleTapEnabled = false
    /// Whether a Command key (either side) was already down at the previous flagsChanged event.
    private var commandKeyWasDown = false

    private var modifierEventTap: CFMachPort?
    private var modifierRunLoopSource: CFRunLoopSource?
    private var modifierTapEnabled: Bool { optionDoubleTapEnabled || commandDoubleTapEnabled }

    // MARK: - Recording Suspension

    /// Temporarily disables global hotkeys while a shortcut is being recorded, so the old shortcut cannot fire.
    private var recordingSuspendCount = 0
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
    }

    private func handleAppLaunchHotKey(reason: PasteQueueService.TypingPasteStopReason = .deckHotKey) {
        if PasteQueueService.shared.cancelTypingPasteIfActive(reason: reason) {
            MainWindowController.shared.setPresented(true, animated: true)
            return
        }
        MainWindowController.shared.toggleWindow()
    }

    private func handleAIChatHotKey() {
        if PasteQueueService.shared.cancelTypingPasteIfActive(reason: .deckHotKey) {
            AIChatWindowController.shared.show()
            return
        }
        AIChatWindowController.shared.toggle()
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
        updateModifierTapEnabled(DeckUserDefaults.doubleOptionToToggle)
        updateCommandModifierTapEnabled(DeckUserDefaults.doubleCommandToToggle)
        
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(applicationWillTerminate),
            name: NSApplication.willTerminateNotification,
            object: nil
        )
    }

    func updateModifierTapEnabled(_ enabled: Bool) {
        optionDoubleTapEnabled = enabled
        syncModifierTap()
    }

    func updateCommandModifierTapEnabled(_ enabled: Bool) {
        commandDoubleTapEnabled = enabled
        syncModifierTap()
    }

    private func syncModifierTap() {
        if modifierTapEnabled {
            startModifierTap()
        } else {
            stopModifierTap()
        }
    }
    
    @objc private func applicationWillTerminate() {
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
        hotKeyList.append(info)
        saveHotKeys(hotKeyList)
        
        if registerSystemHotKey(info: info, handler: handler) {
            return info
        }
        return nil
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

    func beginShortcutRecordingSession() {
        recordingSuspendCount += 1
        guard recordingSuspendCount == 1 else { return }

        unregisterAllHotKeys()
        stopModifierTap()
        log.debug("Hotkey handling suspended for shortcut recording")
    }

    func endShortcutRecordingSession() {
        guard recordingSuspendCount > 0 else { return }
        recordingSuspendCount -= 1
        guard recordingSuspendCount == 0 else { return }

        restoreEnabledHotKeys()
        if modifierTapEnabled {
            startModifierTap()
        }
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

    private func startModifierTap() {
        guard modifierEventTap == nil else { return }

        // keyDown / mouseDown only interrupt double-tap detection: with combos like Cmd+[ / Cmd+]
        // (Finder/Safari back/forward, mouse side-button macros), the Cmd press would otherwise count as a double-tap (#193).
        let eventMask = (1 << CGEventType.flagsChanged.rawValue)
            | (1 << CGEventType.keyDown.rawValue)
            | (1 << CGEventType.leftMouseDown.rawValue)
            | (1 << CGEventType.rightMouseDown.rawValue)
            | (1 << CGEventType.otherMouseDown.rawValue)

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: CGEventMask(eventMask),
            callback: { proxy, type, event, refcon in
                guard let refcon = refcon else { return Unmanaged.passUnretained(event) }
                let manager = Unmanaged<HotKeyManager>.fromOpaque(refcon).takeUnretainedValue()
                return manager.handleModifierEvent(proxy: proxy, type: type, event: event)
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            log.error("HotKeyManager: Failed to create modifier event tap. Need accessibility permission.")
            return
        }

        modifierEventTap = tap
        modifierRunLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        if let source = modifierRunLoopSource {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        }
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    private func stopModifierTap() {
        if let tap = modifierEventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
        }
        if let source = modifierRunLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            modifierRunLoopSource = nil
        }
        if let tap = modifierEventTap {
            CFMachPortInvalidate(tap)
            modifierEventTap = nil
        }
        resetOptionTapState()
        resetCommandTapState()
    }

    private func handleModifierEvent(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = modifierEventTap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }

        guard modifierTapEnabled else { return Unmanaged.passUnretained(event) }
        guard !isHotKeyHandlingSuspended else { return Unmanaged.passUnretained(event) }
        guard type == .flagsChanged else {
            // Another key or mouse press while a modifier is held, or between taps, means a combo rather than a double-tap.
            resetOptionTapState()
            resetCommandTapState()
            return Unmanaged.passUnretained(event)
        }

        let keyCode = CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode))
        let flags = event.flags

        // A tap counts only if no key of the same kind was down before and one is down now.
        // When both left and right Cmd (or Option) are down, neither the second press nor release may count as a tap, or it would read as a double-tap.
        let optionIsDown = flags.contains(.maskAlternate)
        let optionPressedFromUp = optionIsDown && !optionKeyWasDown
        let optionChordedWithOtherSide = optionIsDown && optionKeyWasDown
        optionKeyWasDown = optionIsDown

        let commandIsDown = flags.contains(.maskCommand)
        let commandPressedFromUp = commandIsDown && !commandKeyWasDown
        let commandChordedWithOtherSide = commandIsDown && commandKeyWasDown
        commandKeyWasDown = commandIsDown

        if optionDoubleTapEnabled {
            let isOptionKey = keyCode == CGKeyCode(kVK_Option) || keyCode == CGKeyCode(kVK_RightOption)
            if isOptionKey && optionChordedWithOtherSide {
                resetOptionTapState()
            } else if isOptionKey {
                let otherModifiers = flags.intersection([.maskCommand, .maskControl, .maskShift])
                if optionPressedFromUp, otherModifiers.isEmpty, !isInOptionCooldown {
                    let now = Date()
                    if let last = lastOptionTapTime, now.timeIntervalSince(last) < modifierTapThreshold {
                        optionTapCount += 1
                    } else {
                        optionTapCount = 1
                    }
                    lastOptionTapTime = now

                    if optionTapCount >= modifierTapRequiredCount {
                        resetOptionTapState()
                        optionCooldownEnd = Date().addingTimeInterval(modifierTapCooldown)
                        DispatchQueue.main.async {
                            self.handleAppLaunchHotKey(reason: .deckModifierTap)
                        }
                    }
                }
            }
        }

        if commandDoubleTapEnabled {
            let isCommandKey = keyCode == CGKeyCode(kVK_Command) || keyCode == CGKeyCode(kVK_RightCommand)
            if isCommandKey && commandChordedWithOtherSide {
                resetCommandTapState()
            } else if isCommandKey {
                let otherModifiers = flags.intersection([.maskAlternate, .maskControl, .maskShift])
                if commandPressedFromUp, otherModifiers.isEmpty, !isInCommandCooldown {
                    let now = Date()
                    if let last = lastCommandTapTime, now.timeIntervalSince(last) < modifierTapThreshold {
                        commandTapCount += 1
                    } else {
                        commandTapCount = 1
                    }
                    lastCommandTapTime = now

                    if commandTapCount >= modifierTapRequiredCount {
                        resetCommandTapState()
                        commandCooldownEnd = Date().addingTimeInterval(modifierTapCooldown)
                        DispatchQueue.main.async {
                            self.handleAppLaunchHotKey(reason: .deckModifierTap)
                        }
                    }
                }
            }
        }

        return Unmanaged.passUnretained(event)
    }

    private var isInOptionCooldown: Bool {
        guard let end = optionCooldownEnd else { return false }
        return Date() < end
    }

    private func resetOptionTapState() {
        lastOptionTapTime = nil
        optionTapCount = 0
    }

    private var isInCommandCooldown: Bool {
        guard let end = commandCooldownEnd else { return false }
        return Date() < end
    }

    private func resetCommandTapState() {
        lastCommandTapTime = nil
        commandTapCount = 0
    }
}
