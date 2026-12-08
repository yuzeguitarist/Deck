// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

@Observable
final class PasteQueueService: @unchecked Sendable {
    static let shared = PasteQueueService()

    enum TypingPasteStopReason: String {
        case userInput
        case escapeKey
        case interruptShortcut
        case repeatedShortcut
        case deckHotKey
        case deckModifierTap
        case screenLocked
        case sessionInactive
        case systemSleep
        case appTerminating
        case safetyLimit
    }

    struct TypingPasteRuntimeState {
        var activeSessionID: UUID?
        var suppressShortcutStartUntil: TimeInterval = 0
    }

    private(set) var queue: [ClipboardItem] = []
    private(set) var isQueueMode: Bool = false
    var isTypingPasteActive: Bool = false
    private var currentIndex: Int = 0
    private var autoExitWorkItem: DispatchWorkItem?

    // Uses a CGEvent tap instead of an NSEvent monitor, which is more reliable.
    // A low-frequency flagsChanged tap stays resident; a keyDown tap is attached only when a Deck shortcut might match,
    // so ordinary typing does not wake Deck on every keyDown.
    var eventTap: CFMachPort?
    var runLoopSource: CFRunLoopSource?
    var keyDownEventTap: CFMachPort?
    var keyDownRunLoopSource: CFRunLoopSource?
    var keyDownTapAutoRemoveWorkItem: DispatchWorkItem?
    var fallbackMonitor: Any?
    @ObservationIgnored var typingPanicEventTap: CFMachPort?
    @ObservationIgnored var typingPanicRunLoopSource: CFRunLoopSource?
    @ObservationIgnored var typingPasteLifecycleObservers: [NSObjectProtocol] = []
    @ObservationIgnored nonisolated let typingStateLock = NSLock()
    @ObservationIgnored nonisolated(unsafe) var typingRuntimeState = TypingPasteRuntimeState()
    nonisolated let typingQueue = DispatchQueue(label: "com.deck.typingPaste.queue", qos: .userInitiated)
    nonisolated let typingInterKeyDelay: TimeInterval = 0.0025
    nonisolated static let typingPasteSyntheticEventMarker: Int64 = 0x4445_434B_5459_5045
    nonisolated static let typingPasteShortcutSuppressInterval: TimeInterval = 0.8
    nonisolated static let maxDirectTypingPasteCharacters = 5_000

    // MARK: - Hotkey Settings Cache

    /// Reading `UserDefaults` in a hot callback (global keyDown) is noticeably expensive.
    /// Key settings are cached so each keypress avoids JSON decoding and disk sync.
    var cachedTypingPasteEnabled: Bool = DeckUserDefaults.typingPasteEnabled
    var cachedTypingPasteShortcut: KeyboardShortcut = DeckUserDefaults.typingPasteShortcut
    /// Queue "paste in order" / link-card paste shortcut; empty means disabled. The panel and the capsule show this one.
    private(set) var cachedQueuePasteShortcut: KeyboardShortcut = DeckUserDefaults.queuePasteShortcut
    private var userDefaultsObserver: NSObjectProtocol?

    private init() {
        refreshCachedHotkeySettings()
        observeUserDefaultsChanges()
        observeTypingPasteLifecycle()
        setupGlobalHotkey()
    }

