// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Carbon

extension PasteQueueService {
    /// Two-phase commit payload held while synthetic paste delivery waits to verify focus/pasteboard and post.
    /// Stack mutation, recency recording, and temporary-clip deletion execute only once keystroke replay dispatches.
    struct PendingPasteCommit {
        enum Kind {
            case single(
                entryID: UUID,
                item: ClipboardItem,
                pastedAsRecognizedText: Bool,
                recordInHistory: Bool,
                expectedChangeCount: Int?
            )
            case pasteAll(
                entryIDs: [UUID],
                items: [ClipboardItem],
                recordInHistory: Bool
            )
        }

        let kind: Kind
        let generation: UInt64

        var claimedCount: Int {
            switch kind {
            case .single:
                return 1
            case .pasteAll(let entryIDs, _, _):
                return entryIDs.count
            }
        }

        func referencesEntry(id: UUID) -> Bool {
            switch kind {
            case .single(let entryID, _, _, _, _):
                return entryID == id
            case .pasteAll(let entryIDs, _, _):
                return entryIDs.contains(id)
            }
        }
    }

    enum PasteDeliveryOutcome {
        enum Stop {
            case permissionDenied, targetChanged, clipboardChanged, scriptFailed
        }
        case delivered
        case aborted(Stop)
    }

    #if DEBUG
    static var isolatedPermission = PastePermission.granted
    #endif

    static var pastePermission: PastePermission {
        #if DEBUG
        if MemOptIsolation.isActive { return isolatedPermission }
        #endif
        return .current
    }

    func cancelInFlightPasteWorkItem() {
        inFlightPasteWorkItem?.cancel()
        inFlightPasteWorkItem = nil
        inFlightPasteCommit = nil
        releasePendingAppleScriptSettleIfNeeded()
        notePasteClaimStateChanged()
    }

    func releasePendingAppleScriptSettleIfNeeded() {
        guard hasPendingAppleScriptSettle else { return }
        hasPendingAppleScriptSettle = false
        appleScriptPasteInFlightCount = max(0, appleScriptPasteInFlightCount - 1)
    }

    func cancelInFlightPasteIfReferencing(entryID: UUID) -> Bool {
        guard let commit = inFlightPasteCommit, commit.referencesEntry(id: entryID) else {
            return false
        }
        cancelInFlightPasteWorkItem()
        pasteDeliveryGeneration &+= 1
        isPasteDeliveryInFlight = false
        return true
    }

    // MARK: - Sequential & Out-of-Order Paste

    /// Get next item in queue and remove it from the head.
    func dequeueNext() -> ClipboardItem? {
        let popped = stackState.popNext()
        reconcileGlobalEventTap()
        return popped?.payload
    }

    private func permitsPaste(recordInHistory: @autoclosure () -> Bool) -> Bool {
        guard Self.pastePermission == .limited else { return true }
        if recordInHistory() { Diagnostics.begin(.queuePaste)?.finish(.permissionDenied) }
        return false
    }

    func pasteNext(
        asPlainTextOverride: Bool? = nil,
        triggeredByChordedShortcut: Bool = false,
        expectedTargetPID: pid_t? = nil,
        fromPendingDrain: Bool = false
    ) {
        guard fromPendingDrain || !hasPendingPasteAll,
              permitsPaste(recordInHistory: stackState.nextEntry?.isEphemeral == false) else { return }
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
            notePasteClaimStateChanged()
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
            clearPendingPasteRequests()
            return
        }

        let effectivePlainText = asPlainTextOverride ?? forcePlainText
        if effectivePlainText && !Self.hasPlainTextRepresentation(for: entry.payload) {
            clearPendingPasteRequests()
            NSSound.beep()
            return
        }

        let pastedAsText = Self.resolvedPastedAsText(for: entry.payload, forcePlainText: effectivePlainText)
        let pastedAsRecognizedText = effectivePlainText && entry.payload.ocrTextForImage != nil
        let hadCompleteSearchText = entry.payload.isSearchTextComplete
        guard ClipboardService.shared.paste(
            entry.payload,
            asPlainText: effectivePlainText,
            recordInHistory: !entry.isEphemeral,
            deferBookkeeping: true
        ) else {
            clearPendingPasteRequests()
            // ClipboardService.paste already beeps when search text is incomplete; avoid double beep.
            if hadCompleteSearchText {
                NSSound.beep()
            }
            return
        }

        let expectedChangeCount = ClipboardService.shared.lastPastedChangeCount
        let commit = PendingPasteCommit(
            kind: .single(
                entryID: entry.id,
                item: entry.payload,
                pastedAsRecognizedText: pastedAsRecognizedText,
                recordInHistory: !entry.isEphemeral,
                expectedChangeCount: expectedChangeCount
            ),
            generation: pasteDeliveryGeneration
        )

