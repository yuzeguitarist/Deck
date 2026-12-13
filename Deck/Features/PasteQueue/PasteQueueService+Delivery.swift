// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Carbon

extension PasteQueueService {
    struct PasteDeliveryRollback {
        let entriesToRestore: [PasteStackEntry<ClipboardItem>]
        let wasFinalPaste: Bool
        let wasCollectingCopies: Bool
        let previousForcePlainText: Bool
        let previousOrder: PasteStackOrder
        let previousUndoSlot: PasteStackEntry<ClipboardItem>?
    }

    enum PasteDeliveryOutcome {
        case delivered
        case aborted(beep: Bool)
    }

    func cancelInFlightPasteWorkItem() {
        inFlightPasteWorkItem?.cancel()
        inFlightPasteWorkItem = nil
        inFlightPasteRollback = nil
    }

    // MARK: - Sequential & Out-of-Order Paste

    /// Get next item in queue and remove it from the head.
    func dequeueNext() -> ClipboardItem? {
        let popped = stackState.popNext()
        reconcileGlobalEventTap()
        return popped?.payload
    }

    func pasteNext(
        asPlainTextOverride: Bool? = nil,
        triggeredByChordedShortcut: Bool = false,
        expectedTargetPID: pid_t? = nil
    ) {
        let resolvedTargetPID = expectedTargetPID ?? NSWorkspace.shared.frontmostApplication?.processIdentifier
        if isPasteDeliveryInFlight {
            pendingPasteRequests.append(
                PendingPasteRequest(
                    target: .next,
                    asPlainTextOverride: asPlainTextOverride,
                    triggeredByChordedShortcut: triggeredByChordedShortcut,
                    expectedTargetPID: resolvedTargetPID
                )
            )
            return
        }

        guard let entry = stackState.nextEntry else {
            // Keep an actively collecting Ready Paste Stack open instead of tearing it down on an empty race.
            if !isCollectingCopies {
                closeQueue(style: .earlyManual)
            }
            return
        }

        if Self.shouldEnforceRecipientFocusCheck,
           let expectedTargetPID,
           NSWorkspace.shared.frontmostApplication?.processIdentifier != expectedTargetPID {
            pendingPasteRequests.removeAll()
            return
        }

        let effectivePlainText = asPlainTextOverride ?? forcePlainText
        let pastedAsText = Self.resolvedPastedAsText(for: entry.payload, forcePlainText: effectivePlainText)
        let hadCompleteSearchText = entry.payload.isSearchTextComplete
        guard ClipboardService.shared.paste(
            entry.payload,
            asPlainText: effectivePlainText,
            recordInHistory: !entry.isEphemeral
        ) else {
            pendingPasteRequests.removeAll()
            // ClipboardService.paste already beeps when search text is incomplete; avoid double beep.
            if hadCompleteSearchText {
                NSSound.beep()
            }
            return
        }

        let expectedChangeCount = ClipboardService.shared.lastPastedChangeCount
        let wasCollecting = isCollectingCopies
        let previousForcePlainText = forcePlainText
        let previousOrder = stackState.order
        let previousUndoSlot = stackState.lastPoppedForUndo

        clearIdleReminderToastIfNeeded()
        lastArrivalEntryID = nil
        lastArrivalWasUndo = false
        lastListPinAlignment = .bottom
        lastRemovedViaDiscard = false
        guard let poppedEntry = stackState.popNext() else { return }
        resetIdleReminderIfCollecting()

        let rollback = PasteDeliveryRollback(
            entriesToRestore: [poppedEntry],
            wasFinalPaste: stackState.isEmpty,
            wasCollectingCopies: wasCollecting,
            previousForcePlainText: previousForcePlainText,
            previousOrder: previousOrder,
            previousUndoSlot: previousUndoSlot
        )

        isPasteDeliveryInFlight = true
        finishMutationAfterPaste()
        deliverSyntheticPaste(
            item: entry.payload,
            asPlainText: pastedAsText,
            triggeredByChordedShortcut: triggeredByChordedShortcut,
            expectedTargetPID: resolvedTargetPID,
            expectedPasteboardChangeCount: expectedChangeCount,
            rollback: rollback
        )
    }