    private func observeUserDefaultsChanges() {
        // Keep cache in sync without doing reads on every keyDown.
        userDefaultsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: UserDefaults.standard,
            queue: nil
        ) { [weak self] _ in
            // didChangeNotification is synchronous; defer one tick to avoid re-entrant
            // read/write on the same DeckUserDefaults property wrapper storage.
            DispatchQueue.main.async { [weak self] in
                self?.refreshCachedHotkeySettings()
            }
        }
    }

    private func refreshCachedHotkeySettings() {
        cachedTypingPasteEnabled = readTypingPasteEnabledFromUserDefaults()
        cachedTypingPasteShortcut = readTypingPasteShortcutFromUserDefaults()
        cachedQueuePasteShortcut = DeckUserDefaults.queuePasteShortcut
        if eventTap != nil {
            reconcileKeyDownTapForCurrentShortcut()
        }
    }

    private func readTypingPasteEnabledFromUserDefaults() -> Bool {
        let key = PrefKey.typingPasteEnabled.rawValue
        if UserDefaults.standard.object(forKey: key) == nil {
            return true
        }
        return UserDefaults.standard.bool(forKey: key)
    }

    private func readTypingPasteShortcutFromUserDefaults() -> KeyboardShortcut {
        let key = PrefKey.typingPasteShortcut.rawValue
        guard let data = UserDefaults.standard.data(forKey: key),
              let shortcut = try? JSONDecoder().decode(KeyboardShortcut.self, from: data),
              !shortcut.isEmpty else {
            return .defaultTypingPaste
        }
        return shortcut
    }

    // MARK: - Queue Management

    func toggleQueueMode() {
        isQueueMode.toggle()
        if !isQueueMode {
            cancelAutoExitIfNeeded()
            clearQueue()
            PasteQueueHUDController.shared.hide()
        } else if !queue.isEmpty {
            cancelAutoExitIfNeeded()
            PasteQueueHUDController.shared.show()
        }
        log.info("Paste queue mode: \(isQueueMode ? "ON" : "OFF")")
    }

    /// Called when every queued item has been pasted, to leave queue mode automatically.
    private func autoExitQueueMode() {
        cancelAutoExitIfNeeded()
        isQueueMode = false
        clearQueue()
        PasteQueueHUDController.shared.hide()
        log.info("Paste queue exhausted, auto-exiting queue mode")
    }

    private func cancelAutoExitIfNeeded() {
        autoExitWorkItem?.cancel()
        autoExitWorkItem = nil
    }

    private func scheduleAutoExitIfNeeded() {
        cancelAutoExitIfNeeded()
        let workItem = DispatchWorkItem { [weak self] in
            guard let self else { return }
            guard self.isQueueMode, self.currentIndex >= self.queue.count else { return }
            self.autoExitQueueMode()
        }
        autoExitWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: workItem)
    }

    func addToQueue(_ item: ClipboardItem) {
        guard isQueueMode else { return }
        cancelAutoExitIfNeeded()
        if !queue.contains(where: { $0.uniqueId == item.uniqueId }) {
            queue.append(item)
            log.debug("Added to queue: \(item.searchText.prefix(30))... (total: \(queue.count))")
            PasteQueueHUDController.shared.show()
        }
    }

    func removeFromQueue(_ item: ClipboardItem) {
        let removedIndices = queue.enumerated().compactMap { index, element in
            element.uniqueId == item.uniqueId ? index : nil
        }
        guard !removedIndices.isEmpty else {
            return
        }
        queue.removeAll { $0.uniqueId == item.uniqueId }
        // When items before the current index are removed, shift the index so no item is skipped.
        let removedBeforeCount = removedIndices.filter { $0 < currentIndex }.count
        if removedBeforeCount > 0 {
            currentIndex = max(0, currentIndex - removedBeforeCount)
        }
        if currentIndex > queue.count {
            currentIndex = queue.count
        }
        PasteQueueHUDController.shared.update()
    }

    func clearQueue() {
        cancelAutoExitIfNeeded()
        queue.removeAll()
        currentIndex = 0
        PasteQueueHUDController.shared.hide()
    }

    func isInQueue(_ item: ClipboardItem) -> Bool {
        queue.contains { $0.uniqueId == item.uniqueId }
    }

    func queuePosition(of item: ClipboardItem) -> Int? {
        queue.firstIndex { $0.uniqueId == item.uniqueId }
    }

    // MARK: - Sequential Paste

    /// Get next item in queue and advance index
    func dequeueNext() -> ClipboardItem? {
        guard !queue.isEmpty else { return nil }
        guard currentIndex < queue.count else { return nil }

        let item = queue[currentIndex]
        currentIndex += 1

        return item
    }

    func pasteNext() {
        guard let item = dequeueNext() else {
            // Queue is empty; leave queue mode.
            autoExitQueueMode()
            return
        }

        ClipboardService.shared.paste(item, asPlainText: false)

        // Simulate Cmd+V from a separate event source so it does not clash with the user's keys.
        simulatePaste()

        if item.isTemporary && item.tagId != DeckTag.importantTagId {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
                self?.removeFromQueue(item)
            }
        }

        PasteQueueHUDController.shared.update()

        // If this was the last item, schedule a delayed auto-exit.
        if currentIndex >= queue.count {
            scheduleAutoExitIfNeeded()
        }
    }

    var hasNext: Bool {
        !queue.isEmpty && currentIndex < queue.count
    }

    var remainingCount: Int {
        max(0, queue.count - currentIndex)
    }

    private func simulatePaste() {
        #if DEBUG
        // An isolated run does not type into the person's apps.
        if MemOptIsolation.isActive { return }
        #endif

        guard AXIsProcessTrusted() else {
            runAppleScriptPaste()
            return
        }

        // Use a separate event source so events do not clash with user input.
        // privateState keeps the events from mixing with the user's key state.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
            let source = CGEventSource(stateID: .privateState)
            source?.localEventsSuppressionInterval = 0.0

            guard let source else {
                self.runAppleScriptPaste()
                return
            }

            guard let keyDown = CGEvent(keyboardEventSource: source, virtualKey: 0x09, keyDown: true),
                  let keyUp = CGEvent(keyboardEventSource: source, virtualKey: 0x09, keyDown: false) else {
                self.runAppleScriptPaste()
                return
            }

            keyDown.flags = .maskCommand
            keyUp.flags = .maskCommand

            keyDown.post(tap: .cghidEventTap)

            // Delay keyUp slightly so the target app handles the keystroke correctly.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) {
                keyUp.post(tap: .cghidEventTap)
            }
        }
    }

    private func runAppleScriptPaste() {
        let script = "tell application \"System Events\" to keystroke \"v\" using command down"
        var error: NSDictionary?
        if let appleScript = NSAppleScript(source: script) {
            _ = appleScript.executeAndReturnError(&error)
        }
        if let error {
            log.warn("AppleScript paste failed: \(error)")
        }
    }
}
