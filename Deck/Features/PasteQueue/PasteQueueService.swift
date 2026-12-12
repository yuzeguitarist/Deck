// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

@Observable
final class PasteQueueService: @unchecked Sendable {
    static let shared = PasteQueueService()
    private(set) static weak var existing: PasteQueueService?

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
        case focusChanged
    }

    struct TypingPasteRuntimeState {
        var activeSessionID: UUID?
        var targetAppPID: pid_t?
        var suppressShortcutStartUntil: TimeInterval = 0
    }

    private(set) var queue: [ClipboardItem] = []
    private(set) var isQueueMode: Bool = false
    var isTypingPasteActive: Bool = false
    private var currentIndex: Int = 0
    private var autoExitWorkItem: DispatchWorkItem?
    @ObservationIgnored private var isPasteDeliveryInFlight = false
    @ObservationIgnored private var pendingPasteNextCount = 0

    // Uses a CGEvent tap instead of an NSEvent monitor, which is more reliable.
    // A low-frequency flagsChanged tap stays resident; a keyDown tap is attached only when a Deck shortcut might match,
    // so ordinary typing does not wake Deck on every keyDown.
    var eventTap: CFMachPort?
    var runLoopSource: CFRunLoopSource?
    var keyDownEventTap: CFMachPort?
    var keyDownRunLoopSource: CFRunLoopSource?
    var keyDownTapAutoRemoveWorkItem: DispatchWorkItem?
    var fallbackMonitor: Any?
    @ObservationIgnored var inputMonitoringPermissionPolicy = InputMonitoringPermissionPolicy()
    @ObservationIgnored var keyDownTapRecoveryObserver: NSObjectProtocol?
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
    @ObservationIgnored private var lastTypingPasteShortcutData: Data?
    @ObservationIgnored private var lastQueuePasteShortcutData: Data?
    @ObservationIgnored private var hasSyncedHotkeyDefaults = false
    private var userDefaultsObserver: NSObjectProtocol?

    private init() {
        Self.existing = self
        refreshCachedHotkeySettings()
        observeUserDefaultsChanges()
        observeKeyDownTapPermissionRecovery()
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
        let newTypingEnabled = readTypingPasteEnabledFromUserDefaults()
        let newTypingData = UserDefaults.standard.data(forKey: PrefKey.typingPasteShortcut.rawValue)
        let newQueueData = UserDefaults.standard.data(forKey: PrefKey.queuePasteShortcut.rawValue)

        // Skip JSON decoding and event-tap reconciliation when unrelated UserDefaults keys change.
        if hasSyncedHotkeyDefaults,
           newTypingEnabled == cachedTypingPasteEnabled,
           newTypingData == lastTypingPasteShortcutData,
           newQueueData == lastQueuePasteShortcutData {
            return
        }

        hasSyncedHotkeyDefaults = true
        lastTypingPasteShortcutData = newTypingData
        lastQueuePasteShortcutData = newQueueData

        cachedTypingPasteEnabled = newTypingEnabled
        cachedTypingPasteShortcut = decodeTypingPasteShortcut(from: newTypingData)
        cachedQueuePasteShortcut = DeckUserDefaults.queuePasteShortcut
        if needsGlobalEventTap {
            if eventTap == nil {
                setupGlobalHotkey()
            } else {
                reconcileKeyDownTapForCurrentShortcut()
            }
        } else {
            removeEventTap()
        }
    }

    private func readTypingPasteEnabledFromUserDefaults() -> Bool {
        let key = PrefKey.typingPasteEnabled.rawValue
        if UserDefaults.standard.object(forKey: key) == nil {
            return true
        }
        return UserDefaults.standard.bool(forKey: key)
    }

    private func decodeTypingPasteShortcut(from data: Data?) -> KeyboardShortcut {
        guard let data,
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
            log.debug("Added item to paste queue (total: \(queue.count))")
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

    private var pasteDeliveryGeneration: UInt64 = 0

    func clearQueue() {
        cancelAutoExitIfNeeded()
        pasteDeliveryGeneration &+= 1
        isPasteDeliveryInFlight = false
        pendingPasteNextCount = 0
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
        // Serialize rapid queue pastes so the next pasteboard write never races an in-flight Cmd+V (CL-09).
        if isPasteDeliveryInFlight {
            pendingPasteNextCount += 1
            return
        }
        guard !queue.isEmpty, currentIndex < queue.count else {
            // Queue is empty; leave queue mode.
            autoExitQueueMode()
            return
        }

        let item = queue[currentIndex]
        guard ClipboardService.shared.paste(item, asPlainText: false) else {
            pendingPasteNextCount = 0
            NSSound.beep()
            return
        }
        currentIndex += 1
        isPasteDeliveryInFlight = true
        let generation = pasteDeliveryGeneration

        // Simulate Cmd+V from a separate event source so it does not clash with the user's keys.
        simulatePaste(generation: generation) { [weak self] in
            guard let self, self.pasteDeliveryGeneration == generation else { return }
            self.isPasteDeliveryInFlight = false
            if self.pendingPasteNextCount > 0, self.isQueueMode {
                self.pendingPasteNextCount -= 1
                self.pasteNext()
            }
        }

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

    private func simulatePaste(generation: UInt64, completion: @escaping @MainActor () -> Void) {
        #if DEBUG
        // An isolated run does not type into the person's apps.
        if MemOptIsolation.isActive {
            completion()
            return
        }
        #endif

        guard AXIsProcessTrusted() else {
            guard pasteDeliveryGeneration == generation else { return }
            runAppleScriptPaste()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                guard let self, self.pasteDeliveryGeneration == generation else { return }
                completion()
            }
            return
        }

        // Use a separate event source so events do not clash with user input.
        // privateState keeps the events from mixing with the user's key state.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
            guard let self, self.pasteDeliveryGeneration == generation else { return }
            let source = CGEventSource(stateID: .privateState)
            source?.localEventsSuppressionInterval = 0.0

            guard let source else {
                self.runAppleScriptPaste()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                    guard let self, self.pasteDeliveryGeneration == generation else { return }
                    completion()
                }
                return
            }

            guard let keyDown = CGEvent(keyboardEventSource: source, virtualKey: 0x09, keyDown: true),
                  let keyUp = CGEvent(keyboardEventSource: source, virtualKey: 0x09, keyDown: false) else {
                self.runAppleScriptPaste()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                    guard let self, self.pasteDeliveryGeneration == generation else { return }
                    completion()
                }
                return
            }

            keyDown.flags = .maskCommand
            keyUp.flags = .maskCommand

            keyDown.post(tap: .cghidEventTap)

            // Delay keyUp slightly so the target app handles the keystroke correctly, then wait
            // briefly before releasing the pasteboard for the next queued item.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { [weak self] in
                keyUp.post(tap: .cghidEventTap)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) { [weak self] in
                    guard let self, self.pasteDeliveryGeneration == generation else { return }
                    completion()
                }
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