    func pasteEntry(
        id: UUID,
        asPlainTextOverride: Bool? = nil,
        expectedTargetPID: pid_t? = nil
    ) {
        let resolvedTargetPID = expectedTargetPID ?? NSWorkspace.shared.frontmostApplication?.processIdentifier
        if isPasteDeliveryInFlight {
            let alreadyQueued = pendingPasteRequests.contains { request in
                if case .entry(let queuedID) = request.target {
                    return queuedID == id
                }
                return false
            }
            if !alreadyQueued {
                pendingPasteRequests.append(
                    PendingPasteRequest(
                        target: .entry(id),
                        asPlainTextOverride: asPlainTextOverride,
                        triggeredByChordedShortcut: false,
                        expectedTargetPID: resolvedTargetPID
                    )
                )
            }
            return
        }

        guard let entry = stackState.entries.first(where: { $0.id == id }) else { return }

        if Self.shouldEnforceRecipientFocusCheck,
           let expectedTargetPID,
           NSWorkspace.shared.frontmostApplication?.processIdentifier != expectedTargetPID {
            pendingPasteRequests.removeAll()
            return
        }

        let effectivePlainText = asPlainTextOverride ?? forcePlainText
        let pastedAsText = Self.resolvedPastedAsText(for: entry.payload, forcePlainText: effectivePlainText)
        let hadCompleteSearchText = entry.payload.isSearchTextComplete
        guard ClipboardService.shared.paste(
            entry.payload,
            asPlainText: effectivePlainText,
            recordInHistory: !entry.isEphemeral
        ) else {
            pendingPasteRequests.removeAll()
            if hadCompleteSearchText {
                NSSound.beep()
            }
            return
        }

        let expectedChangeCount = ClipboardService.shared.lastPastedChangeCount
        let wasCollecting = isCollectingCopies
        let previousForcePlainText = forcePlainText
        let previousOrder = stackState.order
        let previousUndoSlot = stackState.lastPoppedForUndo

        clearIdleReminderToastIfNeeded()
        lastArrivalEntryID = nil
        lastArrivalWasUndo = false
        lastListPinAlignment = .bottom
        lastRemovedViaDiscard = false
        guard let poppedEntry = stackState.popEntry(id: id) else { return }
        resetIdleReminderIfCollecting()

        let rollback = PasteDeliveryRollback(
            entriesToRestore: [poppedEntry],
            wasFinalPaste: stackState.isEmpty,
            wasCollectingCopies: wasCollecting,
            previousForcePlainText: previousForcePlainText,
            previousOrder: previousOrder,
            previousUndoSlot: previousUndoSlot
        )

        isPasteDeliveryInFlight = true
        finishMutationAfterPaste()
        deliverSyntheticPaste(
            item: entry.payload,
            asPlainText: pastedAsText,
            triggeredByChordedShortcut: false,
            expectedTargetPID: resolvedTargetPID,
            expectedPasteboardChangeCount: expectedChangeCount,
            rollback: rollback
        )
    }

    /// Joins all remaining text-compatible items with `"\n"`, pastes once, and completes the session.
    func pasteAllTextItems(expectedTargetPID: pid_t? = nil) {
        guard canPasteAllText else { return }
        let resolvedTargetPID = expectedTargetPID ?? NSWorkspace.shared.frontmostApplication?.processIdentifier
        if isPasteDeliveryInFlight {
            if !hasPendingPasteAll {
                pendingPasteRequests.append(
                    PendingPasteRequest(
                        target: .pasteAll,
                        asPlainTextOverride: true,
                        triggeredByChordedShortcut: false,
                        expectedTargetPID: resolvedTargetPID
                    )
                )
            }
            return
        }

        if Self.shouldEnforceRecipientFocusCheck,
           let expectedTargetPID,
           NSWorkspace.shared.frontmostApplication?.processIdentifier != expectedTargetPID {
            pendingPasteRequests.removeAll()
            return
        }

        let allEntries = stackState.entries
        var parts: [String] = []
        parts.reserveCapacity(allEntries.count)
        for entry in allEntries {
            guard let completeText = entry.payload.completeSearchText else {
                log.error("Paste All cancelled: the full text of an item could not be loaded")
                NSSound.beep()
                return
            }
            parts.append(completeText)
        }
        let joined = parts.joined(separator: "\n")
        let anyEphemeral = allEntries.contains(where: \.isEphemeral)

        guard ClipboardService.shared.pasteJoinedPlainText(
            joined,
            items: allEntries.map(\.payload),
            recordInHistory: !anyEphemeral
        ) else {
            NSSound.beep()
            return
        }

        let expectedChangeCount = ClipboardService.shared.lastPastedChangeCount
        let rollback = PasteDeliveryRollback(
            entriesToRestore: allEntries,
            wasFinalPaste: true,
            wasCollectingCopies: isCollectingCopies,
            previousForcePlainText: forcePlainText,
            previousOrder: stackState.order,
            previousUndoSlot: stackState.lastPoppedForUndo
        )

        clearIdleReminderToastIfNeeded()
        lastArrivalEntryID = nil
        lastArrivalWasUndo = false
        lastListPinAlignment = .bottom
        lastRemovedViaDiscard = false
        stackState.clear()

        isPasteDeliveryInFlight = true
        completeSessionAfterFinalPaste()
        deliverSyntheticPaste(
            item: nil,
            asPlainText: true,
            triggeredByChordedShortcut: false,
            expectedTargetPID: resolvedTargetPID,
            expectedPasteboardChangeCount: expectedChangeCount,
            rollback: rollback
        )
    }

