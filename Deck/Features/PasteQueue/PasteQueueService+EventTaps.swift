// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

extension PasteQueueService {
    var needsGlobalEventTap: Bool {
        (cachedTypingPasteEnabled && !cachedTypingPasteShortcut.isEmpty)
            || !cachedQueuePasteShortcut.isEmpty
    }

    func setupGlobalHotkey() {
        #if DEBUG
        // An isolated run leaves the person's keys alone.
        if MemOptIsolation.isActive { return }
        #endif
        guard needsGlobalEventTap else {
            removeEventTap()
            return
        }
        guard eventTap == nil else {
            reconcileKeyDownTapForCurrentShortcut()
            return
        }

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

    func removeEventTap() {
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

    static func handleEventTapCallback(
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
           typingShortcut.matches(keyCode: keyCode, modifiers: modifierFlags(from: flags)) {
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
           queueShortcut.matches(keyCode: keyCode, modifiers: modifierFlags(from: flags)) {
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

    func reconcileKeyDownTapForCurrentShortcut() {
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

    func observeKeyDownTapPermissionRecovery() {
        guard keyDownTapRecoveryObserver == nil else { return }
        keyDownTapRecoveryObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self,
                  eventTap != nil,
                  keyDownEventTap == nil,
                  requiresPersistentKeyDownTapForTypingPaste else {
                return
            }
            installKeyDownTapIfNeeded()
        }
    }

    // macOS has no public Input Monitoring change notification. A bare shortcut has no modifier press that can
    // rearm the tap, so retry briefly while the one system prompt can still be awaiting an answer.
    private func scheduleKeyDownTapPermissionRecovery(attemptsRemaining: Int = 30) {
        guard attemptsRemaining > 0 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self,
                  eventTap != nil,
                  keyDownEventTap == nil,
                  requiresPersistentKeyDownTapForTypingPaste else {
                return
            }
            switch InputMonitoringPermission.authorizationStatus {
            case .unknown:
                installKeyDownTapIfNeeded()
                if keyDownEventTap == nil {
                    scheduleKeyDownTapPermissionRecovery(attemptsRemaining: attemptsRemaining - 1)
                }
            case .granted, .denied:
                installKeyDownTapIfNeeded()
            }
        }
    }

    private func installKeyDownTapIfNeeded() {
        guard keyDownEventTap == nil else { return }

        // Permission answers can keep their old value in this process after a permission changes.
        // Trying the tap on every chord is the authoritative check and makes a manual grant work without relaunching.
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
            let failureAction = inputMonitoringPermissionPolicy.keyDownTapCreationFailed(
                accessibilityGranted: AXIsProcessTrusted(),
                authorizationStatus: InputMonitoringPermission.authorizationStatus
            )
            switch failureAction {
            case .none:
                break
            case .requestAccess:
                log.info("Requesting Input Monitoring permission for Deck shortcuts")
                DispatchQueue.main.async {
                    _ = InputMonitoringPermission.requestAccess()
                }
                scheduleKeyDownTapPermissionRecovery()
            case .offerSettings:
                log.warn("Input Monitoring permission was denied; queue-paste and typing-paste shortcuts cannot intercept keys")
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        InputMonitoringPermission.ask()
                    }
                }
            }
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

    static func modifierFlags(from flags: CGEventFlags) -> NSEvent.ModifierFlags {
        var result: NSEvent.ModifierFlags = []
        if flags.contains(.maskCommand) { result.insert(.command) }
        if flags.contains(.maskAlternate) { result.insert(.option) }
        if flags.contains(.maskControl) { result.insert(.control) }
        if flags.contains(.maskShift) { result.insert(.shift) }
        return result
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

        if typingShortcut.matches(keyCode: keyCode, modifiers: flags) {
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

        if cachedQueuePasteShortcut.matches(keyCode: keyCode, modifiers: flags) {
            if isQueueMode && !queue.isEmpty {
                pasteNext()
            } else if LinkCardPasteService.shared.canHandlePasteShortcut() {
                LinkCardPasteService.shared.handlePasteShortcut()
            }
        }
    }
}
