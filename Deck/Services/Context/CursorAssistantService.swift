// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Cursor Assistant - Context-aware clipboard suggestions at cursor position
// Triggered by triple-tap modifier key (default: Shift)

import AppKit
import Carbon

enum TriggerMatchResult {
    case types([ClipItemType])
    case templateLibrary(UUID)
}

// MARK: - Trigger Key Type

enum CursorAssistantTriggerKey: String, CaseIterable {
    case shift = "shift"
    case option = "option"
    case control = "control"
    case command = "command"

    var keyCodes: Set<CGKeyCode> {
        switch self {
        case .shift:
            return [56, 60]
        case .option:
            return [58, 61]
        case .control:
            return [59, 62]
        case .command:
            return [55, 54]
        }
    }

    var requiredFlag: CGEventFlags {
        switch self {
        case .shift:
            return .maskShift
        case .option:
            return .maskAlternate
        case .control:
            return .maskControl
        case .command:
            return .maskCommand
        }
    }

    var symbol: String {
        switch self {
        case .shift:
            return "⇧"
        case .option:
            return "⌥"
        case .control:
            return "⌃"
        case .command:
            return "⌘"
        }
    }

    var displayName: String {
        switch self {
        case .shift:
            return NSLocalizedString("Shift", comment: "Shift")
        case .option:
            return NSLocalizedString("Option", comment: "Option")
        case .control:
            return NSLocalizedString("Control", comment: "Control")
        case .command:
            return NSLocalizedString("Command", comment: "Command")
        }
    }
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

    private let triggerWords: [String: [ClipItemType]] = [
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
    private(set) var matchedTriggerWordLength: Int = 0

    func resetTriggerWordLength() {
        matchedTriggerWordLength = 0
    }

    private var inputBuffer: String = ""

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

    var onShow: ((_ items: [ClipboardItem], _ cursorPosition: NSPoint) -> Void)?

    var onHide: (() -> Void)?

    var onSelect: ((_ item: ClipboardItem) -> Void)?

    var onSelectionChange: ((_ index: Int) -> Void)?

    private init() {}

    // MARK: - Public Methods

    func startMonitoring() {
        guard eventTap == nil else { return }

        let eventMask = (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.flagsChanged.rawValue)

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: CGEventMask(eventMask),
            callback: { proxy, type, event, refcon in
                guard let refcon = refcon else { return Unmanaged.passUnretained(event) }
                let service = Unmanaged<CursorAssistantService>.fromOpaque(refcon).takeUnretainedValue()
                return service.handleCGEvent(proxy: proxy, type: type, event: event)
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            log.error("CursorAssistant: Failed to create event tap. Need accessibility permission.")
            return
        }

        eventTap = tap

        runLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)

        if let source = runLoopSource {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        }

        CGEvent.tapEnable(tap: tap, enable: true)

        log.info("CursorAssistant: Started monitoring with CGEvent tap")
    }

