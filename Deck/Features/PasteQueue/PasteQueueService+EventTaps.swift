// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

extension PasteQueueService {
    var needsGlobalEventTap: Bool {
        (cachedTypingPasteEnabled && !cachedTypingPasteShortcut.isEmpty)
            || !cachedQueuePasteShortcut.isEmpty
            || isPasteStackInterceptingCommandV
            || consumedPhysicalPasteKey != nil
    }

    func setupGlobalHotkey(allowPermissionPrompt: Bool = false) {
        #if DEBUG
        // An isolated run leaves the person's keys alone.
        if MemOptIsolation.isActive { return }
        #endif
        guard needsGlobalEventTap else {
            removeEventTap()
            return
        }
        if let existingTap = eventTap {
            if !CGEvent.tapIsEnabled(tap: existingTap) {
                CGEvent.tapEnable(tap: existingTap, enable: true)
            }
            if CGEvent.tapIsEnabled(tap: existingTap) {
                reconcileKeyDownTapForCurrentShortcut(allowPermissionPrompt: allowPermissionPrompt)
                return
            }
            // WindowServer kept the existing tap disabled (e.g. created before permissions were granted);
            // tear down the dead port and recreate it cleanly.
            removeEventTap()
        }
        if modifierMonitor == nil {
            modifierMonitor = ModifierMonitor { [weak self] event in self?.handleMonitoredModifier(event) }
        }

        // A CGEvent tap is more reliable than NSEvent.addGlobalMonitorForEvents and works in more apps.
        // Only flagsChanged stays resident; specific shortcuts are handled by a temporary keyDown tap.
        let eventMask: CGEventMask = (1 << CGEventType.flagsChanged.rawValue)

        guard InputMonitoringPermission.mayAllowTap(.listenOnly), let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: eventMask,
            callback: { proxy, type, event, refcon in
                return PasteQueueService.handleEventTapCallback(proxy: proxy, type: type, event: event, refcon: refcon)
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            if !hasLoggedEventTapCreationFailure {
                hasLoggedEventTapCreationFailure = true
                log.warn("Failed to create CGEvent flagsChanged tap; a monitor hears the modifiers of Deck shortcuts")
            }
            armWithoutEventTap(allowPermissionPrompt: allowPermissionPrompt)
            return
        }

        eventTap = tap
        runLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)

