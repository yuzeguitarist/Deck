// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Cursor Assistant - Context-aware clipboard suggestions at cursor position
// Triggered by triple-tap modifier key (default: Shift)

import AppKit

enum TriggerMatchResult {
    case types([ClipItemType])
    case templateLibrary(UUID)
}

// MARK: - Cursor Assistant Service

@Observable
final class CursorAssistantService {
    static let shared = CursorAssistantService(editor: CaretLocator.Editor())

    /// Max interval between consecutive trigger key presses (seconds)
    private let tapThreshold: TimeInterval = 0.25

    private let requiredTapCount = 3

    /// Digit keys 1-9 quick select (main keyboard): keyCode -> index
    private static let numberKeyCodeIndex: [CGKeyCode: Int] = [
        18: 0, 19: 1, 20: 2, 21: 3, 23: 4, 22: 5, 26: 6, 28: 7, 25: 8
    ]

    let triggerWords: [String: [ClipItemType]] = [
        "json": [.code],
        "code": [.code],
        "url": [.url],
        "link": [.url],
        "addr": [.url, .text],
        "img": [.image],
        "image": [.image],
        "file": [.file],
        "color": [.color],
        "text": [.text],
        "swift": [.code],
        "py": [.code],
        "js": [.code],
    ]

    // MARK: - State

    var isEnabled: Bool = false {
        didSet {
            if isEnabled {
                startMonitoring()
            } else {
                stopMonitoring()
            }
        }
    }

    var triggerKey: CursorAssistantTriggerKey {
        get {
            CursorAssistantTriggerKey(rawValue: DeckUserDefaults.cursorAssistantTriggerKey) ?? .shift
        }
        set {
            DeckUserDefaults.cursorAssistantTriggerKey = newValue.rawValue
        }
    }

    /// Custom trigger key (e.g. ⌘K); a single press triggers
    var customTriggerShortcut: KeyboardShortcut {
        get { DeckUserDefaults.cursorAssistantCustomShortcut }
        set { DeckUserDefaults.cursorAssistantCustomShortcut = newValue }
    }

    private(set) var matchedItems: [ClipboardItem] = []

    var selectedIndex: Int = 0

    private var session: CursorAssistantSession?
    var isShowing: Bool { session != nil }
    let editor: any CursorAssistantEditor

    private var lastTriggerKeyTime: Date?

    private var tapCount: Int = 0

    /// Cooldown end time (a cooldown is required after pasting)
    private var cooldownEndTime: Date?

    /// Cooldown duration (seconds)
    private let cooldownDuration: TimeInterval = 0.8

    /// CGEvent tap
    private var eventTap: CFMachPort?

    /// Run loop source
    private var runLoopSource: CFRunLoopSource?

    /// Looks after the tap whenever the person changes apps, such as after a visit to System Settings.
    private var appChangeObserver: NSObjectProtocol?

    /// The insertion point is a frame on the screen.
    var onShow: ((_ items: [ClipboardItem], _ caret: CGRect) -> Void)?

    var onHide: (() -> Void)?

    var onSelect: ((_ item: ClipboardItem, _ focus: CursorAssistantFocus) -> Void)?

    var onSelectionChange: ((_ index: Int) -> Void)?

    init(editor: any CursorAssistantEditor) {
        self.editor = editor
    }

    // MARK: - Public Methods