    func stopMonitoring() {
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

        hide()
        log.info("CursorAssistant: Stopped monitoring")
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

    func addTriggerWord(_ word: String, types: [ClipItemType]) {
        var triggers = DeckUserDefaults.cursorAssistantTriggers
        triggers[word.lowercased()] = types.map { $0.rawValue }
        DeckUserDefaults.cursorAssistantTriggers = triggers
    }

    func removeTriggerWord(_ word: String) {
        var triggers = DeckUserDefaults.cursorAssistantTriggers
        triggers.removeValue(forKey: word.lowercased())
        DeckUserDefaults.cursorAssistantTriggers = triggers
    }

    /// Returns all trigger words (built-in + custom)
    func getAllTriggerWords() -> [String: [ClipItemType]] {
        var all = triggerWords
        let custom = DeckUserDefaults.cursorAssistantTriggers
        for (word, typeStrings) in custom {
            let types = typeStrings.compactMap { ClipItemType(rawValue: $0) }
            if !types.isEmpty {
                all[word] = types
            }
        }
        return all
    }

    // MARK: - Assistant Logic

    private func triggerAssistant() {
        Task { @MainActor in
            matchedTriggerWordLength = 0

            // Step 1: check the in-memory buffer
            var matchResult = findMatchingResult()

            // Step 2: if the buffer has no match, try reading on-screen context (AX API fallback)
            if matchResult == nil {
                if let screenText = readTextBeforeCursor(length: 10) {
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

            let cursorPosition = getCursorPosition()

            matchedItems = items
            selectedIndex = 0
            isShowing = true

            onShow?(items, cursorPosition)

            await log.debug("CursorAssistant: Showing \(items.count) items at \(cursorPosition), trigger word length: \(matchedTriggerWordLength)")
        }
    }

    /// - Parameter text: optional external text; uses inputBuffer when nil
    /// - Returns: the match, or nil if none
    private func findMatchingResult(from text: String? = nil) -> TriggerMatchResult? {
        let buffer = (text ?? inputBuffer).lowercased()
        guard !buffer.isEmpty else { return nil }

        // 1. Template library bindings first (higher priority)
        let templateBindings = DeckUserDefaults.cursorAssistantTemplateBindings
        for (word, libraryIdString) in templateBindings {
            if buffer.hasSuffix(word) {
                if let libraryId = UUID(uuidString: libraryIdString) {
                    matchedTriggerWordLength = word.count
                    log.debug("CursorAssistant: Matched template binding '\(word)'")
                    return .templateLibrary(libraryId)
                }
            }
        }

        // 2. Type trigger words
        let allTriggers = getAllTriggerWords()
        for (word, types) in allTriggers {
            if buffer.hasSuffix(word) {
                matchedTriggerWordLength = word.count
                log.debug("CursorAssistant: Matched trigger word '\(word)'")
                return .types(types)
            }
        }

        matchedTriggerWordLength = 0
        return nil
    }

    private func findMatchingItems(types: [ClipItemType]) async -> [ClipboardItem] {
        await DeckDataStore.shared.fetchRecentItems(limit: 5, types: types)
    }

    // MARK: - Template Library Bindings

    func bindTriggerWordToTemplate(_ word: String, library: TemplateLibrary) {
        var bindings = DeckUserDefaults.cursorAssistantTemplateBindings
        bindings[word.lowercased()] = library.id.uuidString
        DeckUserDefaults.cursorAssistantTemplateBindings = bindings
        log.info("CursorAssistant: Bound trigger word '\(word)' to template library '\(library.name)'")
    }

    func unbindTriggerWordFromTemplate(_ word: String) {
        var bindings = DeckUserDefaults.cursorAssistantTemplateBindings
        bindings.removeValue(forKey: word.lowercased())
        DeckUserDefaults.cursorAssistantTemplateBindings = bindings
        log.debug("CursorAssistant: Unbound trigger word '\(word)' from template library")
    }

    func getTemplateBindings() -> [(word: String, library: TemplateLibrary)] {
        let bindings = DeckUserDefaults.cursorAssistantTemplateBindings
        return bindings.compactMap { word, libraryIdString in
            guard let libraryId = UUID(uuidString: libraryIdString),
                  let library = TemplateLibraryService.shared.getLibrary(byId: libraryId) else {
                return nil
            }
            return (word, library)
        }
    }

    private enum AccessibilityAnchorSource: String {
        case caretRange = "caret-range"
        case previousCharacter = "previous-character"
        case nextCharacter = "next-character"
        case focusedElementFrame = "focused-element-frame"
        case focusedWindowFrame = "focused-window-frame"
    }

    private struct AccessibilityTextAnchor {
        let point: NSPoint
        let source: AccessibilityAnchorSource
    }

    private struct CaretPositionContext {
        let anchor: NSPoint
        let focusedElementFrame: NSRect?
        let focusedWindowFrame: NSRect?
        let source: AccessibilityAnchorSource
    }

    private func getCursorPosition() -> NSPoint {
        let mouse = NSEvent.mouseLocation

        // Prefer the text insertion point; fall back to the mouse only if every AX approach fails, so the mouse position does not interfere in terminals etc.
        guard let context = getCaretPositionContextFromAccessibility() else {
            return mouse
        }

        if isPointOnAnyScreen(context.anchor),
           isReliableCaretPosition(
               context.anchor,
               focusedElementFrame: context.focusedElementFrame,
               focusedWindowFrame: context.focusedWindowFrame
           ) {
            log.debug("CursorAssistant: Resolved anchor via \(context.source.rawValue) at \(context.anchor)")
            return context.anchor
        }

        if let fallback = fallbackAnchor(from: context.focusedElementFrame),
           isPointOnAnyScreen(fallback) {
            log.debug("CursorAssistant: Recovered off-screen anchor via focused-element-frame at \(fallback)")
            return fallback
        }

        if let fallback = fallbackAnchor(from: context.focusedWindowFrame),
           isPointOnAnyScreen(fallback) {
            log.debug("CursorAssistant: Recovered off-screen anchor via focused-window-frame at \(fallback)")
            return fallback
        }

        return mouse
    }

    private func isPointOnAnyScreen(_ point: NSPoint) -> Bool {
        NSScreen.screens.contains { screen in
            screen.frame.insetBy(dx: -2, dy: -2).contains(point)
        }
    }

    private func isPoint(_ point: NSPoint, inside frame: NSRect?, padding: CGFloat = 24) -> Bool {
        guard let frame else { return false }
        return frame.insetBy(dx: -padding, dy: -padding).contains(point)
    }

    private func isReliableCaretPosition(
        _ point: NSPoint,
        focusedElementFrame: NSRect?,
        focusedWindowFrame: NSRect?
    ) -> Bool {
        if isPoint(point, inside: focusedElementFrame) {
            return true
        }

        if isPoint(point, inside: focusedWindowFrame) {
            return true
        }

        // Some apps do not expose the input area or window frame; keep trusting the insertion point as long as it is still on screen.
        return focusedElementFrame == nil && focusedWindowFrame == nil
    }

    private func fallbackAnchor(from frame: NSRect?) -> NSPoint? {
        guard let frame, frame.width > 0, frame.height > 0 else { return nil }

        // When a terminal does not expose the real insertion point, fall back to the lower-left of the focused input area, as close to the usual input position as possible instead of the mouse.
        let insetX = min(max(frame.width * 0.12, 18), 72)
        let insetY = min(max(frame.height * 0.10, 18), 56)
        return NSPoint(x: frame.minX + insetX, y: frame.minY + insetY)
    }

    private func axUIElement(from value: CFTypeRef?) -> AXUIElement? {
        guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return unsafeDowncast(value, to: AXUIElement.self)
    }

    private func axValue(from value: CFTypeRef?) -> AXValue? {
        guard let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        return unsafeDowncast(value, to: AXValue.self)
    }

    private func getCaretPositionContextFromAccessibility() -> CaretPositionContext? {
        guard AXIsProcessTrusted(),
              let focusedApp = NSWorkspace.shared.frontmostApplication else {
            return nil
        }

        let appElement = AXUIElementCreateApplication(focusedApp.processIdentifier)

        var focusedElementValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appElement, kAXFocusedUIElementAttribute as CFString, &focusedElementValue) == .success,
              let focusedElement = axUIElement(from: focusedElementValue) else {
            return nil
        }

        let focusedElementFrame = getAccessibilityFrame(from: focusedElement)

        var focusedWindowValue: CFTypeRef?
        let focusedWindow: AXUIElement? = {
            guard AXUIElementCopyAttributeValue(appElement, kAXFocusedWindowAttribute as CFString, &focusedWindowValue) == .success else {
                return nil
            }
            return axUIElement(from: focusedWindowValue)
        }()

        let focusedWindowFrame = focusedWindow.flatMap { self.getAccessibilityFrame(from: $0) }

        if let textAnchor = getCaretPosition(from: focusedElement) {
            return CaretPositionContext(
                anchor: textAnchor.point,
                focusedElementFrame: focusedElementFrame,
                focusedWindowFrame: focusedWindowFrame,
                source: textAnchor.source
            )
        }

        if let fallback = fallbackAnchor(from: focusedElementFrame) {
            return CaretPositionContext(
                anchor: fallback,
                focusedElementFrame: focusedElementFrame,
                focusedWindowFrame: focusedWindowFrame,
                source: .focusedElementFrame
            )
        }

        if let fallback = fallbackAnchor(from: focusedWindowFrame) {
            return CaretPositionContext(
                anchor: fallback,
                focusedElementFrame: focusedElementFrame,
                focusedWindowFrame: focusedWindowFrame,
                source: .focusedWindowFrame
            )
        }

        return nil
    }

    private func getSelectedTextRange(from element: AXUIElement) -> CFRange? {
        var selectedRange: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &selectedRange) == .success,
              let selectedRangeValue = axValue(from: selectedRange) else {
            return nil
        }

        var range = CFRange()
        guard AXValueGetValue(selectedRangeValue, .cfRange, &range),
              range.location != kCFNotFound,
              range.location >= 0,
              range.length >= 0 else {
            return nil
        }

        return range
    }

    private func getBoundsForRange(_ range: CFRange, in element: AXUIElement) -> CGRect? {
        var mutableRange = range
        guard let rangeValue = AXValueCreate(.cfRange, &mutableRange) else {
            return nil
        }

        var bounds: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(
            element,
            kAXBoundsForRangeParameterizedAttribute as CFString,
            rangeValue,
            &bounds
        ) == .success,
              let boundsValue = axValue(from: bounds) else {
            return nil
        }

        var rect = CGRect.zero
        guard AXValueGetValue(boundsValue, .cgRect, &rect) else {
            return nil
        }

        return rect
    }

    private func textAnchor(
        for range: CFRange,
        in element: AXUIElement,
        source: AccessibilityAnchorSource,
        useTrailingEdge: Bool
    ) -> AccessibilityTextAnchor? {
        guard let rect = getBoundsForRange(range, in: element) else {
            return nil
        }

        let convertedRect = convertAccessibilityRectToScreenCoordinates(rect)
        let x = useTrailingEdge ? convertedRect.maxX : convertedRect.minX
        return AccessibilityTextAnchor(
            point: NSPoint(x: x, y: convertedRect.minY),
            source: source
        )
    }

    private func getCaretPosition(from element: AXUIElement) -> AccessibilityTextAnchor? {
        guard let selectedRange = getSelectedTextRange(from: element) else {
            return nil
        }

        if let anchor = textAnchor(
            for: selectedRange,
            in: element,
            source: .caretRange,
            useTrailingEdge: selectedRange.length > 0
        ) {
            return anchor
        }

        // Many apps return kAXErrorNoValue for a zero-length insertion point; derive the caret position from the adjacent character rect instead.
        guard selectedRange.length == 0 else {
            return nil
        }

        if selectedRange.location > 0,
           let anchor = textAnchor(
               for: CFRange(location: selectedRange.location - 1, length: 1),
               in: element,
               source: .previousCharacter,
               useTrailingEdge: true
           ) {
            return anchor
        }

        if let anchor = textAnchor(
            for: CFRange(location: selectedRange.location, length: 1),
            in: element,
            source: .nextCharacter,
            useTrailingEdge: false
        ) {
            return anchor
        }

        return nil
    }

    private func getAccessibilityFrame(from element: AXUIElement) -> NSRect? {
        guard let positionValue = copyAXValueAttribute(from: element, attribute: kAXPositionAttribute as CFString),
              let sizeValue = copyAXValueAttribute(from: element, attribute: kAXSizeAttribute as CFString) else {
            return nil
        }

        var position = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(positionValue, .cgPoint, &position),
              AXValueGetValue(sizeValue, .cgSize, &size) else {
            return nil
        }

        return convertAccessibilityRectToScreenCoordinates(CGRect(origin: position, size: size))
    }

    private func copyAXValueAttribute(from element: AXUIElement, attribute: CFString) -> AXValue? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &value) == .success else {
            return nil
        }
        return axValue(from: value)
    }

    private func convertAccessibilityRectToScreenCoordinates(_ rect: CGRect) -> NSRect {
        let screenMaxY = NSScreen.screens.map { $0.frame.maxY }.max() ?? 0
        return NSRect(
            x: rect.origin.x,
            y: screenMaxY - rect.origin.y - rect.height,
            width: rect.width,
            height: rect.height
        )
    }

    // MARK: - Screen Context Reading

    /// Reads the text before the cursor (for on-screen context detection)
    /// - Parameter length: number of characters to read (5-10 recommended)
    /// - Returns: the text before the cursor, or nil on failure
    private func readTextBeforeCursor(length: Int = 10) -> String? {
        guard AXIsProcessTrusted() else { return nil }
        guard let focusedApp = NSWorkspace.shared.frontmostApplication else { return nil }

        let appElement = AXUIElementCreateApplication(focusedApp.processIdentifier)

        var focusedElement: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appElement, kAXFocusedUIElementAttribute as CFString, &focusedElement) == .success,
              let element = axUIElement(from: focusedElement) else {
            return nil
        }

        var selectedRangeValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &selectedRangeValue) == .success,
              let selectedRangeValue = axValue(from: selectedRangeValue) else {
            return nil
        }

        var selectedRange = CFRange()
        guard AXValueGetValue(selectedRangeValue, .cfRange, &selectedRange) else {
            return nil
        }

        let start = max(0, selectedRange.location - length)
        let readLength = selectedRange.location - start
        guard readLength > 0 else { return nil }

        var readRange = CFRange(location: start, length: readLength)
        guard let rangeValue = AXValueCreate(.cfRange, &readRange) else {
            return nil
        }

        var textValue: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(
            element,
            kAXStringForRangeParameterizedAttribute as CFString,
            rangeValue,
            &textValue
        ) == .success else {
            return nil
        }

        return textValue as? String
    }

    // MARK: - Trigger Word Deletion

    /// - Parameter length: number of characters to delete
    func deleteTriggerWord(length: Int) {
        guard length > 0, AXIsProcessTrusted() else { return }

        let source = CGEventSource(stateID: .privateState)
        source?.localEventsSuppressionInterval = 0.0

        guard let source else { return }

        // 0x33 is the virtual key code of Delete
        for _ in 0..<length {
            guard let keyDown = CGEvent(keyboardEventSource: source, virtualKey: 0x33, keyDown: true),
                  let keyUp = CGEvent(keyboardEventSource: source, virtualKey: 0x33, keyDown: false) else {
                continue
            }

            keyDown.post(tap: .cghidEventTap)
            keyUp.post(tap: .cghidEventTap)
        }

        log.debug("CursorAssistant: Deleted \(length) characters (trigger word)")
    }
}
