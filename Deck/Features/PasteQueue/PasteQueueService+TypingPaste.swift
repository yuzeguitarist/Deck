// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Carbon

extension PasteQueueService {
    func observeTypingPasteLifecycle() {
        guard typingPasteLifecycleObservers.isEmpty else { return }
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

        let appActivateToken = workspaceCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let self,
                  let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else {
                return
            }
            let expectedPID = self.withTypingRuntimeState { $0.activeSessionID != nil ? $0.targetAppPID : nil }
            if let expectedPID, app.processIdentifier != expectedPID {
                _ = self.cancelTypingPasteIfActive(reason: .focusChanged)
            }
        }
        typingPasteLifecycleObservers.append(appActivateToken)

        let appTerminateToken = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            _ = self?.cancelTypingPasteIfActive(reason: .appTerminating)
        }
        typingPasteLifecycleObservers.append(appTerminateToken)
    }

    func removeTypingPasteLifecycleObservers() {
        guard !typingPasteLifecycleObservers.isEmpty else { return }
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        for token in typingPasteLifecycleObservers {
            workspaceCenter.removeObserver(token)
            NotificationCenter.default.removeObserver(token)
        }
        typingPasteLifecycleObservers.removeAll()
    }

    // MARK: - Typing Paste Stop-Loss

    @discardableResult
    nonisolated func cancelTypingPasteIfActive(reason: TypingPasteStopReason) -> Bool {
        let didCancel = withTypingRuntimeState { state -> Bool in
            guard state.activeSessionID != nil else { return false }
            state.activeSessionID = nil
            state.targetAppPID = nil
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

    private func beginTypingPasteSession(totalCharacters: Int, targetAppPID: pid_t) -> UUID {
        let sessionID = UUID()
        withTypingRuntimeState { state in
            state.activeSessionID = sessionID
            state.targetAppPID = targetAppPID
        }

        isTypingPasteActive = true
        observeTypingPasteLifecycle()
        installTypingPanicEventTapIfNeeded()
        log.info("Typing paste started: \(totalCharacters) characters")
        return sessionID
    }

    private nonisolated func finishTypingPasteSessionIfCurrent(_ sessionID: UUID) {
        let didFinish = withTypingRuntimeState { state -> Bool in
            guard state.activeSessionID == sessionID else { return false }
            state.activeSessionID = nil
            state.targetAppPID = nil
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

    nonisolated func shouldSuppressTypingPasteShortcutStart() -> Bool {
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
            observeTypingPasteLifecycle()
            installTypingPanicEventTapIfNeeded()
        } else {
            removeTypingPanicEventTap()
            removeTypingPasteLifecycleObservers()
        }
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

    func removeTypingPanicEventTap() {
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
           cachedTypingPasteShortcut.matches(keyCode: keyCode, modifiers: Self.modifierFlags(from: flags)) {
            return (.repeatedShortcut, true)
        }

        return (.userInput, false)
    }

    func handleTypingPasteShortcut() {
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

        guard let targetPID = NSWorkspace.shared.frontmostApplication?.processIdentifier,
              targetPID != ProcessInfo.processInfo.processIdentifier else {
            suppressTypingPasteShortcutStartBriefly()
            return
        }

        let sessionID = beginTypingPasteSession(totalCharacters: normalized.count, targetAppPID: targetPID)
        typeTextByKeystrokes(normalized, sessionID: sessionID)
    }

    func canConsumeTypingPasteShortcut() -> Bool {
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
            // Always tear down the typing session and panic event tap even on early exit (CL-15).
            defer { self.finishTypingPasteSessionIfCurrent(sessionID) }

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

    nonisolated static func isSyntheticTypingPasteEvent(_ event: CGEvent) -> Bool {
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
