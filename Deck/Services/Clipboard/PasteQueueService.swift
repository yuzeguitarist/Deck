// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Carbon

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

    private struct TypingPasteRuntimeState {
        var activeSessionID: UUID?
        var suppressShortcutStartUntil: TimeInterval = 0
    }

    private(set) var queue: [ClipboardItem] = []
    private(set) var isQueueMode: Bool = false
    private(set) var isTypingPasteActive: Bool = false
    private var currentIndex: Int = 0
    private var autoExitWorkItem: DispatchWorkItem?

    // Uses a CGEvent tap instead of an NSEvent monitor, which is more reliable.
    // A low-frequency flagsChanged tap stays resident; a keyDown tap is attached only when a Deck shortcut might match,
    // so ordinary typing does not wake Deck on every keyDown.
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var keyDownEventTap: CFMachPort?
    private var keyDownRunLoopSource: CFRunLoopSource?
    private var keyDownTapAutoRemoveWorkItem: DispatchWorkItem?
    private var fallbackMonitor: Any?
    @ObservationIgnored private var typingPanicEventTap: CFMachPort?
    @ObservationIgnored private var typingPanicRunLoopSource: CFRunLoopSource?
    @ObservationIgnored private var typingPasteLifecycleObservers: [NSObjectProtocol] = []
    @ObservationIgnored private nonisolated let typingStateLock = NSLock()
    @ObservationIgnored private nonisolated(unsafe) var typingRuntimeState = TypingPasteRuntimeState()
    private nonisolated let typingQueue = DispatchQueue(label: "com.deck.typingPaste.queue", qos: .userInitiated)
    private nonisolated let typingInterKeyDelay: TimeInterval = 0.0025
    private nonisolated static let typingPasteSyntheticEventMarker: Int64 = 0x4445_434B_5459_5045
    private nonisolated static let typingPasteShortcutSuppressInterval: TimeInterval = 0.8
    private nonisolated static let maxDirectTypingPasteCharacters = 5_000

    // MARK: - Hotkey Settings Cache

    /// Reading `UserDefaults` in a hot callback (global keyDown) is noticeably expensive.
    /// Key settings are cached so each keypress avoids JSON decoding and disk sync.
    private var cachedTypingPasteEnabled: Bool = DeckUserDefaults.typingPasteEnabled
    private var cachedTypingPasteShortcut: KeyboardShortcut = DeckUserDefaults.typingPasteShortcut
    /// Queue "paste in order" / link-card paste shortcut; empty means disabled.
    private var cachedQueuePasteShortcut: KeyboardShortcut = DeckUserDefaults.queuePasteShortcut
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

    private func observeTypingPasteLifecycle() {
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        let workspaceNotifications: [(Notification.Name, TypingPasteStopReason)] = [
            (NSWorkspace.sessionDidResignActiveNotification, .sessionInactive),
            (NSWorkspace.screensDidSleepNotification, .screenLocked),
            (NSWorkspace.willSleepNotification, .systemSleep)
        ]

        for (name, reason) in workspaceNotifications {
            let token = workspaceCenter.addObserver(
                forName: name,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                _ = self?.cancelTypingPasteIfActive(reason: reason)
            }
            typingPasteLifecycleObservers.append(token)
        }

        let appTerminateToken = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            _ = self?.cancelTypingPasteIfActive(reason: .appTerminating)
        }
        typingPasteLifecycleObservers.append(appTerminateToken)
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

    // MARK: - Typing Paste Stop-Loss

    @discardableResult
    nonisolated func cancelTypingPasteIfActive(reason: TypingPasteStopReason) -> Bool {
        let didCancel = withTypingRuntimeState { state -> Bool in
            guard state.activeSessionID != nil else { return false }
            state.activeSessionID = nil
            state.suppressShortcutStartUntil = ProcessInfo.processInfo.systemUptime
                + Self.typingPasteShortcutSuppressInterval
            return true
        }

        guard didCancel else { return false }
        log.info("Typing paste cancelled: \(reason.rawValue)")

        Task { @MainActor [weak self] in
            self?.syncTypingPasteStopLossUI()
        }
        return true
    }

    nonisolated func isTypingPasteActiveSnapshot() -> Bool {
        withTypingRuntimeState { state in
            state.activeSessionID != nil
        }
    }

    private nonisolated func withTypingRuntimeState<T>(
        _ body: (inout TypingPasteRuntimeState) -> T
    ) -> T {
        typingStateLock.lock()
        defer { typingStateLock.unlock() }
        return body(&typingRuntimeState)
    }

    private func beginTypingPasteSession(totalCharacters: Int) -> UUID {
        let sessionID = UUID()
        withTypingRuntimeState { state in
            state.activeSessionID = sessionID
        }

        isTypingPasteActive = true
        installTypingPanicEventTapIfNeeded()
        log.info("Typing paste started: \(totalCharacters) characters")
        return sessionID
    }

    private nonisolated func finishTypingPasteSessionIfCurrent(_ sessionID: UUID) {
        let didFinish = withTypingRuntimeState { state -> Bool in
            guard state.activeSessionID == sessionID else { return false }
            state.activeSessionID = nil
            return true
        }

        guard didFinish else { return }
        Task { @MainActor [weak self] in
            self?.syncTypingPasteStopLossUI()
            log.info("Typing paste finished")
        }
    }

    private nonisolated func isTypingPasteSessionCurrent(_ sessionID: UUID) -> Bool {
        withTypingRuntimeState { state in
            state.activeSessionID == sessionID
        }
    }

    private nonisolated func shouldSuppressTypingPasteShortcutStart() -> Bool {
        withTypingRuntimeState { state in
            ProcessInfo.processInfo.systemUptime < state.suppressShortcutStartUntil
        }
    }

    private nonisolated func suppressTypingPasteShortcutStartBriefly() {
        withTypingRuntimeState { state in
            state.suppressShortcutStartUntil = ProcessInfo.processInfo.systemUptime
                + Self.typingPasteShortcutSuppressInterval
        }
    }

    @MainActor
    private func syncTypingPasteStopLossUI() {
        let stillActive = isTypingPasteActiveSnapshot()
        isTypingPasteActive = stillActive
        if stillActive {
            installTypingPanicEventTapIfNeeded()
        } else {
            removeTypingPanicEventTap()
        }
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

    // MARK: - Global Hotkey for Queue Paste (CGEvent Tap)

    private func setupGlobalHotkey() {
        // A CGEvent tap is more reliable than NSEvent.addGlobalMonitorForEvents and works in more apps.
        // Only flagsChanged stays resident; specific shortcuts are handled by a temporary keyDown tap.
        let eventMask: CGEventMask = (1 << CGEventType.flagsChanged.rawValue)

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: eventMask,
            callback: { proxy, type, event, refcon in
                return PasteQueueService.handleEventTapCallback(proxy: proxy, type: type, event: event, refcon: refcon)
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            log.warn("Failed to create CGEvent flagsChanged tap; Deck paste queue and typing paste shortcuts are disabled")
            setupFallbackMonitor()
            return
        }

        eventTap = tap
        runLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)

        if let source = runLoopSource {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
            CGEvent.tapEnable(tap: tap, enable: true)
            log.info("CGEvent flagsChanged tap installed for Deck shortcuts")
            reconcileKeyDownTapForCurrentShortcut()
        }
    }

    private func removeEventTap() {
        removeKeyDownTap(force: true)
        removeTypingPanicEventTap()

        if let monitor = fallbackMonitor {
            NSEvent.removeMonitor(monitor)
            fallbackMonitor = nil
        }
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            CFRunLoopSourceInvalidate(source)
        }
        eventTap = nil
        runLoopSource = nil
    }

    private static func handleEventTapCallback(
        proxy: CGEventTapProxy,
        type: CGEventType,
        event: CGEvent,
        refcon: UnsafeMutableRawPointer?
    ) -> Unmanaged<CGEvent>? {
        guard let refcon = refcon else {
            return Unmanaged.passUnretained(event)
        }

        let service = Unmanaged<PasteQueueService>.fromOpaque(refcon).takeUnretainedValue()

        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = service.eventTap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            if let tap = service.keyDownEventTap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }

        if type == .flagsChanged {
            service.handleFlagsChanged(event: event)
            return Unmanaged.passUnretained(event)
        }

        guard type == .keyDown else {
            return Unmanaged.passUnretained(event)
        }

        if Self.isSyntheticTypingPasteEvent(event) {
            return Unmanaged.passUnretained(event)
        }

        // While a shortcut is being recorded, yield all global hotkeys so the old shortcut cannot trigger real actions.
        if HotKeyManager.shared.isHotKeyHandlingSuspended {
            return Unmanaged.passUnretained(event)
        }

        let keyCode = UInt16(event.getIntegerValueField(.keyboardEventKeycode))

        // Fast path: most keyDown events are unrelated to Deck.
        // Only these matter:
        // 1) Queue / link-card paste shortcut (default Cmd+Shift+V; customizable or disabled)
        // 2) Custom Typing Paste shortcut
        let typingShortcut = service.cachedTypingPasteShortcut
        let queueShortcut = service.cachedQueuePasteShortcut
        let matchesQueueKey = !queueShortcut.isEmpty && keyCode == queueShortcut.keyCode
        if !matchesQueueKey && (!service.cachedTypingPasteEnabled || keyCode != typingShortcut.keyCode) {
            return Unmanaged.passUnretained(event)
        }

        let flags = event.flags

        if service.cachedTypingPasteEnabled,
           keyCode == typingShortcut.keyCode,
           matchesShortcut(typingShortcut, keyCode: keyCode, modifiers: modifierFlags(from: flags)) {
            if service.isTypingPasteActiveSnapshot() {
                _ = service.cancelTypingPasteIfActive(reason: .repeatedShortcut)
                return nil
            }
            if service.shouldSuppressTypingPasteShortcutStart() {
                return nil
            }
            // Without Accessibility permission, do not consume the event, so default behavior in other apps is unaffected.
            guard service.canConsumeTypingPasteShortcut() else {
                return Unmanaged.passUnretained(event)
            }
            DispatchQueue.main.async {
                service.handleTypingPasteShortcut()
            }
            return nil
        }

        if matchesQueueKey,
           matchesShortcut(queueShortcut, keyCode: keyCode, modifiers: modifierFlags(from: flags)) {
            if service.isQueueMode {
                if !service.queue.isEmpty {
                    DispatchQueue.main.async {
                        service.pasteNext()
                    }
            // Returning nil consumes the event so other apps do not handle it.
                    return nil
                }
                return Unmanaged.passUnretained(event)
            }

            if LinkCardPasteService.shared.canHandlePasteShortcut() {
                DispatchQueue.main.async {
                    LinkCardPasteService.shared.handlePasteShortcut()
                }
                return nil
            }
        }

        return Unmanaged.passUnretained(event)
    }

    private func handleFlagsChanged(event: CGEvent) {
        let modifiers = Self.modifierFlags(from: event.flags)
        if shouldArmKeyDownTap(for: modifiers) {
            installKeyDownTapIfNeeded()
            if !requiresPersistentKeyDownTapForTypingPaste {
                scheduleKeyDownTapAutoRemoval()
            }
        } else {
            removeKeyDownTap()
        }
    }

    private var requiresPersistentKeyDownTapForTypingPaste: Bool {
        guard cachedTypingPasteEnabled,
              !cachedTypingPasteShortcut.isEmpty else {
            return requiresPersistentKeyDownTapForQueuePaste
        }
        let typingModifiers = cachedTypingPasteShortcut.modifiers.intersection([.command, .option, .control, .shift])
        return typingModifiers.isEmpty || requiresPersistentKeyDownTapForQueuePaste
    }

    /// A queue-paste shortcut with no modifier (e.g. F5, a function key) cannot arm a tap from a modifier press, so the tap must stay resident.
    private var requiresPersistentKeyDownTapForQueuePaste: Bool {
        let queueShortcut = cachedQueuePasteShortcut
        guard !queueShortcut.isEmpty else { return false }
        return queueShortcut.modifiers.intersection([.command, .option, .control, .shift]).isEmpty
    }

    private func shouldArmKeyDownTap(for modifiers: NSEvent.ModifierFlags) -> Bool {
        if requiresPersistentKeyDownTapForTypingPaste {
            return true
        }

        let filtered = modifiers.intersection([.command, .option, .control, .shift])

        // Arm on the queue-paste chord itself so state changes between modifier-down and
        // key-down cannot make Deck miss a valid paste-queue or link-card shortcut.
        let queueShortcut = cachedQueuePasteShortcut
        let queueModifiers = queueShortcut.modifiers.intersection([.command, .option, .control, .shift])
        if !queueShortcut.isEmpty, !queueModifiers.isEmpty, queueModifiers.isSubset(of: filtered) {
            return true
        }

        let typingShortcut = cachedTypingPasteShortcut
        let typingModifiers = typingShortcut.modifiers.intersection([.command, .option, .control, .shift])
        if cachedTypingPasteEnabled,
           !typingShortcut.isEmpty,
           !typingModifiers.isEmpty,
           typingModifiers.isSubset(of: filtered) {
            return true
        }

        return false
    }

    private func reconcileKeyDownTapForCurrentShortcut() {
        guard eventTap != nil else { return }

        if requiresPersistentKeyDownTapForTypingPaste {
            installKeyDownTapIfNeeded()
            keyDownTapAutoRemoveWorkItem?.cancel()
            keyDownTapAutoRemoveWorkItem = nil
            return
        }

        let modifiers = Self.modifierFlags(from: CGEventSource.flagsState(.combinedSessionState))
        if shouldArmKeyDownTap(for: modifiers) {
            installKeyDownTapIfNeeded()
            scheduleKeyDownTapAutoRemoval()
        } else {
            removeKeyDownTap(force: true)
        }
    }

    private func installKeyDownTapIfNeeded() {
        guard keyDownEventTap == nil else { return }

        let eventMask: CGEventMask = (1 << CGEventType.keyDown.rawValue)
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: eventMask,
            callback: { proxy, type, event, refcon in
                return PasteQueueService.handleEventTapCallback(proxy: proxy, type: type, event: event, refcon: refcon)
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            log.warn("Failed to create temporary keyDown tap for Deck shortcuts")
            return
        }

        keyDownEventTap = tap
        keyDownRunLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        if let source = keyDownRunLoopSource {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
            CGEvent.tapEnable(tap: tap, enable: true)
        }
    }

    private func scheduleKeyDownTapAutoRemoval() {
        guard !requiresPersistentKeyDownTapForTypingPaste else {
            return
        }

        keyDownTapAutoRemoveWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let modifiers = Self.modifierFlags(from: CGEventSource.flagsState(.combinedSessionState))
            if self.shouldArmKeyDownTap(for: modifiers) {
                self.scheduleKeyDownTapAutoRemoval()
            } else {
                self.removeKeyDownTap()
            }
        }
        keyDownTapAutoRemoveWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 8.0, execute: workItem)
    }

    private func removeKeyDownTap(force: Bool = false) {
        guard force || !requiresPersistentKeyDownTapForTypingPaste else { return }

        keyDownTapAutoRemoveWorkItem?.cancel()
        keyDownTapAutoRemoveWorkItem = nil

        if let tap = keyDownEventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let source = keyDownRunLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            CFRunLoopSourceInvalidate(source)
        }
        keyDownEventTap = nil
        keyDownRunLoopSource = nil
    }

    private func installTypingPanicEventTapIfNeeded() {
        guard typingPanicEventTap == nil else { return }
        guard AXIsProcessTrusted() else { return }

        let eventMask =
            (1 << CGEventType.keyDown.rawValue) |
            (1 << CGEventType.leftMouseDown.rawValue) |
            (1 << CGEventType.rightMouseDown.rawValue) |
            (1 << CGEventType.otherMouseDown.rawValue) |
            (1 << CGEventType.scrollWheel.rawValue)

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: CGEventMask(eventMask),
            callback: { proxy, type, event, refcon in
                return PasteQueueService.handleTypingPanicEventTapCallback(
                    proxy: proxy,
                    type: type,
                    event: event,
                    refcon: refcon
                )
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            log.warn("Failed to create typing paste panic event tap")
            return
        }

        typingPanicEventTap = tap
        typingPanicRunLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        if let source = typingPanicRunLoopSource {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
            CGEvent.tapEnable(tap: tap, enable: true)
        }
    }

    private func removeTypingPanicEventTap() {
        if let tap = typingPanicEventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let source = typingPanicRunLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            CFRunLoopSourceInvalidate(source)
        }
        typingPanicEventTap = nil
        typingPanicRunLoopSource = nil
    }

    private static func handleTypingPanicEventTapCallback(
        proxy: CGEventTapProxy,
        type: CGEventType,
        event: CGEvent,
        refcon: UnsafeMutableRawPointer?
    ) -> Unmanaged<CGEvent>? {
        guard let refcon = refcon else {
            return Unmanaged.passUnretained(event)
        }

        let service = Unmanaged<PasteQueueService>.fromOpaque(refcon).takeUnretainedValue()

        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = service.typingPanicEventTap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }

        return service.handleTypingPanicEvent(type: type, event: event)
    }

    private func handleTypingPanicEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        guard isTypingPasteActiveSnapshot() else {
            return Unmanaged.passUnretained(event)
        }

        if Self.isSyntheticTypingPasteEvent(event) {
            return Unmanaged.passUnretained(event)
        }

        switch type {
        case .keyDown:
            let decision = typingPasteKeyDownStopDecision(event: event)
            _ = cancelTypingPasteIfActive(reason: decision.reason)
            return decision.consume ? nil : Unmanaged.passUnretained(event)
        case .flagsChanged:
            // Do not treat modifier releases as panic input: the user is usually
            // just releasing the shortcut that started typing paste.
            return Unmanaged.passUnretained(event)
        case .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel:
            _ = cancelTypingPasteIfActive(reason: .userInput)
            return Unmanaged.passUnretained(event)
        default:
            return Unmanaged.passUnretained(event)
        }
    }

    private func typingPasteKeyDownStopDecision(event: CGEvent) -> (reason: TypingPasteStopReason, consume: Bool) {
        let keyCode = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
        let flags = event.flags

        if keyCode == UInt16(kVK_Escape) {
            return (.escapeKey, true)
        }

        if (flags.contains(.maskControl) || flags.contains(.maskCommand)),
           (keyCode == UInt16(kVK_ANSI_C) || keyCode == UInt16(kVK_ANSI_X)) {
            return (.interruptShortcut, true)
        }

        if flags.contains(.maskCommand),
           keyCode == UInt16(kVK_ANSI_Period) {
            return (.interruptShortcut, true)
        }

        if cachedTypingPasteEnabled,
           Self.matchesShortcut(
               cachedTypingPasteShortcut,
               keyCode: keyCode,
               modifiers: Self.modifierFlags(from: flags)
           ) {
            return (.repeatedShortcut, true)
        }

        return (.userInput, false)
    }

    private static func modifierFlags(from flags: CGEventFlags) -> NSEvent.ModifierFlags {
        var result: NSEvent.ModifierFlags = []
        if flags.contains(.maskCommand) { result.insert(.command) }
        if flags.contains(.maskAlternate) { result.insert(.option) }
        if flags.contains(.maskControl) { result.insert(.control) }
        if flags.contains(.maskShift) { result.insert(.shift) }
        return result
    }

    private static func matchesShortcut(
        _ shortcut: KeyboardShortcut,
        keyCode: UInt16,
        modifiers: NSEvent.ModifierFlags
    ) -> Bool {
        guard !shortcut.isEmpty else { return false }
        let filtered = modifiers.intersection([.command, .option, .control, .shift])
        return shortcut.keyCode == keyCode && shortcut.modifiers == filtered
    }

    private func setupFallbackMonitor() {
        // A global monitor can only observe, not intercept; running the action would make both the frontmost app and Deck respond.
        guard fallbackMonitor == nil else { return }
        log.warn("Global monitor fallback stays observe-only; Deck will not execute paste queue or typing paste actions in this mode")
    }

    @MainActor
    private func handleGlobalKeyEvent(keyCode: UInt16, flags: NSEvent.ModifierFlags) {
        if HotKeyManager.shared.isHotKeyHandlingSuspended {
            return
        }

        let typingShortcut = cachedTypingPasteShortcut

        if Self.matchesShortcut(typingShortcut, keyCode: keyCode, modifiers: flags) {
            if isTypingPasteActiveSnapshot() {
                _ = cancelTypingPasteIfActive(reason: .repeatedShortcut)
                return
            }
            if shouldSuppressTypingPasteShortcutStart() {
                return
            }
            guard cachedTypingPasteEnabled else { return }
            guard AXIsProcessTrusted() else { return }
            DispatchQueue.main.async { [weak self] in
                self?.handleTypingPasteShortcut()
            }
            return
        }

        if !cachedQueuePasteShortcut.isEmpty,
           Self.matchesShortcut(cachedQueuePasteShortcut, keyCode: keyCode, modifiers: flags) {
            if isQueueMode && !queue.isEmpty {
                pasteNext()
            } else if LinkCardPasteService.shared.canHandlePasteShortcut() {
                LinkCardPasteService.shared.handlePasteShortcut()
            }
        }
    }

    private func simulatePaste() {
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

    private func handleTypingPasteShortcut() {
        guard cachedTypingPasteEnabled else { return }
        if isTypingPasteActiveSnapshot() {
            _ = cancelTypingPasteIfActive(reason: .repeatedShortcut)
            return
        }
        if shouldSuppressTypingPasteShortcutStart() {
            return
        }
        guard let text = typingPasteText(from: NSPasteboard.general), !text.isEmpty else {
            log.info("Typing paste skipped: no string content on pasteboard")
            return
        }
        let normalized = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        guard normalized.count <= Self.maxDirectTypingPasteCharacters else {
            log.warn("Typing paste blocked by safety limit: \(normalized.count) characters")
            NSSound.beep()
            suppressTypingPasteShortcutStartBriefly()
            return
        }

        guard !Self.isLoginSessionLocked() else {
            suppressTypingPasteShortcutStartBriefly()
            return
        }

        let sessionID = beginTypingPasteSession(totalCharacters: normalized.count)
        typeTextByKeystrokes(normalized, sessionID: sessionID)
    }

    private func canConsumeTypingPasteShortcut() -> Bool {
        guard cachedTypingPasteEnabled else { return false }
        guard AXIsProcessTrusted() else { return false }
        guard !isTypingPasteActiveSnapshot() else { return true }
        guard !shouldSuppressTypingPasteShortcutStart() else { return false }
        guard let text = typingPasteText(from: NSPasteboard.general), !text.isEmpty else {
            return false
        }
        return true
    }

    private func typingPasteText(from pasteboard: NSPasteboard) -> String? {
        guard !ClipboardService.pasteboardHasUniversalClipboardMarker(pasteboard) else { return nil }

        if let string = pasteboard.string(forType: .string), !string.isEmpty {
            return string
        }

        if let data = pasteboard.data(forType: .rtf),
           let attr = try? NSAttributedString(
               data: data,
               options: [.documentType: NSAttributedString.DocumentType.rtf],
               documentAttributes: nil
           ) {
            return attr.string
        }

        if let data = pasteboard.data(forType: .rtfd),
           let attr = try? NSAttributedString(
               data: data,
               options: [.documentType: NSAttributedString.DocumentType.rtfd],
               documentAttributes: nil
           ) {
            return attr.string
        }

        if let data = pasteboard.data(forType: .html),
           let attr = try? NSAttributedString(
               data: data,
               options: [.documentType: NSAttributedString.DocumentType.html],
               documentAttributes: nil
           ) {
            return attr.string
        }

        return nil
    }

    private nonisolated func typeTextByKeystrokes(_ text: String, sessionID: UUID) {
        typingQueue.async { [weak self] in
            guard let self else { return }
            let source = CGEventSource(stateID: .privateState)
            source?.localEventsSuppressionInterval = 0.0

            guard let source else {
                log.warn("Typing paste failed: unable to create CGEventSource")
                return
            }

            for character in text {
                guard self.isTypingPasteSessionCurrent(sessionID) else {
                    return
                }
                if Self.isLoginSessionLocked() {
                    _ = self.cancelTypingPasteIfActive(reason: .screenLocked)
                    return
                }
                if character == "\n" {
                    self.postShiftReturn(source: source)
                } else {
                    self.postUnicodeKey(String(character), source: source)
                }
                if self.typingInterKeyDelay > 0 {
                    Thread.sleep(forTimeInterval: self.typingInterKeyDelay)
                }
            }

            self.finishTypingPasteSessionIfCurrent(sessionID)
        }
    }

    private nonisolated func postShiftReturn(source: CGEventSource) {
        guard let keyDown = CGEvent(keyboardEventSource: source, virtualKey: 0x24, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: 0x24, keyDown: false) else {
            log.warn("Typing paste failed: unable to create Shift+Return event")
            return
        }

        keyDown.flags = .maskShift
        keyUp.flags = .maskShift
        Self.markSyntheticTypingPasteEvent(keyDown)
        Self.markSyntheticTypingPasteEvent(keyUp)

        keyDown.post(tap: .cghidEventTap)
        keyUp.post(tap: .cghidEventTap)
    }

    private nonisolated func postUnicodeKey(_ string: String, source: CGEventSource) {
        guard let keyDown = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false) else {
            log.warn("Typing paste failed: unable to create CGEvent")
            return
        }

        let utf16 = Array(string.utf16)
        utf16.withUnsafeBufferPointer { buffer in
            guard let baseAddress = buffer.baseAddress else { return }
            keyDown.keyboardSetUnicodeString(stringLength: buffer.count, unicodeString: baseAddress)
            keyUp.keyboardSetUnicodeString(stringLength: buffer.count, unicodeString: baseAddress)
        }
        Self.markSyntheticTypingPasteEvent(keyDown)
        Self.markSyntheticTypingPasteEvent(keyUp)

        keyDown.post(tap: .cghidEventTap)
        keyUp.post(tap: .cghidEventTap)
    }

    private nonisolated static func markSyntheticTypingPasteEvent(_ event: CGEvent) {
        event.setIntegerValueField(.eventSourceUserData, value: typingPasteSyntheticEventMarker)
    }

    private nonisolated static func isSyntheticTypingPasteEvent(_ event: CGEvent) -> Bool {
        if event.getIntegerValueField(.eventSourceUserData) == typingPasteSyntheticEventMarker {
            return true
        }

        let sourcePID = pid_t(event.getIntegerValueField(.eventSourceUnixProcessID))
        return sourcePID == ProcessInfo.processInfo.processIdentifier
    }

    private nonisolated static func isLoginSessionLocked() -> Bool {
        guard let rawSession = CGSessionCopyCurrentDictionary() as? [String: Any] else {
            return false
        }
        return rawSession["CGSSessionScreenIsLocked"] as? Bool == true
    }
}
