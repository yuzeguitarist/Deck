// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Carbon
import CoreGraphics

extension ClipboardService {
    @MainActor
    func recordPrivatePasteboardProbeFallbackChangeIfNeeded(
        currentChangeCount: Int,
        trackedChangeCountBeforeCapture: Int
    ) async {
        guard privatePasteboardEventMode == .probing else { return }

        let now = ProcessInfo.processInfo.systemUptime
        let hasRecentPrivateEvent = privatePasteboardLastEventUptime.map {
            now - $0 <= privatePasteboardRecentEventTolerance
        } ?? false

        if hasRecentPrivateEvent {
            await log.info(
                "Private pasteboard event bridge probe saw fallback capture after a recent pboard event; " +
                "currentChangeCount=\(currentChangeCount), trackedChangeCount=\(trackedChangeCountBeforeCapture), " +
                "waiting for debounce validation"
            )
            return
        }

        privatePasteboardProbeFallbackChanges += 1
        await log.warn(
            "Private pasteboard event bridge probe missed a fallback change " +
            "(\(privatePasteboardProbeFallbackChanges)/\(privatePasteboardMaxProbeFallbackChanges)); " +
            "currentChangeCount=\(currentChangeCount), trackedChangeCount=\(trackedChangeCountBeforeCapture), " +
            "keeping adaptive polling while validating pboard/XPC delivery"
        )

        if privatePasteboardProbeFallbackChanges >= privatePasteboardMaxProbeFallbackChanges {
            disablePrivatePasteboardEvents(
                reason: "probe observed \(privatePasteboardProbeFallbackChanges) pasteboard changes without validating pboard/XPC delivery",
                allowRestart: false
            )
        }
    }

    private static func privatePasteboardEventsDisabledByRuntimeSwitch() -> Bool {
        let environment = ProcessInfo.processInfo.environment
        if environment["DECK_DISABLE_PRIVATE_PASTEBOARD_EVENTS"] == "1" {
            return true
        }
        return UserDefaults.standard.bool(forKey: "DeckPrivatePasteboardEventsDisabled")
    }

    private var privatePasteboardEventModeDescription: String {
        switch privatePasteboardEventMode {
        case .disabled: return "disabled"
        case .probing: return "probing"
        case .eventDriven: return "eventDriven"
        }
    }

    var currentPrivatePasteboardHealthInterval: TimeInterval {
        guard privatePasteboardEventMode == .eventDriven,
              let validatedAt = privatePasteboardValidatedAtUptime else {
            return privatePasteboardHealthInterval
        }

        let elapsed = ProcessInfo.processInfo.systemUptime - validatedAt
        if elapsed < privatePasteboardValidationWarmupDuration {
            return privatePasteboardValidationWarmupInterval
        }
        return privatePasteboardHealthInterval
    }

    @MainActor
    func startPrivatePasteboardEventBridgeIfPossible() {
        guard privatePasteboardEventBridge == nil else { return }
        guard !Self.privatePasteboardEventsDisabledByRuntimeSwitch() else {
            privatePasteboardEventMode = .disabled
            log.info("Private pasteboard event bridge disabled by runtime switch")
            return
        }

        let bridge = DeckPrivatePasteboardEventBridge(
            callbackQueue: DispatchQueue.main,
            pasteboardName: pasteboard.name.rawValue
        )
        log.info(
            "Private pasteboard event bridge bootstrapping; " +
            "currentChangeCount=\(pasteboard.changeCount), trackedChangeCount=\(changeCount), " +
            "pasteboardName=\(pasteboard.name.rawValue)"
        )
        bridge.eventHandler = { [weak self] event in
            MainActor.assumeIsolated {
                self?.handlePrivatePasteboardEvent(event)
            }
        }
        bridge.failureHandler = { [weak self] error in
            MainActor.assumeIsolated {
                self?.handlePrivatePasteboardBridgeFailure(error)
            }
        }

        do {
            try bridge.start()
            privatePasteboardEventBridge = bridge
            privatePasteboardEventMode = .eventDriven
            privatePasteboardRestartAttempts = 0
            privatePasteboardMissedHealthChecks = 0
            privatePasteboardProbeFallbackChanges = 0
            privatePasteboardValidatedAtUptime = ProcessInfo.processInfo.systemUptime
            disarmFallbackPollingAndCopyMonitor()
            log.info(
                "Private pasteboard event bridge active via \(bridge.activeTransportName); " +
                "mode=\(privatePasteboardEventModeDescription), " +
                "currentChangeCount=\(pasteboard.changeCount), trackedChangeCount=\(changeCount); " +
                "zero-wakeup push mode enabled"
            )
            if pasteboard.changeCount != changeCount {
                Task { @MainActor [weak self] in
                    await self?.checkForChangesIfPasteboardChanged()
                }
            }
        } catch {
            privatePasteboardEventMode = .disabled
            privatePasteboardEventBridge = nil
            privatePasteboardProbeFallbackChanges = 0
            privatePasteboardValidatedAtUptime = nil
            if !isSystemOrScreenAsleep {
                armFallbackPollingAndCopyMonitor()
            }
            log.warn(
                "Private pasteboard event bridge unavailable: \(error.localizedDescription); " +
                "mode=\(privatePasteboardEventModeDescription), fallbackPollingInterval=\(pollInterval)s"
            )
        }
    }