        if let source = runLoopSource {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
            CGEvent.tapEnable(tap: tap, enable: true)
            guard CGEvent.tapIsEnabled(tap: tap) else {
                // On macOS 27, a listenOnly flagsChanged tap can be returned by tapCreate yet remain disabled
                // while permissions are missing. Do not keep a zombie enabled=false port that blocks recovery.
                if !hasLoggedEventTapCreationFailure {
                    hasLoggedEventTapCreationFailure = true
                    log.warn("CGEvent flagsChanged tap remained disabled after enable; a monitor hears the modifiers of Deck shortcuts")
                }
                removeFlagsTap()
                armWithoutEventTap(allowPermissionPrompt: allowPermissionPrompt)
                return
            }
            hasLoggedEventTapCreationFailure = false
            log.info("CGEvent flagsChanged tap installed for Deck shortcuts")
            reconcileKeyDownTapForCurrentShortcut(allowPermissionPrompt: allowPermissionPrompt)
        } else {
            removeEventTap()
        }
    }

    /// The key-down tap can work without Input Monitoring. A person who starts to use it learns at once when it does not.
    private func armWithoutEventTap(allowPermissionPrompt: Bool) {
        if allowPermissionPrompt {
            installKeyDownTapIfNeeded()
            guard keyDownEventTap != nil else { return }
        }
        reconcileKeyDownTapForCurrentShortcut(allowPermissionPrompt: allowPermissionPrompt)
    }

    private func handleMonitoredModifier(_ event: CGEvent) {
        guard eventTap == nil || modifierMonitor?.isTapSilent == true, !Self.isSynthetic(event) else { return }
        handleFlagsChanged(event: event)
    }

    private static func isSynthetic(_ event: CGEvent) -> Bool {
        DeckSyntheticKeyboardEvent.isFromDeck(event) || isSyntheticTypingPasteEvent(event)
    }

    func removeEventTap() {
        cancelKeyDownTapPermissionRecovery()
        removeKeyDownTap(force: true)
        removeTypingPanicEventTap()
        lastObservedPhysicalModifiers = []

        modifierMonitor?.stop()
        modifierMonitor = nil
        removeFlagsTap()
    }

    private func removeFlagsTap() {
        let tap = eventTap
        let source = runLoopSource
        eventTap = nil
        runLoopSource = nil

        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let source {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            CFRunLoopSourceInvalidate(source)
        }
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

        if type == .flagsChanged { service.modifierMonitor?.heardFromTap(event) }
        if isSynthetic(event) {
            return Unmanaged.passUnretained(event)
        }

        if type == .flagsChanged {
            service.handleFlagsChanged(event: event)
            return Unmanaged.passUnretained(event)
        }

        // Ignore AppleScript fallback keyDown/keyUp events before updating physical-key repeat
        // suppression so synthetic V releases cannot clear a held Cmd+V.
        if service.appleScriptPasteInFlightCount > 0 {
            return Unmanaged.passUnretained(event)
        }

        if type == .keyUp {
            if let consumed = service.consumedPhysicalPasteKey {
                let keyCode = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
                if keyCode == consumed.keyCode {
                    service.consumedPhysicalPasteKey = nil
                    DispatchQueue.main.async { [weak service] in
                        service?.reconcileGlobalEventTap()
                    }
                }
            }
            return Unmanaged.passUnretained(event)
        }

        guard type == .keyDown else {
            return Unmanaged.passUnretained(event)
        }

        // While a shortcut is being recorded, yield all global hotkeys so the old shortcut cannot trigger real actions.
        if HotKeyManager.shared.isHotKeyHandlingSuspended {
            return Unmanaged.passUnretained(event)
        }

        let keyCode = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
        let flags = event.flags
        let modifiers = modifierFlags(from: flags)
        let isAutoRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0

        // Suppress key-repeats of a consumed physical paste press even after the final stack item is claimed,
        // until the key or its modifiers are released so a new press after release performs native paste.
        if let consumed = service.consumedPhysicalPasteKey {
            if isAutoRepeat, keyCode == consumed.keyCode, modifiers == consumed.modifiers {
                return nil
            }
            if !isAutoRepeat {
                service.consumedPhysicalPasteKey = nil
            }
        }

        // Fast path: most keyDown events are unrelated to Deck.
        // Only these matter:
        // 1) Active Paste Stack Cmd+V / Opt+Shift+Cmd+V interception
        // 2) Queue / link-card paste shortcut (default Ctrl+Cmd+V or legacy Cmd+Shift+V; customizable or disabled)
        // 3) Custom Typing Paste shortcut
        let vKeyCode = service.cachedVKeyCode
        let matchesPasteStackV = service.isPasteStackInterceptingCommandV && keyCode == vKeyCode
        let typingShortcut = service.cachedTypingPasteShortcut
        let queueShortcut = service.cachedQueuePasteShortcut
        let matchesQueueKey = !queueShortcut.isEmpty && keyCode == queueShortcut.keyCode
        let matchesTypingKey = service.cachedTypingPasteEnabled && keyCode == typingShortcut.keyCode
        if !matchesPasteStackV && !matchesQueueKey && !matchesTypingKey {
            return Unmanaged.passUnretained(event)
        }

        if matchesTypingKey,
           typingShortcut.matches(keyCode: keyCode, modifiers: modifiers),
           service.isTypingPasteActiveSnapshot() {
            _ = service.cancelTypingPasteIfActive(reason: .repeatedShortcut)
            return nil
        }

        if matchesPasteStackV {
            let isNormalPaste = modifiers == .command
            let isPlainTextPaste = modifiers == [.command, .option, .shift]
            if isNormalPaste || isPlainTextPaste {
                if Self.pastePermission == .granted {
                    // Pass through Cmd+V / Opt+Shift+Cmd+V for Deck's own non-editor windows
                    // (including `.nonactivatingPanel` key windows such as DeckPanel/OrbitPanel, plus
                    // Settings, Preview, QRCode, Welcome, UpdatePrompt, alerts/sheets), while still
                    // allowing Paste Stack pastes into Deck AI Chat and Clip Text Editor.
                    let deckKeyWindow: NSWindow? = NSApp.keyWindow ?? (NSApp.isActive ? NSApp.mainWindow : nil)
                    if let deckKeyWindow, Self.shouldPassThroughCommandVForDeckWindow(deckKeyWindow) {
                        return Unmanaged.passUnretained(event)
                    }
                    // Holding Cmd+V past repeat delay must never dump multiple stack items.
                    if isAutoRepeat {
                        return nil
                    }
                    let plainOverride: Bool? = isPlainTextPaste ? true : nil
                    let recipientPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
                    service.consumedPhysicalPasteKey = (keyCode: keyCode, modifiers: modifiers)
                    service.dispatchNextPasteFromEventTap(
                        asPlainTextOverride: plainOverride,
                        triggeredByChordedShortcut: isPlainTextPaste,
                        expectedTargetPID: recipientPID
                    )
                    return nil
                }
            }
        }

        if matchesTypingKey,
           typingShortcut.matches(keyCode: keyCode, modifiers: modifiers) {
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
           queueShortcut.matches(keyCode: keyCode, modifiers: modifiers) {
            guard Self.pastePermission != .limited else { return Unmanaged.passUnretained(event) }
            if service.isQueueMode {
                if service.hasUnclaimedEntriesForPaste {
                    if isAutoRepeat {
                        return nil
                    }
                    let recipientPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
                    service.consumedPhysicalPasteKey = (keyCode: keyCode, modifiers: modifiers)
                    service.dispatchNextPasteFromEventTap(
                        triggeredByChordedShortcut: true,
                        expectedTargetPID: recipientPID
                    )
                    // Returning nil consumes the event so other apps do not handle it.
                    return nil
                }
                return Unmanaged.passUnretained(event)
            }

            if LinkCardPasteService.shared.canHandlePasteShortcut() {
                if isAutoRepeat {
                    return nil
                }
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
        lastObservedPhysicalModifiers = modifiers.intersection([.command, .option, .control, .shift])
        if let consumed = consumedPhysicalPasteKey,
           !consumed.modifiers.isSubset(of: modifiers) {
            consumedPhysicalPasteKey = nil
        }
        if shouldArmKeyDownTap(for: modifiers) {
            installKeyDownTapIfNeeded()
            if keyDownEventTap != nil, !requiresPersistentKeyDownTapForTypingPaste {
                scheduleKeyDownTapAutoRemoval()
            }
        } else {
            removeKeyDownTap()
            if !needsGlobalEventTap {
                DispatchQueue.main.async { [weak self] in
                    self?.reconcileGlobalEventTap()
                }
            }
        }
    }

    var requiresPersistentKeyDownTapForTypingPaste: Bool {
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

        // Keep tap armed until a consumed physical paste key is released so key-repeats cannot slip through.
        if let consumed = consumedPhysicalPasteKey,
           consumed.modifiers.isEmpty || consumed.modifiers.isSubset(of: filtered) {
            return true
        }

        // Arm while Command is held ONLY when Paste Stack is actively open, non-empty, and Cmd+V override is ON.
        if isPasteStackInterceptingCommandV, filtered.contains(.command) {
            return true
        }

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

    private func currentPhysicalModifierFlags() -> NSEvent.ModifierFlags {
        // Use the hardware HID modifier table plus the last real `flagsChanged` snapshot instead of
        // `.combinedSessionState`, which is overwritten when Deck replays synthetic `Cmd+V` events
        // without the chord's extra modifiers (e.g. Shift in `Cmd+Shift+V` or Control in `Ctrl+Cmd+V`).
        let hidModifiers = Self.modifierFlags(from: CGEventSource.flagsState(.hidSystemState))
        return hidModifiers.union(lastObservedPhysicalModifiers)
    }

    func reconcileKeyDownTapForCurrentShortcut(allowPermissionPrompt: Bool = true) {
        guard modifierMonitor != nil else { return }

        if requiresPersistentKeyDownTapForTypingPaste {
            installKeyDownTapIfNeeded(allowPermissionPrompt: allowPermissionPrompt)
            keyDownTapAutoRemoveWorkItem?.cancel()
            keyDownTapAutoRemoveWorkItem = nil
            return
        }

        let modifiers = currentPhysicalModifierFlags()
        if shouldArmKeyDownTap(for: modifiers) {
            installKeyDownTapIfNeeded(allowPermissionPrompt: allowPermissionPrompt)
            if keyDownEventTap != nil {
                scheduleKeyDownTapAutoRemoval()
            }
        } else {
            removeKeyDownTap(force: true)
        }
    }

    func observeKeyDownTapPermissionRecovery() {
        #if DEBUG
        if MemOptIsolation.isActive { return }
        #endif
        guard keyDownTapRecoveryObserver == nil else { return }
        keyDownTapRecoveryObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self, needsGlobalEventTap else { return }
            if let existingTap = eventTap {
                if !CGEvent.tapIsEnabled(tap: existingTap) {
                    setupGlobalHotkey(allowPermissionPrompt: false)
                }
            } else {
                setupGlobalHotkey(allowPermissionPrompt: false)
            }
            MainActor.assumeIsolated { self.retryRefusedKeyDownTap() }
            guard eventTap != nil,
                  keyDownEventTap == nil,
                  requiresPersistentKeyDownTapForTypingPaste else {
                return
            }
            installKeyDownTapIfNeeded(allowPermissionPrompt: false)
        }
    }

    /// Learns that Input Monitoring was allowed without waiting for the next shortcut.
    private func retryRefusedKeyDownTap() {
        guard InputMonitoringPermission.isMissing else { return }
        installKeyDownTapIfNeeded(allowPermissionPrompt: false)
        guard keyDownEventTap != nil else { return }
        reconcileKeyDownTapForCurrentShortcut(allowPermissionPrompt: false)
    }

    // macOS has no public Input Monitoring change notification. Retry silently while the system prompt
    // or System Settings toggle can still be in progress whenever a bare shortcut or disabled flags tap
    // cannot rearm itself from modifier presses.
    private func scheduleKeyDownTapPermissionRecovery(attemptsRemaining: Int = 30) {
        let needsEventTapRecovery = needsGlobalEventTap
            && (eventTap.map { !CGEvent.tapIsEnabled(tap: $0) } ?? true)
        guard attemptsRemaining > 0, requiresPersistentKeyDownTapForTypingPaste || needsEventTapRecovery else {
            cancelKeyDownTapPermissionRecovery()
            return
        }
        cancelKeyDownTapPermissionRecovery()
        let workItem = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.keyDownTapRecoveryWorkItem = nil
            guard self.needsGlobalEventTap else { return }
            if let existingTap = self.eventTap {
                if !CGEvent.tapIsEnabled(tap: existingTap) {
                    self.setupGlobalHotkey(allowPermissionPrompt: false)
                }
            } else {
                self.setupGlobalHotkey(allowPermissionPrompt: false)
            }
            if self.eventTap != nil,
               self.keyDownEventTap == nil,
               self.requiresPersistentKeyDownTapForTypingPaste {
                self.installKeyDownTapIfNeeded(allowPermissionPrompt: false)
            }
            let stillNeedsEventTap = self.eventTap.map { !CGEvent.tapIsEnabled(tap: $0) } ?? true
            let stillNeedsPersistentKeyDownTap = self.requiresPersistentKeyDownTapForTypingPaste
                && self.keyDownEventTap == nil
            if stillNeedsEventTap || stillNeedsPersistentKeyDownTap {
                self.scheduleKeyDownTapPermissionRecovery(attemptsRemaining: attemptsRemaining - 1)
            }
        }
        keyDownTapRecoveryWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: workItem)
    }

    private func cancelKeyDownTapPermissionRecovery() {
        keyDownTapRecoveryWorkItem?.cancel()
        keyDownTapRecoveryWorkItem = nil
    }

    private func installKeyDownTapIfNeeded(allowPermissionPrompt: Bool = true) {
        #if DEBUG
        if MemOptIsolation.isActive { return }
        #endif
        guard keyDownEventTap == nil else { return }

        // Permission answers can keep their old value in this process after a permission changes.
        // Trying the tap on every chord is the authoritative check and makes a manual grant work without relaunching.
        let eventMask: CGEventMask = (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.keyUp.rawValue)
        guard InputMonitoringPermission.mayAllowTap(.defaultTap), let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .tailAppendEventTap,
            options: .defaultTap,
            eventsOfInterest: eventMask,
            callback: { proxy, type, event, refcon in
                return PasteQueueService.handleEventTapCallback(proxy: proxy, type: type, event: event, refcon: refcon)
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            if !hasLoggedKeyDownTapCreationFailure {
                hasLoggedKeyDownTapCreationFailure = true
                log.warn("Failed to create temporary keyDown tap for Deck shortcuts")
            }
            if allowPermissionPrompt {
                handleKeyDownTapCreationFailure()
            }
            return
        }

        keyDownEventTap = tap
        keyDownRunLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        if let source = keyDownRunLoopSource {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
            CGEvent.tapEnable(tap: tap, enable: true)
            guard CGEvent.tapIsEnabled(tap: tap) else {
                removeKeyDownTap(force: true)
                if !hasLoggedKeyDownTapCreationFailure {
                    hasLoggedKeyDownTapCreationFailure = true
                    log.warn("Temporary keyDown tap remained disabled after enable")
                }
                if allowPermissionPrompt {
                    handleKeyDownTapCreationFailure()
                }
                return
            }
            hasLoggedKeyDownTapCreationFailure = false
            InputMonitoringPermission.tapWorks()
            cancelKeyDownTapPermissionRecovery()
        } else {
            removeKeyDownTap(force: true)
        }
    }

    private func handleKeyDownTapCreationFailure() {
        let isInUse = isQueueMode || isCollectingCopies || requiresPersistentKeyDownTapForTypingPaste
        if InputMonitoringPermission.tapFailed(isInUse: isInUse),
           requiresPersistentKeyDownTapForTypingPaste || eventTap == nil {
            scheduleKeyDownTapPermissionRecovery()
        }
    }

    private func scheduleKeyDownTapAutoRemoval() {
        guard !requiresPersistentKeyDownTapForTypingPaste else {
            return
        }

        keyDownTapAutoRemoveWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let modifiers = Self.modifierFlags(from: CGEventSource.flagsState(.hidSystemState))
            if self.shouldArmKeyDownTap(for: modifiers) {
                self.scheduleKeyDownTapAutoRemoval()
            } else {
                self.lastObservedPhysicalModifiers = modifiers.intersection([.command, .option, .control, .shift])
                self.removeKeyDownTap()
            }
        }
        keyDownTapAutoRemoveWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 8.0, execute: workItem)
    }

    private func removeKeyDownTap(force: Bool = false) {
        guard force || !requiresPersistentKeyDownTapForTypingPaste else { return }

        if force {
            cancelKeyDownTapPermissionRecovery()
        }
        keyDownTapAutoRemoveWorkItem?.cancel()
        keyDownTapAutoRemoveWorkItem = nil
        consumedPhysicalPasteKey = nil

        let tap = keyDownEventTap
        let source = keyDownRunLoopSource
        keyDownEventTap = nil
        keyDownRunLoopSource = nil

        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let source {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            CFRunLoopSourceInvalidate(source)
        }
    }

    static func shouldPassThroughCommandVForDeckWindow(_ keyWindow: NSWindow) -> Bool {
        // Sheets and alerts attached to any Deck window always receive native Cmd+V.
        if keyWindow.sheetParent != nil {
            return true
        }
        // Preserve Paste Stack pasting inside Deck's AI Chat composer and Clip Text Editor.
        if keyWindow is AIChatPanel || keyWindow.delegate is TextEditorWindow {
            return false
        }
        // Pass through for DeckPanel (search/browsing), Settings, Preview, QRCode, Welcome, UpdatePrompt, etc.
        return true
    }

    static func modifierFlags(from flags: CGEventFlags) -> NSEvent.ModifierFlags {
        var result: NSEvent.ModifierFlags = []
        if flags.contains(.maskCommand) { result.insert(.command) }
        if flags.contains(.maskAlternate) { result.insert(.option) }
        if flags.contains(.maskControl) { result.insert(.control) }
        if flags.contains(.maskShift) { result.insert(.shift) }
        return result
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
            guard Self.pastePermission == .granted else { return }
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