    private static var shouldEnforceRecipientFocusCheck: Bool {
        #if DEBUG
        return !MemOptIsolation.isActive
        #else
        return true
        #endif
    }

    private static func resolvedPastedAsText(for item: ClipboardItem, forcePlainText: Bool) -> Bool {
        guard forcePlainText else { return false }
        if item.itemType == .image || item.isFileURLImage {
            return item.ocrTextForImage != nil
        }
        return true
    }

    // MARK: - Post-Paste State Finalization

    private func finishMutationAfterPaste() {
        if stackState.isEmpty {
            completeSessionAfterFinalPaste()
        } else {
            reconcilePasteStackLifecycleObservers()
            reconcileGlobalEventTap()
            PasteQueueHUDController.shared.update()
            notifyPasteStackStateChanged()
        }
    }

    /// Synchronously disarms taps & purges ephemeral RAM at `t = 0ms` on the final paste, then shows `"Done"`.
    /// Lifecycle observers remain armed while `isPasteDeliveryInFlight == true` so lock/sleep aborts the delayed keystroke.
    func completeSessionAfterFinalPaste() {
        let wasCollecting = isCollectingCopies
        cancelIdleReminder()
        cancelFooterToastTimer()
        cancelCopySelectionTask()
        pasteSessionGeneration &+= 1
        dispatchedNextPasteCount = 0
        pendingPasteRequests.removeAll()

        isQueueMode = false
        isCollectingCopies = false
        forcePlainText = false
        footerToast = nil
        lastArrivalEntryID = nil
        lastArrivalWasUndo = false
        coalescePulseEntryID = nil
        // Purge remaining state (including lastPoppedForUndo) immediately so ephemeral RAM never lingers.
        stackState.clear()

        if wasCollecting || ClipboardService.shared.isPasteStackCollecting {
            ClipboardService.shared.setPasteStackCollecting(false, onCapture: nil, onPrivateSkip: nil)
        }
        reconcilePasteStackLifecycleObservers()
        reconcileGlobalEventTap()
        notifyPasteStackStateChanged()

        #if DEBUG
        if MemOptIsolation.isActive {
            isShowingDoneConfirmation = false
            PasteQueueHUDController.shared.hide(style: .immediate)
            return
        }
        #endif

        isShowingDoneConfirmation = true
        PasteQueueHUDController.shared.showCompletionAndHide()

        let holdDuration: TimeInterval = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0.18 : 0.28
        cancelDoneConfirmationWorkItemOnly()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.isShowingDoneConfirmation else { return }
            self.isShowingDoneConfirmation = false
            self.doneConfirmationWorkItem = nil
            PasteQueueHUDController.shared.hide(style: .completedDone)
        }
        doneConfirmationWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + holdDuration, execute: work)
        log.info("Paste queue/stack exhausted; showing completion confirmation")
    }

    // MARK: - Synthetic Paste Delivery

    func deliverSyntheticPaste(
        item: ClipboardItem?,
        asPlainText: Bool,
        triggeredByChordedShortcut: Bool,
        expectedTargetPID: pid_t?,
        expectedPasteboardChangeCount: Int?,
        rollback: PasteDeliveryRollback
    ) {
        isPasteDeliveryInFlight = true
        inFlightPasteRollback = rollback
        let generation = pasteDeliveryGeneration
        let targetApp = expectedTargetPID.flatMap { NSRunningApplication(processIdentifier: $0) }
            ?? NSWorkspace.shared.frontmostApplication
        let shortcut = ClipboardService.shared.resolvedSimulatedPasteShortcut(
            for: item,
            asPlainText: asPlainText,
            targetApplication: targetApp
        )
        let prePostDelay: TimeInterval = triggeredByChordedShortcut ? 0.08 : 0.025

        simulatePaste(
            shortcut: shortcut,
            expectedTargetPID: expectedTargetPID,
            expectedPasteboardChangeCount: expectedPasteboardChangeCount,
            prePostDelay: prePostDelay,
            generation: generation
        ) { [weak self] outcome in
            guard let self, self.pasteDeliveryGeneration == generation else { return }
            let activeRollback = self.inFlightPasteRollback
            self.inFlightPasteRollback = nil
            self.inFlightPasteWorkItem = nil
            self.isPasteDeliveryInFlight = false

            switch outcome {
            case .delivered:
                self.reconcilePasteStackLifecycleObservers()
                self.drainNextPendingPasteRequest()
            case .aborted(let shouldBeep):
                if let activeRollback {
                    self.restoreFailedPaste(activeRollback, beep: shouldBeep)
                } else {
                    self.reconcilePasteStackLifecycleObservers()
                    if shouldBeep {
                        NSSound.beep()
                    }
                }
            }
        }
    }

    func drainNextPendingPasteRequest() {
        guard isQueueMode else {
            pendingPasteRequests.removeAll()
            return
        }
        while !pendingPasteRequests.isEmpty && !isPasteDeliveryInFlight && isQueueMode {
            let next = pendingPasteRequests.removeFirst()
            switch next.target {
            case .next:
                guard !stackState.isEmpty else {
                    pendingPasteRequests.removeAll()
                    return
                }
                pasteNext(
                    asPlainTextOverride: next.asPlainTextOverride,
                    triggeredByChordedShortcut: next.triggeredByChordedShortcut,
                    expectedTargetPID: next.expectedTargetPID
                )
            case .entry(let id):
                guard stackState.entries.contains(where: { $0.id == id }) else {
                    continue
                }
                pasteEntry(
                    id: id,
                    asPlainTextOverride: next.asPlainTextOverride,
                    expectedTargetPID: next.expectedTargetPID
                )
            case .pasteAll:
                guard canPasteAllText else { continue }
                pasteAllTextItems(expectedTargetPID: next.expectedTargetPID)
            }
        }
    }

    private func restoreFailedPaste(_ rollback: PasteDeliveryRollback, beep: Bool) {
        pendingPasteRequests.removeAll()

        guard isQueueMode || rollback.wasFinalPaste else {
            reconcilePasteStackLifecycleObservers()
            if beep {
                NSSound.beep()
            }
            return
        }

        cancelDoneConfirmationIfNeeded()
        if rollback.wasFinalPaste {
            isQueueMode = true
            forcePlainText = rollback.previousForcePlainText
            stackState.setOrder(rollback.previousOrder)
        }

        stackState.restoreToFront(
            rollback.entriesToRestore,
            previousUndoSlot: rollback.previousUndoSlot
        )

        if rollback.wasFinalPaste && rollback.wasCollectingCopies && !isCollectingCopies {
            isCollectingCopies = true
            activatePasteStackCollection()
        } else {
            reconcilePasteStackLifecycleObservers()
            reconcileGlobalEventTap()
        }

        PasteQueueHUDController.shared.show()
        notifyPasteStackStateChanged()
        if beep {
            NSSound.beep()
        }
        log.warn("Aborted synthetic paste delivery; restored \(rollback.entriesToRestore.count) item(s) to Paste Stack")
    }

    private func simulatePaste(
        shortcut: ClipboardService.SimulatedPasteShortcut,
        expectedTargetPID: pid_t?,
        expectedPasteboardChangeCount: Int?,
        prePostDelay: TimeInterval,
        generation: UInt64,
        completion: @escaping @MainActor (PasteDeliveryOutcome) -> Void
    ) {
        #if DEBUG
        if MemOptIsolation.isActive {
            completion(.delivered)
            return
        }
        #endif

        guard AXIsProcessTrusted() else {
            guard pasteDeliveryGeneration == generation else { return }
            executeAppleScriptPasteFallback(
                shortcut: shortcut,
                expectedTargetPID: expectedTargetPID,
                expectedPasteboardChangeCount: expectedPasteboardChangeCount,
                generation: generation,
                completion: completion
            )
            return
        }

        let vKeyCode = CGKeyCode(shortcut == .controlV ? cachedControlVKeyCode : cachedVKeyCode)
        let prePostWork = DispatchWorkItem { [weak self] in
            guard let self, self.pasteDeliveryGeneration == generation else { return }
            self.inFlightPasteWorkItem = nil

            // Abort keystroke replay if focus moved to a different app before delivery (CR-M4).
            if let expectedTargetPID,
               NSWorkspace.shared.frontmostApplication?.processIdentifier != expectedTargetPID {
                completion(.aborted(beep: false))
                return
            }
            // Abort keystroke replay if another app overwrote the pasteboard before delivery (CR-M5).
            if let expectedPasteboardChangeCount,
               ClipboardService.shared.pasteboard.changeCount != expectedPasteboardChangeCount {
                completion(.aborted(beep: false))
                return
            }

            let source = CGEventSource(stateID: .privateState)
            source?.localEventsSuppressionInterval = 0.0

            guard let source,
                  let keyDown = CGEvent(keyboardEventSource: source, virtualKey: vKeyCode, keyDown: true),
                  let keyUp = CGEvent(keyboardEventSource: source, virtualKey: vKeyCode, keyDown: false) else {
                self.executeAppleScriptPasteFallback(
                    shortcut: shortcut,
                    expectedTargetPID: expectedTargetPID,
                    expectedPasteboardChangeCount: expectedPasteboardChangeCount,
                    generation: generation,
                    completion: completion
                )
                return
            }

            keyDown.flags = shortcut.eventFlags
            keyUp.flags = shortcut.eventFlags
            DeckSyntheticKeyboardEvent.mark(keyDown)
            DeckSyntheticKeyboardEvent.mark(keyUp)
            keyDown.post(tap: .cghidEventTap)

            // Always pair keyDown with keyUp; only the post-keyUp settle timer is cancellable.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { [weak self] in
                keyUp.post(tap: .cghidEventTap)
                guard let self, self.pasteDeliveryGeneration == generation else { return }
                let settleWork = DispatchWorkItem { [weak self] in
                    guard let self, self.pasteDeliveryGeneration == generation else { return }
                    self.inFlightPasteWorkItem = nil
                    completion(.delivered)
                }
                self.inFlightPasteWorkItem = settleWork
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.04, execute: settleWork)
            }
        }
        inFlightPasteWorkItem = prePostWork
        DispatchQueue.main.asyncAfter(deadline: .now() + prePostDelay, execute: prePostWork)
    }

    private func executeAppleScriptPasteFallback(
        shortcut: ClipboardService.SimulatedPasteShortcut,
        expectedTargetPID: pid_t?,
        expectedPasteboardChangeCount: Int?,
        generation: UInt64,
        completion: @escaping @MainActor (PasteDeliveryOutcome) -> Void
    ) {
        if let expectedTargetPID,
           NSWorkspace.shared.frontmostApplication?.processIdentifier != expectedTargetPID {
            completion(.aborted(beep: false))
            return
        }
        if let expectedPasteboardChangeCount,
           ClipboardService.shared.pasteboard.changeCount != expectedPasteboardChangeCount {
            completion(.aborted(beep: false))
            return
        }

        appleScriptPasteInFlightCount += 1
        let succeeded = runAppleScriptPaste(shortcut: shortcut)
        guard succeeded else {
            appleScriptPasteInFlightCount = max(0, appleScriptPasteInFlightCount - 1)
            completion(.aborted(beep: true))
            return
        }

        let settleWork = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.appleScriptPasteInFlightCount = max(0, self.appleScriptPasteInFlightCount - 1)
            guard self.pasteDeliveryGeneration == generation else { return }
            self.inFlightPasteWorkItem = nil
            completion(.delivered)
        }
        inFlightPasteWorkItem = settleWork
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: settleWork)
    }

    private func runAppleScriptPaste(shortcut: ClipboardService.SimulatedPasteShortcut = .commandV) -> Bool {
        let script = "tell application \"System Events\" to keystroke \"v\" using \(shortcut.appleScriptModifier) down"
        var error: NSDictionary?
        guard let appleScript = NSAppleScript(source: script) else {
            log.warn("AppleScript paste failed: unable to compile script")
            return false
        }
        _ = appleScript.executeAndReturnError(&error)
        if let error {
            log.warn("AppleScript paste failed: \(error)")
            return false
        }
        return true
    }
}