        deliverSyntheticPaste(
            item: entry.payload,
            asPlainText: pastedAsText,
            triggeredByChordedShortcut: triggeredByChordedShortcut,
            expectedTargetPID: resolvedTargetPID,
            expectedPasteboardChangeCount: expectedChangeCount,
            commit: commit
        )
    }

    func pasteEntry(
        id: UUID,
        asPlainTextOverride: Bool? = nil,
        expectedTargetPID: pid_t? = nil,
        fromPendingDrain: Bool = false
    ) {
        guard fromPendingDrain || !hasPendingPasteAll,
              permitsPaste(recordInHistory: stackState.entries.first { $0.id == id }?.isEphemeral == false) else { return }
        let resolvedTargetPID = expectedTargetPID ?? NSWorkspace.shared.frontmostApplication?.processIdentifier
        if isPasteDeliveryInFlight {
            let alreadyInFlight = inFlightPasteCommit?.referencesEntry(id: id) == true
            let alreadyQueued = pendingPasteRequests.contains { request in
                if case .entry(let queuedID) = request.target {
                    return queuedID == id
                }
                return false
            }
            if !alreadyInFlight && !alreadyQueued {
                pendingPasteRequests.append(
                    PendingPasteRequest(
                        target: .entry(id),
                        asPlainTextOverride: asPlainTextOverride,
                        triggeredByChordedShortcut: false,
                        expectedTargetPID: resolvedTargetPID
                    )
                )
                notePasteClaimStateChanged()
            }
            return
        }

        guard let entry = stackState.entries.first(where: { $0.id == id }) else { return }

        if Self.shouldEnforceRecipientFocusCheck,
           let expectedTargetPID,
           NSWorkspace.shared.frontmostApplication?.processIdentifier != expectedTargetPID {
            clearPendingPasteRequests()
            return
        }

        let effectivePlainText = asPlainTextOverride ?? forcePlainText
        if effectivePlainText && !Self.hasPlainTextRepresentation(for: entry.payload) {
            clearPendingPasteRequests()
            NSSound.beep()
            return
        }

        let pastedAsText = Self.resolvedPastedAsText(for: entry.payload, forcePlainText: effectivePlainText)
        let pastedAsRecognizedText = effectivePlainText && entry.payload.ocrTextForImage != nil
        let hadCompleteSearchText = entry.payload.isSearchTextComplete
        guard ClipboardService.shared.paste(
            entry.payload,
            asPlainText: effectivePlainText,
            recordInHistory: !entry.isEphemeral,
            deferBookkeeping: true
        ) else {
            clearPendingPasteRequests()
            if hadCompleteSearchText {
                NSSound.beep()
            }
            return
        }

        let expectedChangeCount = ClipboardService.shared.lastPastedChangeCount
        let commit = PendingPasteCommit(
            kind: .single(
                entryID: entry.id,
                item: entry.payload,
                pastedAsRecognizedText: pastedAsRecognizedText,
                recordInHistory: !entry.isEphemeral,
                expectedChangeCount: expectedChangeCount
            ),
            generation: pasteDeliveryGeneration
        )

        deliverSyntheticPaste(
            item: entry.payload,
            asPlainText: pastedAsText,
            triggeredByChordedShortcut: false,
            expectedTargetPID: resolvedTargetPID,
            expectedPasteboardChangeCount: expectedChangeCount,
            commit: commit
        )
    }

    /// Joins all remaining text-compatible items with `"\n"`, pastes once, and completes the session.
    func pasteAllTextItems(expectedTargetPID: pid_t? = nil) {
        guard canPasteAllText,
              permitsPaste(recordInHistory: !entriesRemainingBeforePasteAll.contains(where: \.isEphemeral)) else { return }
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
                notePasteClaimStateChanged()
            }
            return
        }

        if Self.shouldEnforceRecipientFocusCheck,
           let expectedTargetPID,
           NSWorkspace.shared.frontmostApplication?.processIdentifier != expectedTargetPID {
            clearPendingPasteRequests()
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
        let items = allEntries.map(\.payload)

        guard ClipboardService.shared.pasteJoinedPlainText(
            joined,
            items: items,
            recordInHistory: !anyEphemeral,
            deferBookkeeping: true
        ) else {
            NSSound.beep()
            return
        }

        let expectedChangeCount = ClipboardService.shared.lastPastedChangeCount
        let commit = PendingPasteCommit(
            kind: .pasteAll(
                entryIDs: allEntries.map(\.id),
                items: items,
                recordInHistory: !anyEphemeral
            ),
            generation: pasteDeliveryGeneration
        )

        deliverSyntheticPaste(
            item: nil,
            asPlainText: true,
            triggeredByChordedShortcut: false,
            expectedTargetPID: resolvedTargetPID,
            expectedPasteboardChangeCount: expectedChangeCount,
            commit: commit
        )
    }

    private static var shouldEnforceRecipientFocusCheck: Bool {
        #if DEBUG
        return !MemOptIsolation.isActive
        #else
        return true
        #endif
    }

    static func hasPlainTextRepresentation(for item: ClipboardItem) -> Bool {
        guard !item.isUnsupported else { return false }
        if item.itemType == .image || item.isFileURLImage {
            return item.ocrTextForImage != nil
        }
        if item.itemType == .file {
            return item.filePaths?.isEmpty == false
        }
        return true
    }

    private static func resolvedPastedAsText(for item: ClipboardItem, forcePlainText: Bool) -> Bool {
        guard forcePlainText else { return false }
        if item.itemType == .image || item.isFileURLImage {
            return item.ocrTextForImage != nil
        }
        return true
    }

    // MARK: - Post-Paste State Finalization

    private func commitInFlightPaste(generation: UInt64) {
        guard pasteDeliveryGeneration == generation,
              let commit = inFlightPasteCommit,
              commit.generation == generation else { return }
        inFlightPasteCommit = nil
        notePasteClaimStateChanged()

        clearIdleReminderToastIfNeeded()
        lastArrivalEntryID = nil
        lastArrivalWasUndo = false
        lastListPinAlignment = .bottom
        lastRemovedViaDiscard = false

        switch commit.kind {
        case .single(let entryID, let item, let pastedAsRecognizedText, let recordInHistory, let expectedChangeCount):
            _ = stackState.popEntry(id: entryID)
            resetIdleReminderIfCollecting()
            ClipboardService.shared.commitQueuedPasteBookkeeping(
                for: item,
                pastedAsRecognizedText: pastedAsRecognizedText,
                recordInHistory: recordInHistory,
                expectedChangeCount: expectedChangeCount
            )
            finishMutationAfterPaste()

        case .pasteAll(let entryIDs, let items, let recordInHistory):
            let idSet = Set(entryIDs)
            _ = stackState.removeEntries { idSet.contains($0.id) }
            resetIdleReminderIfCollecting()
            ClipboardService.shared.commitQueuedPasteAllBookkeeping(
                for: items,
                recordInHistory: recordInHistory
            )
            finishMutationAfterPaste()
        }
    }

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
    /// Lifecycle observers remain armed while `isPasteDeliveryInFlight == true` so lock/sleep aborts the settle window.
    func completeSessionAfterFinalPaste() {
        let wasCollecting = isCollectingCopies
        cancelIdleReminder()
        cancelFooterToastTimer()
        cancelCopySelectionTask()
        pasteSessionGeneration &+= 1
        dispatchedNextPasteCount = 0
        pendingPasteRequests.removeAll()
        notePasteClaimStateChanged()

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
        if MemOptIsolation.isActive && !PasteQueueHUDMotion.debugBypassMemOptSnap {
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
        commit: PendingPasteCommit
    ) {
        isPasteDeliveryInFlight = true
        inFlightPasteCommit = commit
        notePasteClaimStateChanged()
        reconcilePasteStackLifecycleObservers()
        reconcileGlobalEventTap()

        let recordInHistory = switch commit.kind {
        case .single(_, _, _, let record, _), .pasteAll(_, _, let record): record
        }
        let delivery = recordInHistory ? Diagnostics.begin(.queuePaste) : nil
        let generation = commit.generation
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
            generation: generation,
            onDispatched: { [weak self] in
                delivery?.finish()
                self?.commitInFlightPaste(generation: generation)
            }
        ) { [weak self] outcome in
            guard let self, self.pasteDeliveryGeneration == generation else { return }
            self.inFlightPasteCommit = nil
            self.inFlightPasteWorkItem = nil
            self.isPasteDeliveryInFlight = false

            switch outcome {
            case .delivered:
                self.notePasteClaimStateChanged()
                self.reconcilePasteStackLifecycleObservers()
                self.reconcileGlobalEventTap()
                self.drainNextPendingPasteRequest()
            case .aborted(let reason):
                switch reason {
                case .permissionDenied: delivery?.finish(.permissionDenied)
                case .targetChanged: delivery?.finish(.targetChanged)
                case .clipboardChanged: delivery?.finish(.clipboardChanged)
                case .scriptFailed: delivery?.finish(.failed)
                }
                self.pendingPasteRequests.removeAll()
                self.notePasteClaimStateChanged()
                self.reconcilePasteStackLifecycleObservers()
                self.reconcileGlobalEventTap()
                if self.shouldShowHUD {
                    PasteQueueHUDController.shared.update()
                }
                if reason == .scriptFailed {
                    NSSound.beep()
                }
                log.warn("Aborted synthetic paste delivery before dispatch; kept Paste Stack intact")
            }
        }
    }

    private func clearPendingPasteRequests() {
        guard !pendingPasteRequests.isEmpty else { return }
        pendingPasteRequests.removeAll()
        notePasteClaimStateChanged()
    }

    func drainNextPendingPasteRequest() {
        guard isQueueMode else {
            clearPendingPasteRequests()
            return
        }
        while !pendingPasteRequests.isEmpty && !isPasteDeliveryInFlight && isQueueMode {
            let next = pendingPasteRequests.removeFirst()
            notePasteClaimStateChanged()
            switch next.target {
            case .next:
                guard !stackState.isEmpty else {
                    clearPendingPasteRequests()
                    return
                }
                pasteNext(
                    asPlainTextOverride: next.asPlainTextOverride,
                    triggeredByChordedShortcut: next.triggeredByChordedShortcut,
                    expectedTargetPID: next.expectedTargetPID,
                    fromPendingDrain: true
                )
            case .entry(let id):
                guard stackState.entries.contains(where: { $0.id == id }) else {
                    continue
                }
                pasteEntry(
                    id: id,
                    asPlainTextOverride: next.asPlainTextOverride,
                    expectedTargetPID: next.expectedTargetPID,
                    fromPendingDrain: true
                )
            case .pasteAll:
                guard canPasteAllText else { continue }
                pasteAllTextItems(expectedTargetPID: next.expectedTargetPID)
            }
        }
    }

    private func simulatePaste(
        shortcut: ClipboardService.SimulatedPasteShortcut,
        expectedTargetPID: pid_t?,
        expectedPasteboardChangeCount: Int?,
        prePostDelay: TimeInterval,
        generation: UInt64,
        onDispatched: @escaping @MainActor () -> Void,
        completion: @escaping @MainActor (PasteDeliveryOutcome) -> Void
    ) {
        let permission = Self.pastePermission
        if permission == .limited {
            completion(.aborted(.permissionDenied))
            return
        }
        #if DEBUG
        if MemOptIsolation.isActive {
            onDispatched()
            completion(.delivered)
            return
        }
        #endif

        if permission == .missing {
            guard pasteDeliveryGeneration == generation else { return }
            executeAppleScriptPasteFallback(
                shortcut: shortcut,
                expectedTargetPID: expectedTargetPID,
                expectedPasteboardChangeCount: expectedPasteboardChangeCount,
                generation: generation,
                onDispatched: onDispatched,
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
                completion(.aborted(.targetChanged))
                return
            }
            // Abort keystroke replay if another app overwrote the pasteboard before delivery (CR-M5).
            if let expectedPasteboardChangeCount,
               ClipboardService.shared.pasteboard.changeCount != expectedPasteboardChangeCount {
                completion(.aborted(.clipboardChanged))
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
                    onDispatched: onDispatched,
                    completion: completion
                )
                return
            }

            keyDown.flags = shortcut.eventFlags
            keyUp.flags = shortcut.eventFlags
            DeckSyntheticKeyboardEvent.mark(keyDown)
            DeckSyntheticKeyboardEvent.mark(keyUp)
            // Post at the session tap instead of `.cghidEventTap` so replaying `Cmd+V` with a private
            // event source does not overwrite hardware HID modifier state (e.g. stripping held Shift
            // during consecutive `Cmd+Shift+V` queue pastes).
            keyDown.post(tap: .cgSessionEventTap)
            onDispatched()

            // Always pair keyDown with keyUp; only the post-keyUp settle timer is cancellable.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { [weak self] in
                keyUp.post(tap: .cgSessionEventTap)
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
        onDispatched: @escaping @MainActor () -> Void,
        completion: @escaping @MainActor (PasteDeliveryOutcome) -> Void
    ) {
        if let expectedTargetPID,
           NSWorkspace.shared.frontmostApplication?.processIdentifier != expectedTargetPID {
            completion(.aborted(.targetChanged))
            return
        }
        if let expectedPasteboardChangeCount,
           ClipboardService.shared.pasteboard.changeCount != expectedPasteboardChangeCount {
            completion(.aborted(.clipboardChanged))
            return
        }

        appleScriptPasteInFlightCount += 1
        let succeeded = runAppleScriptPaste(shortcut: shortcut)
        guard succeeded else {
            appleScriptPasteInFlightCount = max(0, appleScriptPasteInFlightCount - 1)
            completion(.aborted(.scriptFailed))
            return
        }

        hasPendingAppleScriptSettle = true
        onDispatched()

        let settleWork = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.releasePendingAppleScriptSettleIfNeeded()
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
