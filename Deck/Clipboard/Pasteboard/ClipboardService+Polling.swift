// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Carbon
import CoreGraphics

extension ClipboardService {
    func startListening() {
        stopListening()
        guard !isPaused else { return }

        isSystemAsleep = false
        privatePasteboardRestartAttempts = 0

        // On every restart of listening, return to the minimum interval so fallback detection is fast.
        pollInterval = effectivePollBounds().min

        installPrivatePasteboardLifecycleObservers()
        // XPC is an acceleration path. A successful connection does not imply
        // notifications work, and delivery can stop without an error callback.
        armFallbackPollingAndCopyMonitor()
        startPrivatePasteboardEventBridgeIfPossible()
    }

    @MainActor
    func setPasteStackCollecting(
        _ active: Bool,
        onCapture: ((PasteStackCaptureEvent) -> Void)?,
        onPrivateSkip: (() -> Void)? = nil
    ) {
        if active {
            let currentPasteboardCount = pasteboard.changeCount
            onPasteStackCapture = onCapture
            onPasteStackPrivateSkip = onPrivateSkip
            // Reject any pre-existing clipboard generation (e.g. Mimestream under 30s watchdog) so
            // an empty Paste Stack never ingests a stale item copied before it opened.
            pasteStackMinChangeCount = currentPasteboardCount
            cachedPollBounds = nil
            if isPaused {
                // Sync before starting so anything copied while paused prior to Paste Stack is never ingested.
                changeCount = currentPasteboardCount
                startPausedPasteStackPollingIfNeeded()
            } else {
                stopPausedPasteStackPolling()
                armFallbackPollingAndCopyMonitor()
                adjustPollInterval(success: true)
            }
        } else {
            onPasteStackCapture = nil
            onPasteStackPrivateSkip = nil
            pasteStackMinChangeCount = nil
            stopPausedPasteStackPolling()
            cachedPollBounds = nil
            if isPaused {
                // Keep changeCount aligned so ephemeral items copied while paused are never saved on resume.
                changeCount = pasteboard.changeCount
            } else {
                adjustPollInterval(success: true)
            }
        }
    }