    func startMonitoring() {
        if appChangeObserver == nil {
            appChangeObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.hide()
                    self?.startMonitoring()
                }
            }
        }
        guard !hearsKeys else { return }
        removeTap()

        let input = Diagnostics.begin(.inputTap)
        let permitted = AccessibilityPermission.isGranted
        guard permitted, let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: Self.eventMask,
            callback: { _, type, event, refcon in
                guard let refcon = refcon else { return Unmanaged.passUnretained(event) }
                let service = Unmanaged<CursorAssistantService>.fromOpaque(refcon).takeUnretainedValue()
                return service.handleCGEvent(type: type, event: event)
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            input?.finish(permitted ? .failed : .permissionDenied)
            InputMonitoringPermission.tapFailed(isInUse: false)
            return
        }

        eventTap = tap

        runLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)

        if let source = runLoopSource {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        }

        CGEvent.tapEnable(tap: tap, enable: true)
        guard hearsKeys else {
            input?.finish(.failed)
            return InputMonitoringPermission.tapFailed(isInUse: false)
        }
        input?.finish()
        InputMonitoringPermission.tapWorks()
        log.info("CursorAssistant: Started monitoring with CGEvent tap")
    }

    private static let eventMask: CGEventMask = (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.flagsChanged.rawValue)

    /// Without Input Monitoring macOS can leave out the keys and enable the tap for the modifiers, enough for the trigger key.
    private var hearsKeys: Bool {
        guard eventTap != nil else { return false }
        var count: UInt32 = 0
        CGGetEventTapList(0, nil, &count)
        var taps = Array(repeating: CGEventTapInformation(), count: Int(count))
        CGGetEventTapList(count, &taps, &count)
        return taps.contains {
            $0.tappingProcess == getpid() && $0.options == .defaultTap && $0.enabled && $0.eventsOfInterest == Self.eventMask
        }
    }

    func stopMonitoring() {
        if let appChangeObserver { NSWorkspace.shared.notificationCenter.removeObserver(appChangeObserver) }
        appChangeObserver = nil
        removeTap()
        hide()
        log.info("CursorAssistant: Stopped monitoring")
    }

    private func removeTap() {
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
        }

        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            runLoopSource = nil
        }

        if let tap = eventTap {
            CFMachPortInvalidate(tap)
            eventTap = nil
        }
    }

    func hide() {
        _ = finishSession()
    }

    private func finishSession() -> CursorAssistantFocus? {
        guard let session else { return nil }
        self.session = nil
        matchedItems = []
        selectedIndex = 0
        resetTriggerSequence()
        onHide?()
        return session.finish(in: editor)
    }

    private func resetTriggerSequence() {
        lastTriggerKeyTime = nil
        tapCount = 0
    }

    private var isInCooldown: Bool {
        guard let endTime = cooldownEndTime else { return false }
        return Date() < endTime
    }

    func selectCurrent() {
        guard matchedItems.indices.contains(selectedIndex) else { return }
        let item = matchedItems[selectedIndex]
        guard let target = finishSession() else { return }
        cooldownEndTime = Date().addingTimeInterval(cooldownDuration)
        onSelect?(item, target)
    }

    /// Pastes an item the person clicked.
    func select(_ index: Int) {
        selectedIndex = index
        selectCurrent()
    }

    func moveSelection(delta: Int) {
        guard isShowing, !matchedItems.isEmpty else { return }

        selectedIndex = (selectedIndex + delta + matchedItems.count) % matchedItems.count
        onSelectionChange?(selectedIndex)
    }

    private func navigationDeltaForHUD(keyCode: CGKeyCode, event: CGEvent) -> Int? {
        switch keyCode {
        case CGKeyCode(KeyCode.upArrow):
            return -1
        case CGKeyCode(KeyCode.downArrow):
            return 1
        default:
            break
        }

        let modifiers = relevantModifierFlags(from: event.flags)

        if modifiers == .maskControl {
            switch keyCode {
            case CGKeyCode(KeyCode.p):
                return -1
            case CGKeyCode(KeyCode.n):
                return 1
            default:
                break
            }
        }

        if DeckUserDefaults.vimNavigationEnabled, modifiers.isEmpty {
            switch keyCode {
            case CGKeyCode(KeyCode.k):
                return -1
            case CGKeyCode(KeyCode.j):
                return 1
            default:
                break
            }
        }

        return nil
    }

    // MARK: - CGEvent Handler

    func handleCGEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        // Re-enable the tap if it was disabled
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = eventTap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }

        guard type == .keyDown || type == .flagsChanged else {
            return Unmanaged.passUnretained(event)
        }

        let keyCode = CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode))

        if isShowing {
            if type == .flagsChanged {
                return Unmanaged.passUnretained(event)
            }
            if keyCode == 53 {
                DispatchQueue.main.async { self.hide() }
                return nil
            }

            if let delta = navigationDeltaForHUD(keyCode: keyCode, event: event) {
                DispatchQueue.main.async { self.moveSelection(delta: delta) }
                return nil
            }

            if keyCode == 36 {
                DispatchQueue.main.async { self.selectCurrent() }
                return nil
            }

            if let index = Self.numberKeyCodeIndex[keyCode], index < matchedItems.count {
                DispatchQueue.main.async {
                    self.selectedIndex = index
                    self.selectCurrent()
                }
                return nil
            }

            DispatchQueue.main.async { self.hide() }
            return Unmanaged.passUnretained(event)
        }

        if type == .flagsChanged, isTriggerKeyDownEvent(keyCode: keyCode, event: event) {
            if handleTriggerKey() {
                return nil
            }
            return Unmanaged.passUnretained(event)
        }

        if type == .keyDown, isCustomShortcutKeyDownEvent(keyCode: keyCode, event: event) {
            if handleCustomShortcutTrigger() {
                return nil
            }
            return Unmanaged.passUnretained(event)
        }

        return Unmanaged.passUnretained(event)
    }

    /// Handles the trigger key; returns whether it fired
    private func handleTriggerKey() -> Bool {
        guard !isInCooldown, !NSApp.isActive else {
            resetTriggerSequence()
            return false
        }

        let now = Date()

        if let lastTime = lastTriggerKeyTime, now.timeIntervalSince(lastTime) < tapThreshold {
            tapCount += 1

            if tapCount >= requiredTapCount {
                resetTriggerSequence()
                Task { await self.presentAssistant() }
                return true
            } else {
                lastTriggerKeyTime = now
                return false
            }
        } else {
            lastTriggerKeyTime = now
            tapCount = 1
            return false
        }
    }

    private func handleCustomShortcutTrigger() -> Bool {
        guard !isInCooldown else { return false }

        // Do not trigger inside Deck (checked via this process's active state; cheaper than querying NSWorkspace each time)
        guard !NSApp.isActive else { return false }

        // When coexisting with the triple-press logic, firing the custom shortcut must clear the press-streak state
        resetTriggerSequence()

        Task { await self.presentAssistant() }
        return true
    }

    private func isTriggerKeyDownEvent(keyCode: CGKeyCode, event: CGEvent) -> Bool {
        let currentKey = triggerKey
        guard currentKey.keyCodes.contains(keyCode) else { return false }
        let pressedFlags = relevantModifierFlags(from: event.flags)
        return pressedFlags == currentKey.requiredFlag
    }

    private func isCustomShortcutKeyDownEvent(keyCode: CGKeyCode, event: CGEvent) -> Bool {
        let shortcut = customTriggerShortcut
        guard !shortcut.isEmpty else { return false }
        guard shortcut.keyCode == UInt16(keyCode) else { return false }

        let pressedFlags = relevantModifierFlags(from: event.flags)
        let requiredFlags = cgEventFlags(from: shortcut.modifiers)
        return pressedFlags == requiredFlags
    }

    private func relevantModifierFlags(from flags: CGEventFlags) -> CGEventFlags {
        flags.intersection([.maskShift, .maskControl, .maskAlternate, .maskCommand])
    }

    private func cgEventFlags(from modifiers: NSEvent.ModifierFlags) -> CGEventFlags {
        var flags: CGEventFlags = []
        if modifiers.contains(.shift) { flags.insert(.maskShift) }
        if modifiers.contains(.control) { flags.insert(.maskControl) }
        if modifiers.contains(.option) { flags.insert(.maskAlternate) }
        if modifiers.contains(.command) { flags.insert(.maskCommand) }
        return flags
    }

    // MARK: - Assistant Logic

    func presentAssistant() async {
        guard !isShowing, let focus = editor.focus else { return }
        let session = CursorAssistantSession(focus: focus, trigger: findMatchingResult(at: focus))

        var items: [ClipboardItem]
        // Recent items are limited to 5; the template library must show all entries (#138), with a cap to guard against extreme data sizes.
        var displayLimit = 5

        switch session.trigger?.result {
        case .templateLibrary(let libraryId):
            guard let library = TemplateLibraryService.shared.getLibrary(byId: libraryId) else {
                await log.debug("CursorAssistant: Template library not found")
                return
            }
            let templateItems = TemplateLibraryService.shared.getItems(for: library)
            items = templateItems.map { $0.toClipboardItem() }
            displayLimit = 200
            await log.debug("CursorAssistant: Matched template library '\(library.name)' with \(items.count) items")

        case .types(let types):
            items = await findMatchingItems(types: types)

        case nil:
            items = await findMatchingItems(types: [])
        }

        guard !items.isEmpty else {
            await log.debug("CursorAssistant: No matching items found")
            return
        }

        items = Array(items.prefix(displayLimit))

        let caret = await editor.position(in: focus.application)
        guard !isShowing, session.isCurrent(in: editor) else { return }

        matchedItems = items
        selectedIndex = 0
        self.session = session

        onShow?(items, caret)
    }
}
