// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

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
    static let shared = CursorAssistantService()

    /// Max interval between consecutive trigger key presses (seconds)
    private let tapThreshold: TimeInterval = 0.25

    private let requiredTapCount = 3

    private let maxBufferLength = 20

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

    private(set) var isShowing: Bool = false

    /// Length of the currently matched trigger word (for deletion)
    var matchedTriggerWordLength: Int = 0

    var inputBuffer: String = ""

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

    /// Tries again whenever the person changes apps, such as after a visit to System Settings.
    private var retryObserver: NSObjectProtocol?

    /// The insertion point is a frame on the screen.
    var onShow: ((_ items: [ClipboardItem], _ caret: CGRect) -> Void)?

    var onHide: (() -> Void)?

    var onSelect: ((_ item: ClipboardItem) -> Void)?

    var onSelectionChange: ((_ index: Int) -> Void)?

    private init() {}

    // MARK: - Public Methods

    func startMonitoring() {
        guard eventTap == nil || retryObserver != nil else { return }
        removeTap()

        let eventMask: CGEventMask = (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.flagsChanged.rawValue)

        guard InputMonitoringPermission.mayAllowTap(.defaultTap), let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: eventMask,
            callback: { proxy, type, event, refcon in
                guard let refcon = refcon else { return Unmanaged.passUnretained(event) }
                let service = Unmanaged<CursorAssistantService>.fromOpaque(refcon).takeUnretainedValue()
                return service.handleCGEvent(proxy: proxy, type: type, event: event)
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            retryWhenAppChanges()
            return
        }

        eventTap = tap

        runLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)

        if let source = runLoopSource {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        }

        CGEvent.tapEnable(tap: tap, enable: true)
        guard CGEvent.tapIsEnabled(tap: tap) else {
            removeTap()
            retryWhenAppChanges()
            return
        }
        // Without Input Monitoring macOS can leave out the keys and enable the tap for the modifiers, enough for the trigger key.
        guard HotKeyManager.hasEventTap(.defaultTap, for: eventMask) else {
            retryWhenAppChanges()
            return
        }

        stopRetrying()
        InputMonitoringPermission.tapWorks()
        log.info("CursorAssistant: Started monitoring with CGEvent tap")
    }

    private func retryWhenAppChanges() {
        _ = InputMonitoringPermission.tapFailed(isInUse: false)
        guard retryObserver == nil else { return }
        log.error("CursorAssistant: Failed to create event tap. Need accessibility permission.")
        retryObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.startMonitoring() }
        }
    }

    private func stopRetrying() {
        if let retryObserver { NSWorkspace.shared.notificationCenter.removeObserver(retryObserver) }
        retryObserver = nil
    }

    func stopMonitoring() {
        stopRetrying()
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
        guard isShowing else { return }

        isShowing = false

        // Delete the trigger word first (on both cancel and select)
        let triggerLength = matchedTriggerWordLength
        if triggerLength > 0 {
            deleteTriggerWord(length: triggerLength)
        }

        matchedItems = []
        selectedIndex = 0
        matchedTriggerWordLength = 0
        resetState()

        onHide?()
    }

    private func resetState() {
        inputBuffer = ""
        lastTriggerKeyTime = nil
        tapCount = 0
    }

    func startCooldown() {
        cooldownEndTime = Date().addingTimeInterval(cooldownDuration)
        resetState()
    }

    private var isInCooldown: Bool {
        guard let endTime = cooldownEndTime else { return false }
        return Date() < endTime
    }

    func selectCurrent() {
        guard isShowing, selectedIndex < matchedItems.count else { return }

        let item = matchedItems[selectedIndex]

        // Save the trigger word length (it is reset after deletion)
        let triggerLength = matchedTriggerWordLength

        isShowing = false
        matchedItems = []
        selectedIndex = 0
        matchedTriggerWordLength = 0
        startCooldown()
        onHide?()

        // Delete the trigger word first, then paste
        if triggerLength > 0 {
            deleteTriggerWord(length: triggerLength)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) {
                self.onSelect?(item)
            }
        } else {
            onSelect?(item)
        }
    }

    /// Pastes an item the person clicked.
    func select(_ index: Int) {
        selectedIndex = index
        selectCurrent()
    }

    /// Where the person types, or where the pointer is in an app that does not say.
    private func caretOnScreen() async -> CGRect {
        let app = NSWorkspace.shared.frontmostApplication?.processIdentifier
        if AXIsProcessTrusted(), let app, let place = await CaretLocator.locate(in: app),
           NSScreen.screens.contains(where: { $0.frame.insetBy(dx: -2, dy: -2).contains(place.rect.origin) }) {
            return place.rect
        }
        return CGRect(origin: NSEvent.mouseLocation, size: .zero)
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

    private func handleCGEvent(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        // Re-enable the tap if it was disabled
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = eventTap {
                CGEvent.tapEnable(tap: tap, enable: true)
                if !CGEvent.tapIsEnabled(tap: tap) {
                    DispatchQueue.main.async {
                        guard self.isEnabled else { return }
                        self.removeTap()
                        self.startMonitoring()
                    }
                }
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

        if type == .keyDown,
           let chars = extractCharacters(from: event),
           !chars.isEmpty {
            appendToBuffer(chars)
        }

        return Unmanaged.passUnretained(event)
    }

    /// Handles the trigger key; returns whether it fired
    private func handleTriggerKey() -> Bool {
        guard !isInCooldown else {
            lastTriggerKeyTime = nil
            tapCount = 0
            return false
        }

        // Do not trigger inside Deck (checked via this process's active state; cheaper than querying NSWorkspace each time)
        if NSApp.isActive {
            lastTriggerKeyTime = nil
            tapCount = 0
            return false
        }

        let now = Date()

        if let lastTime = lastTriggerKeyTime, now.timeIntervalSince(lastTime) < tapThreshold {
            tapCount += 1

            if tapCount >= requiredTapCount {
                lastTriggerKeyTime = nil
                tapCount = 0
                DispatchQueue.main.async {
                    self.triggerAssistant()
                }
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
        lastTriggerKeyTime = nil
        tapCount = 0

        DispatchQueue.main.async {
            self.triggerAssistant()
        }
        return true
    }

    private func appendToBuffer(_ chars: String) {
        let filtered = chars.filter { $0.isLetter || $0.isNumber }
        guard !filtered.isEmpty else {
            // Non-alphanumeric characters reset the buffer
            inputBuffer = ""
            return
        }

        inputBuffer.append(filtered.lowercased())

        if inputBuffer.count > maxBufferLength {
            inputBuffer = String(inputBuffer.suffix(maxBufferLength))
        }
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

    /// Extract typed characters from a keyDown CGEvent without bridging to NSEvent.
    ///
    /// This runs inside the CGEventTap callback, so keep it small and allocation-free.
    private func extractCharacters(from event: CGEvent) -> String? {
        var actualLength = 0
        var buffer = [UniChar](repeating: 0, count: 8)
        buffer.withUnsafeMutableBufferPointer { ptr in
            guard let base = ptr.baseAddress else { return }
            event.keyboardGetUnicodeString(maxStringLength: ptr.count, actualStringLength: &actualLength, unicodeString: base)
        }
        guard actualLength > 0 else { return nil }
        return String(utf16CodeUnits: buffer, count: actualLength)
    }

    // MARK: - Assistant Logic

    private func triggerAssistant() {
        Task { @MainActor in
            matchedTriggerWordLength = 0

            // Step 1: check the in-memory buffer
            var matchResult = findMatchingResult()

            // Step 2: if the buffer has no match, try reading on-screen context (AX API fallback)
            if matchResult == nil {
                if let screenText = CaretLocator.textBeforeCaret(length: 10) {
                    matchResult = findMatchingResult(from: screenText)
                    if matchResult != nil {
                        await log.debug("CursorAssistant: Matched via screen context reading: '\(screenText)'")
                    }
                }
            }

            var items: [ClipboardItem]
            // Recent items are limited to 5; the template library must show all entries (#138), with a cap to guard against extreme data sizes.
            var displayLimit = 5

            switch matchResult {
            case .templateLibrary(let libraryId):
                guard let library = TemplateLibraryService.shared.getLibrary(byId: libraryId) else {
                    await log.debug("CursorAssistant: Template library not found")
                    matchedTriggerWordLength = 0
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
                matchedTriggerWordLength = 0
                return
            }

            items = Array(items.prefix(displayLimit))

            let caret = await caretOnScreen()

            matchedItems = items
            selectedIndex = 0
            isShowing = true

            onShow?(items, caret)

            await log.debug("CursorAssistant: Showing \(items.count) items at \(caret), trigger word length: \(matchedTriggerWordLength)")
        }
    }
}