    @MainActor
    func startPausedPasteStackPollingIfNeeded() {
        guard isPaused, isPasteStackCollecting, !isSystemAsleep, !isHandedOver else { return }
        guard pausedPasteStackPollTimer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: pollQueue)
        let interval = pasteStackCollectPollInterval
        timer.schedule(deadline: .now() + interval, repeating: interval, leeway: timerLeeway(for: interval))
        timer.setEventHandler(handler: Self.makePausedPasteStackPollHandler(for: self))
        timer.resume()
        pausedPasteStackPollTimer = timer
    }

    @MainActor
    func stopPausedPasteStackPolling() {
        guard let timer = pausedPasteStackPollTimer else { return }
        pausedPasteStackPollTimer = nil
        timer.setEventHandler(handler: Self.makeEmptyPollEventHandler())
        timer.cancel()
    }

    private nonisolated static func makePausedPasteStackPollHandler(for service: ClipboardService) -> @Sendable () -> Void {
        { [weak service] in
            Task { @MainActor [weak service] in
                guard let service else { return }
                await service.handlePausedPasteStackPollFired()
            }
        }
    }

    @MainActor
    private func handlePausedPasteStackPollFired() async {
        guard pausedPasteStackPollTimer != nil,
              isPaused,
              isPasteStackCollecting,
              !isSystemAsleep,
              !isHandedOver,
              universalClipboardFetch?.state != .underWay else {
            return
        }
        await checkForChanges()
    }

    @MainActor
    func armFallbackPollingAndCopyMonitor() {
        guard !isPaused, !isSystemAsleep, !isHandedOver else { return }
        if pollTimer == nil {
            let bounds = effectivePollBounds()
            pollInterval = isPasteStackCollecting ? pasteStackCollectPollInterval : bounds.min
            let timer = DispatchSource.makeTimerSource(queue: pollQueue)
            let leeway = timerLeeway(for: pollInterval)
            timer.schedule(deadline: .now(), repeating: pollInterval, leeway: leeway)
            timer.setEventHandler(handler: Self.makePollEventHandler(for: self))
            timer.resume()
            pollTimer = timer
        }
        if copyMonitor == nil {
            installCopyMonitor()
        }
    }

    @MainActor
    func disarmFallbackPollingAndCopyMonitor() {
        if let timer = pollTimer {
            pollTimer = nil
            timer.setEventHandler(handler: Self.makeEmptyPollEventHandler())
            timer.cancel()
        }
        if let monitor = copyMonitor {
            NSEvent.removeMonitor(monitor)
            copyMonitor = nil
        }
        disarmCopyKeyMonitor()
        copyIntentProbeTask?.cancel()
        copyIntentProbeTask = nil
    }

    /// `DispatchSource` invokes its event handler on `deck.clipboard.poll`.
    /// In Swift 6 with the target's default MainActor isolation enabled, a closure
    /// literal created directly inside `startListening()` is treated as actor-isolated
    /// and the runtime asserts when libdispatch calls it on the poll queue.
    /// Create the handler from a `nonisolated` factory so the lightweight timer
    /// callback itself is queue-neutral; it immediately hops to MainActor before
    /// touching pasteboard/UI state.
    private nonisolated static func makePollEventHandler(for service: ClipboardService) -> @Sendable () -> Void {
        { [weak service] in
            Task { @MainActor [weak service] in
                guard let service else { return }
                await service.handlePollTimerFired()
            }
        }
    }

    private nonisolated static func makeEmptyPollEventHandler() -> @Sendable () -> Void {
        {}
    }

    nonisolated static func removeSmartLineBreaksOffMain(_ text: String) async -> String {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                let value = SmartTextService.shared.removeSmartLineBreaks(from: text)
                continuation.resume(returning: value)
            }
        }
    }
    
    func stopListening() {
        disarmFallbackPollingAndCopyMonitor()
        privatePasteboardEventDebounceTask?.cancel()
        privatePasteboardEventDebounceTask = nil
        privatePasteboardEventDebounceWorkItem?.cancel()
        privatePasteboardEventDebounceWorkItem = nil
        privatePasteboardRestartTask?.cancel()
        privatePasteboardRestartTask = nil
        privatePasteboardEventBridge?.stop()
        privatePasteboardEventBridge = nil
        privatePasteboardEventMode = .disabled
        isSystemAsleep = false
        privatePasteboardLastEventUptime = nil
        privatePasteboardMissedHealthChecks = 0
        privatePasteboardProbeFallbackChanges = 0
        privatePasteboardValidatedAtUptime = nil
        universalClipboardReadQuarantine = nil
        unpopulatedPasteboardChangeCount = nil
        removePrivatePasteboardLifecycleObservers()

        // Stop any in-flight steganography decode work to avoid background CPU usage when recording is paused/stopped.
        stegoDecodeTask?.cancel()
        stegoDecodeTask = nil
    }

    /// Opportunistic, zero-background-wakeup check invoked on user-driven edges (e.g. opening the panel).
    @MainActor
    func reconcileOnUserInteractionIfNeeded() {
        guard !isPaused, !isHandedOver, !isSystemAsleep, universalClipboardFetch?.state != .underWay else { return }
        guard pasteboard.changeCount != changeCount else { return }
        Task { @MainActor [weak self] in
            await self?.handlePollTimerFired()
        }
    }

    @MainActor
    private func handlePollTimerFired() async {
        guard universalClipboardFetch?.state != .underWay else { return }
        guard pollTimer != nil, !isSystemAsleep, !isPaused, !isHandedOver else { return }
        // Fast Paste Stack polling intentionally races XPC delivery to catch mouse-driven excluded copies;
        // do not penalize the XPC watchdog for changes caught by this temporary fast timer.
        if isPasteStackCollecting {
            await checkForChanges()
            return
        }
        // The watchdog only needs its own pasteboard sample while event delivery is active.
        guard privatePasteboardEventMode == .eventDriven else {
            await checkForChanges()
            return
        }

        let changedBeforeCheck = !isPaused && pasteboard.changeCount != changeCount
        let hasUniversalClipboardMarker = changedBeforeCheck &&
            Self.pasteboardHasUniversalClipboardMarker(pasteboard)
        var shouldDisablePrivateBridgeAfterFallback = false

        if changedBeforeCheck, !hasUniversalClipboardMarker {
            let now = ProcessInfo.processInfo.systemUptime
            let hasRecentPrivateEvent = privatePasteboardLastEventUptime.map {
                now - $0 <= privatePasteboardRecentEventTolerance
            } ?? false

            if !hasRecentPrivateEvent {
                privatePasteboardEventBridge?.refreshPboardSubscription(
                    withReason: "watchdog caught a missed change"
                )

                if pasteboard.name == .general, DeckPrivatePasteboardEventBridge.generalPasteboardShouldExcludeFromHistory() {
                    await log.debug(
                        "Private pasteboard event watchdog saw an unobserved change, " +
                        "but the current pasteboard generation is excluded from system history; " +
                        "processing via fallback poll without counting it against pboard delivery"
                    )
                } else {
                    privatePasteboardMissedHealthChecks += 1
                    await log.warn(
                        "Private pasteboard event watchdog caught a missed change " +
                        "(\(privatePasteboardMissedHealthChecks)/\(privatePasteboardMaxMissedHealthChecks)); " +
                        "processing via fallback poll and requesting pboard resubscribe / get-counts / refresh-cache"
                    )

                    if privatePasteboardMissedHealthChecks >= privatePasteboardMaxMissedHealthChecks {
                        shouldDisablePrivateBridgeAfterFallback = true
                    }
                }
            }
        } else if !changedBeforeCheck,
                  privatePasteboardMissedHealthChecks > 0 {
            await log.info(
                "Private pasteboard event watchdog health check is clean; " +
                "resetting missed counter from \(privatePasteboardMissedHealthChecks)"
            )
            privatePasteboardMissedHealthChecks = 0
        }

        await checkForChanges()

        if shouldDisablePrivateBridgeAfterFallback {
            disablePrivatePasteboardEvents(
                reason: "watchdog observed repeated pasteboard changes without private events after fallback poll + resubscribe",
                allowRestart: true
            )
        }
    }

    // MARK: - Polling (CPU/Energy)

    /// Gives the system a reasonable leeway so timers can coalesce (fewer wakeups).
    func timerLeeway(for interval: TimeInterval) -> DispatchTimeInterval {
        // 25% margin, min 50ms, max 500ms.
        let ms = max(50, min(500, Int(interval * 1000 * 0.25)))
        return .milliseconds(ms)
    }

    /// Rough time since the user's last input (keyboard/mouse).
    private func secondsSinceUserInteraction() -> TimeInterval {
        let keyIdle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown)
        let mouseIdle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .leftMouseDown)
        return min(keyIdle, mouseIdle)
    }

    /// Computes poll bounds from Low Power Mode, thermal state, and user idleness.
    /// Note: Cmd+C/X triggers fast detection; polling is only a fallback.
    func effectivePollBounds() -> (min: TimeInterval, max: TimeInterval) {
        // This method is called on every poll tick; keep it cheap.
        let now = ProcessInfo.processInfo.systemUptime
        if let cached = cachedPollBounds, now - cachedPollBoundsTimestamp < pollBoundsCacheTTL {
            return cached
        }

        var effectiveMin = minInterval
        var effectiveMax = maxInterval

        if isLowPowerModeEnabled {
            // Low Power Mode: stay less aggressive even on success; failure backoff may go higher.
            effectiveMin = min(effectiveMin * 2.0, 2.0)
            effectiveMax = max(effectiveMax * 4.0, 8.0)
        }

        let thermal = ProcessInfo.processInfo.thermalState
        if thermal == .serious || thermal == .critical {
            // High thermal state: relax polling further to avoid continued heating.
            effectiveMin = max(effectiveMin, 1.0)
            effectiveMax = max(effectiveMax, thermalMaxInterval)
        }

        if secondsSinceUserInteraction() > idleSecondsThreshold {
            effectiveMax = max(effectiveMax, idleMaxInterval)
        }

        if effectiveMin > effectiveMax {
            effectiveMin = effectiveMax
        }

        let bounds = (effectiveMin, effectiveMax)
        cachedPollBounds = bounds
        cachedPollBoundsTimestamp = now
        return bounds
    }
    
    func adjustPollInterval(success: Bool) {
        guard !isSystemAsleep, let timer = pollTimer else { return }

        let bounds = effectivePollBounds()

        let oldInterval = pollInterval
        let newInterval: TimeInterval = {
            if isPasteStackCollecting {
                return pasteStackCollectPollInterval
            }
            if privatePasteboardEventMode == .eventDriven {
                return min(bounds.max, currentPrivatePasteboardHealthInterval)
            }
            if success {
                return bounds.min
            }
            return min(pollInterval * 1.5, bounds.max)
        }()

        // Skip re-scheduling when nothing changed (scheduling itself has a cost).
        guard abs(newInterval - oldInterval) > 0.01 else { return }
        pollInterval = newInterval

        let leeway = timerLeeway(for: newInterval)
        Self.asyncSchedulePollTimer(timer, on: pollQueue, interval: newInterval, leeway: leeway)
    }

    nonisolated static func asyncSchedulePollTimer(
        _ timer: DispatchSourceTimer,
        on queue: DispatchQueue,
        interval: TimeInterval,
        leeway: DispatchTimeInterval
    ) {
        queue.async {
            timer.schedule(deadline: .now() + interval, repeating: interval, leeway: leeway)
        }
    }
    
    private func installCopyMonitor() {
        // Low-wakeup copy detection:
        // keep a cheap flagsChanged monitor alive, then arm keyDown only while
        // Command is held. The pasteboard poller still catches mouse-menu and
        // programmatic copies as the fallback path.
        copyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            let isCommandKey = event.keyCode == UInt16(kVK_Command) || event.keyCode == UInt16(kVK_RightCommand)
            guard isCommandKey else { return }

            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            DispatchQueue.main.async { [weak self] in
                self?.handleCommandModifierChanged(flags: flags)
            }
        }

        if Self.isCommandCurrentlyDown() {
            handleCommandModifierChanged(flags: [.command])
        }
    }

    private func handleCommandModifierChanged(flags: NSEvent.ModifierFlags) {
        guard pollTimer != nil, !isPaused, !isHandedOver, !isSystemAsleep else { return }
        if flags.contains(.command) {
            armCopyKeyMonitorWhileCommandIsDown()
            scheduleCopyIntentProbe(intervalsNanoseconds: Self.commandModifierProbeIntervalsNanoseconds)
        } else {
            disarmCopyKeyMonitor()
        }
    }

    private func armCopyKeyMonitorWhileCommandIsDown() {
        if copyKeyMonitor == nil {
            copyKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
                let keyCode = event.keyCode
                guard keyCode == UInt16(kVK_ANSI_C) || keyCode == UInt16(kVK_ANSI_X) else { return }

                let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
                guard flags.contains(.command) else { return }

                Task { @MainActor [weak self] in
                    self?.handleCopyMonitorEvent(keyCode: keyCode, flags: flags)
                }
            }
        }

        scheduleCopyKeyMonitorAutoDisarm()
    }

    private func scheduleCopyKeyMonitorAutoDisarm() {
        copyKeyMonitorAutoDisarmTask?.cancel()
        copyKeyMonitorAutoDisarmTask = Task { @MainActor [weak self] in
            // Safety net for missed flagsChanged releases. If Command is still down,
            // keep the key monitor armed so unusually long Cmd+... chords still work.
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard let self, !Task.isCancelled else { return }
            if Self.isCommandCurrentlyDown() {
                self.scheduleCopyKeyMonitorAutoDisarm()
            } else {
                self.disarmCopyKeyMonitor()
            }
        }
    }

    private static func isCommandCurrentlyDown() -> Bool {
        CGEventSource.flagsState(.combinedSessionState).contains(.maskCommand)
    }

    private func disarmCopyKeyMonitor() {
        if let monitor = copyKeyMonitor {
            NSEvent.removeMonitor(monitor)
            copyKeyMonitor = nil
        }
        copyKeyMonitorAutoDisarmTask?.cancel()
        copyKeyMonitorAutoDisarmTask = nil
    }

    @MainActor
    private func handleCopyMonitorEvent(keyCode: UInt16, flags: NSEvent.ModifierFlags) {
        let isCopyKey = keyCode == UInt16(kVK_ANSI_C)
        let isCutKey = keyCode == UInt16(kVK_ANSI_X)
        if (isCopyKey || isCutKey) && flags.contains(.command) {
            scheduleCopyIntentProbe(intervalsNanoseconds: Self.copyShortcutProbeIntervalsNanoseconds)
        }
    }

    @MainActor
    private func scheduleCopyIntentProbe(intervalsNanoseconds: [UInt64]) {
        // Under rapid key presses (repeats), avoid creating many Tasks: keep only the last short probe window.
        copyIntentProbeTask?.cancel()
        guard !intervalsNanoseconds.isEmpty else { return }

        copyIntentProbeTask = Task { @MainActor [weak self] in
            guard let self else { return }
            for interval in intervalsNanoseconds {
                try? await Task.sleep(nanoseconds: interval)
                guard !Task.isCancelled else { return }
                await self.checkForChangesIfPasteboardChanged()
            }
        }
    }

    @MainActor
    func checkForChangesIfPasteboardChanged() async {
        guard universalClipboardFetch?.state != .underWay else { return }
        guard (!isPaused || isPasteStackCollecting), pasteboard.changeCount != changeCount else {
            clearUniversalClipboardReadQuarantineIfStale()
            return
        }
        if shouldDeferUniversalClipboardCapture(changeCount: pasteboard.changeCount) {
            adjustPollInterval(success: true)
            return
        }
        await checkForChanges()
    }
}