    @MainActor
    private func handlePrivatePasteboardEvent(_ event: DeckPrivatePasteboardEvent) {
        guard !isPaused else {
            log.debug("Private pasteboard event ignored because recording is paused")
            return
        }

        let currentPasteboardName = pasteboard.name.rawValue
        let currentChangeCount = pasteboard.changeCount
        let trackedChangeCountAtEvent = changeCount
        let eventAlreadyObservedChange = currentChangeCount != trackedChangeCountAtEvent
        log.debug(
            "Private pasteboard event received; " +
            "transport=\(event.transportName), message=\(event.messageName), " +
            "eventPasteboard=\(event.pasteboardName ?? "<nil>"), currentPasteboard=\(currentPasteboardName), " +
            "currentChangeCount=\(currentChangeCount), trackedChangeCount=\(changeCount), " +
            "mode=\(privatePasteboardEventModeDescription), " +
            "rawClass=\(event.rawEventClassName ?? "<nil>"), bodyClass=\(event.eventBodyClassName ?? "<nil>"), " +
            "raw=\(event.rawEventDescription ?? "<nil>")"
        )

        if let eventPasteboardName = event.pasteboardName,
           !eventPasteboardName.isEmpty,
           eventPasteboardName != currentPasteboardName {
            log.debug(
                "Ignoring private pasteboard event for \(eventPasteboardName); " +
                "current general pasteboard is \(currentPasteboardName), " +
                "currentChangeCount=\(currentChangeCount), trackedChangeCount=\(changeCount)"
            )
            return
        }

        privatePasteboardLastEventUptime = ProcessInfo.processInfo.systemUptime
        privatePasteboardMissedHealthChecks = 0

        if privatePasteboardEventMode == .probing {
            log.debug(
                "Private pasteboard event bridge probe event received; " +
                "waiting for debounce to confirm an effective change before enabling sparse health polling"
            )
        }

        privatePasteboardEventDebounceTask?.cancel()
        privatePasteboardEventDebounceTask = nil
        privatePasteboardEventDebounceWorkItem?.cancel()
        privatePasteboardEventDebounceWorkItem = nil

        if eventAlreadyObservedChange {
            // Fast path: changeCount already advanced on NSPasteboard. Schedule the 12 ms
            // multi-flavor settle directly on DispatchQueue.main without waking Swift's
            // cooperative timer pool.
            let work = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.privatePasteboardEventDebounceWorkItem = nil
                    let debouncedChangeCount = self.pasteboard.changeCount
                    self.validatePrivatePasteboardEventBridgeIfNeeded(transportName: event.transportName)
                    guard debouncedChangeCount != self.changeCount else { return }
                    Task { @MainActor [weak self] in
                        await self?.checkForChanges()
                    }
                }
            }
            privatePasteboardEventDebounceWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(12), execute: work)
            return
        }

        privatePasteboardEventDebounceTask = Task { @MainActor [weak self] in
            guard let self else { return }
            var debouncedChangeCount = currentChangeCount
            // Spotlight debounces by ~10ms before reading NSPasteboard. Keep that
            // first sample, then allow two bounded event-triggered retries so the
            // public pasteboard view can catch up after wake/protocol churn.
            for delay in Self.privatePasteboardEventDebounceDelaysNanoseconds {
                try? await Task.sleep(nanoseconds: delay)
                guard !Task.isCancelled else { return }
                debouncedChangeCount = self.pasteboard.changeCount
                if eventAlreadyObservedChange || debouncedChangeCount != trackedChangeCountAtEvent {
                    break
                }
            }
            let eventConfirmedEffectiveChange = eventAlreadyObservedChange ||
                debouncedChangeCount != trackedChangeCountAtEvent

            if eventConfirmedEffectiveChange {
                self.validatePrivatePasteboardEventBridgeIfNeeded(transportName: event.transportName)
            }

            if debouncedChangeCount != self.changeCount {
                await log.debug(
                    "Private pasteboard event debounce confirmed change; " +
                    "currentChangeCount=\(debouncedChangeCount), trackedChangeCount=\(self.changeCount), " +
                    "triggering Deck capture pipeline"
                )
                await self.checkForChanges()
            } else if eventConfirmedEffectiveChange {
                await log.debug(
                    "Private pasteboard event debounce confirmed delivery, but change was already captured; " +
                    "currentChangeCount=\(debouncedChangeCount), trackedChangeCount=\(self.changeCount), " +
                    "no duplicate capture needed"
                )
            } else {
                await log.debug(
                    "Private pasteboard event debounce saw no effective change; " +
                    "currentChangeCount=\(debouncedChangeCount), trackedChangeCount=\(self.changeCount), " +
                    "capture skipped, bridge remains \(self.privatePasteboardEventModeDescription)"
                )
            }
        }
    }

    @MainActor
    private func validatePrivatePasteboardEventBridgeIfNeeded(transportName: String) {
        guard privatePasteboardEventMode != .eventDriven else { return }

        privatePasteboardEventMode = .eventDriven
        privatePasteboardRestartAttempts = 0
        privatePasteboardMissedHealthChecks = 0
        privatePasteboardProbeFallbackChanges = 0
        privatePasteboardValidatedAtUptime = ProcessInfo.processInfo.systemUptime
        switchToPrivatePasteboardHealthPolling()
        log.info(
            "Private pasteboard event bridge validated via \(transportName); " +
            "mode=\(privatePasteboardEventModeDescription), healthInterval=\(currentPrivatePasteboardHealthInterval)s, " +
            "warmupInterval=\(privatePasteboardValidationWarmupInterval)s, " +
            "warmupDuration=\(Int(privatePasteboardValidationWarmupDuration))s, " +
            "polling is now a sparse health check"
        )
    }

    @MainActor
    private func handlePrivatePasteboardBridgeFailure(_ error: Error) {
        if isPrivatePasteboardLifecycleInvalidation(error) {
            log.warn(
                "Private pasteboard event bridge connection invalid during system/pboard lifecycle; " +
                "restoring polling and scheduling graceful retry. error=\(error.localizedDescription)"
            )
        } else {
            log.warn("Private pasteboard event bridge failed: \(error.localizedDescription)")
        }
        disablePrivatePasteboardEvents(reason: error.localizedDescription, allowRestart: true)
    }

    private func isPrivatePasteboardLifecycleInvalidation(_ error: Error) -> Bool {
        let message = error.localizedDescription.lowercased()
        return message.contains("connection invalid") ||
            message.contains("connection interrupted") ||
            message.contains("connection was interrupted") ||
            message.contains("connection was invalidated")
    }

    @MainActor
    private func switchToPrivatePasteboardHealthPolling() {
        // Healthy push mode uses zero periodic polling timers (PasteboardXPCZeroWakeup.tla).
        disarmFallbackPollingAndCopyMonitor()
    }

    @MainActor
    private func restoreAdaptivePollingForPrivatePasteboardProbe(reason: String) {
        guard !isSystemOrScreenAsleep, !isPaused else { return }
        armFallbackPollingAndCopyMonitor()
        log.info(
            "Private pasteboard fallback polling armed; interval=\(pollInterval)s, reason=\(reason)"
        )
    }

    @MainActor
    func disablePrivatePasteboardEvents(reason: String, allowRestart: Bool) {
        privatePasteboardEventBridge?.stop()
        privatePasteboardEventBridge = nil
        privatePasteboardEventMode = .disabled
        privatePasteboardLastEventUptime = nil
        privatePasteboardMissedHealthChecks = 0
        privatePasteboardProbeFallbackChanges = 0
        privatePasteboardValidatedAtUptime = nil
        privatePasteboardEventDebounceTask?.cancel()
        privatePasteboardEventDebounceTask = nil
        privatePasteboardEventDebounceWorkItem?.cancel()
        privatePasteboardEventDebounceWorkItem = nil

        if !isSystemOrScreenAsleep, !isPaused {
            armFallbackPollingAndCopyMonitor()
            log.warn("Private pasteboard event bridge disabled; restored adaptive polling. reason=\(reason)")
            if allowRestart {
                schedulePrivatePasteboardBridgeRestart()
            }
        } else {
            disarmFallbackPollingAndCopyMonitor()
            log.info("Private pasteboard event bridge disabled while inactive. reason=\(reason)")
        }
    }

    @MainActor
    private func schedulePrivatePasteboardBridgeRestart() {
        guard !Self.privatePasteboardEventsDisabledByRuntimeSwitch(), !isPaused else { return }
        guard privatePasteboardEventBridge == nil else { return }
        guard privatePasteboardRestartAttempts < privatePasteboardMaxRestartAttempts else {
            log.warn("Private pasteboard event bridge restart budget exhausted; staying on adaptive polling")
            return
        }

        privatePasteboardRestartAttempts += 1
        let delay = min(180.0, pow(2.0, Double(privatePasteboardRestartAttempts)) * 5.0)
        privatePasteboardRestartTask?.cancel()
        privatePasteboardRestartTask = Task { @MainActor [weak self] in
            let nanoseconds = UInt64(delay * 1_000_000_000)
            try? await Task.sleep(nanoseconds: nanoseconds)
            guard let self, !Task.isCancelled, !self.isPaused, self.privatePasteboardEventBridge == nil else { return }
            self.logPrivatePasteboardRestartAttempt(delay: delay)
            self.startPrivatePasteboardEventBridgeIfPossible()
        }
    }

    private func logPrivatePasteboardRestartAttempt(delay: TimeInterval) {
        log.info("Retrying private pasteboard event bridge after \(Int(delay))s backoff")
    }

    func installPrivatePasteboardLifecycleObservers() {
        guard privatePasteboardLifecycleObservers.isEmpty else { return }

        let center = NSWorkspace.shared.notificationCenter
        privatePasteboardLifecycleObservers.append(
            center.addObserver(
                forName: NSWorkspace.willSleepNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.suspendPrivatePasteboardBridgeForSystemTransition(reason: "system sleep")
                }
            }
        )
        privatePasteboardLifecycleObservers.append(
            center.addObserver(
                forName: NSWorkspace.didWakeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.resumePrivatePasteboardBridgeAfterSystemTransition(reason: "system wake")
                }
            }
        )
        privatePasteboardLifecycleObservers.append(
            center.addObserver(
                forName: NSWorkspace.screensDidSleepNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.suspendPrivatePasteboardBridgeForSystemTransition(reason: "screen sleep / lock screen")
                }
            }
        )
        privatePasteboardLifecycleObservers.append(
            center.addObserver(
                forName: NSWorkspace.screensDidWakeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.resumePrivatePasteboardBridgeAfterSystemTransition(reason: "screen wake / unlock")
                }
            }
        )
    }

    func removePrivatePasteboardLifecycleObservers() {
        guard !privatePasteboardLifecycleObservers.isEmpty else { return }
        let center = NSWorkspace.shared.notificationCenter
        privatePasteboardLifecycleObservers.forEach { center.removeObserver($0) }
        privatePasteboardLifecycleObservers.removeAll()
    }

    @MainActor
    func suspendPrivatePasteboardBridgeForSystemTransition(reason: String) {
        isSystemOrScreenAsleep = true
        privatePasteboardRestartTask?.cancel()
        privatePasteboardRestartTask = nil
        privatePasteboardEventDebounceTask?.cancel()
        privatePasteboardEventDebounceTask = nil
        privatePasteboardEventDebounceWorkItem?.cancel()
        privatePasteboardEventDebounceWorkItem = nil
        privatePasteboardEventBridge?.stop()
        privatePasteboardEventBridge = nil
        privatePasteboardEventMode = .disabled
        privatePasteboardLastEventUptime = nil
        privatePasteboardMissedHealthChecks = 0
        privatePasteboardProbeFallbackChanges = 0
        privatePasteboardValidatedAtUptime = nil
        // NoPollWhileAsleep: disarm all timers and monitors while display/system sleeps.
        disarmFallbackPollingAndCopyMonitor()
        log.info("Private pasteboard event bridge suspended (0-wakeup sleep) for \(reason)")
    }

    @MainActor
    private func resumePrivatePasteboardBridgeAfterSystemTransition(reason: String) {
        isSystemOrScreenAsleep = false
        guard !isPaused else { return }
        privatePasteboardRestartAttempts = 0
        startPrivatePasteboardEventBridgeIfPossible()
        if privatePasteboardEventMode != .eventDriven {
            armFallbackPollingAndCopyMonitor()
        }
        // WakeReconcile (PasteboardXPCZeroWakeup.tla): one-shot check for any change missed during sleep.
        Task { @MainActor [weak self] in
            await self?.checkForChangesIfPasteboardChanged()
        }
        log.info("Private pasteboard event bridge resumed after \(reason); mode=\(privatePasteboardEventModeDescription)")
    }
}
