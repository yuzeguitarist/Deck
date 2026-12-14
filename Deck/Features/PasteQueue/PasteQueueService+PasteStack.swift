// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

extension PasteQueueService {
    // MARK: - Paste Stack Entry Points

    /// Global Carbon hotkey handler: toggles Paste Stack on/off, upgrading Panel Queue Mode in place.
    func togglePasteStackFromHotKey() {
        if isCollectingCopies {
            closeQueue(style: .earlyManual)
            return
        }

        guard ensureAccessibilityPermissionForPasteStack() else { return }
        _ = cancelTypingPasteIfActive(reason: .deckHotKey)
        cancelDoneConfirmationIfNeeded()

        let frontmost = NSWorkspace.shared.frontmostApplication
        let wasAlreadyQueueMode = isQueueMode
        if !wasAlreadyQueueMode {
            cancelInFlightPasteWorkItem()
            pasteDeliveryGeneration &+= 1
            isPasteDeliveryInFlight = false
            pendingPasteRequests.removeAll()
        }
        isQueueMode = true
        isCollectingCopies = true
        if !wasAlreadyQueueMode {
            forcePlainText = false
        }
        if !wasAlreadyQueueMode || stackState.isEmpty {
            stackState.setOrder(DeckUserDefaults.pasteStackOrder)
        }
        footerToast = nil
        lastRemovedViaDiscard = false

        activatePasteStackCollection()
        PasteQueueHUDController.shared.show()
        notifyPasteStackStateChanged()
        log.info("Paste stack started from hotkey (existing items: \(stackState.count))")

        if let frontmost, frontmost.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            let clipboard = ClipboardService.shared
            let isIgnored = clipboard.isIgnoredApplication(frontmost)
            let isSensitiveTitle = DeckUserDefaults.smartWindowTitleDetection
                && clipboard.isSensitiveWindowTitle(for: frontmost)
            if isIgnored || isSensitiveTitle {
                handlePasteStackPrivateSkip()
            } else {
                copySelectionFromFrontmostApp(targetApp: frontmost)
            }
        } else if let panelWindow = MainWindowController.existing?.window,
                  NSApp.keyWindow === panelWindow {
            // Frontmost is Deck Panel itself (not Settings or another Deck window): seed marks or focused item.
            let vm = DeckViewModel.shared
            let marked = vm.markedItems
            if !marked.isEmpty {
                var admittedIDs: Set<Int64> = []
                for item in marked {
                    if addToQueue(item), let id = item.id {
                        admittedIDs.insert(id)
                    }
                }
                if !admittedIDs.isEmpty {
                    vm.markedItemIDs.removeAll { admittedIDs.contains($0) }
                }
            } else if let focused = vm.focusedHistoryItem {
                _ = addToQueue(focused)
            }
        }
    }

    /// Menu Bar entry point: opens an empty Ready Paste Stack without triggering AX copy on background windows.
    func startPasteStackFromMenuBar() {
        guard ensureAccessibilityPermissionForPasteStack() else { return }
        _ = cancelTypingPasteIfActive(reason: .deckHotKey)
        cancelDoneConfirmationIfNeeded()

        let wasAlreadyQueueMode = isQueueMode
        if !wasAlreadyQueueMode {
            cancelInFlightPasteWorkItem()
            pasteDeliveryGeneration &+= 1
            isPasteDeliveryInFlight = false
            pendingPasteRequests.removeAll()
        }
        isQueueMode = true
        isCollectingCopies = true
        if !wasAlreadyQueueMode {
            forcePlainText = false
        }
        if !wasAlreadyQueueMode || stackState.isEmpty {
            stackState.setOrder(DeckUserDefaults.pasteStackOrder)
        }
        footerToast = nil
        lastRemovedViaDiscard = false

        activatePasteStackCollection()
        PasteQueueHUDController.shared.show()
        notifyPasteStackStateChanged()
        log.info("Paste stack started from menu bar (existing items: \(stackState.count))")
    }

    /// Upgrades an active Panel Queue Mode to Paste Stack collecting (or turns live collecting off) in place.
    func setCollectingCopies(_ enabled: Bool) {
        guard enabled != isCollectingCopies else { return }

        if enabled {
            guard ensureAccessibilityPermissionForPasteStack() else { return }
            _ = cancelTypingPasteIfActive(reason: .deckHotKey)
            cancelDoneConfirmationIfNeeded()
            let wasAlreadyQueueMode = isQueueMode
            if !wasAlreadyQueueMode {
                cancelInFlightPasteWorkItem()
                pasteDeliveryGeneration &+= 1
                isPasteDeliveryInFlight = false
                pendingPasteRequests.removeAll()
            }
            isQueueMode = true
            isCollectingCopies = true
            if !wasAlreadyQueueMode || stackState.isEmpty {
                stackState.setOrder(DeckUserDefaults.pasteStackOrder)
            }
            footerToast = nil
            activatePasteStackCollection()
            PasteQueueHUDController.shared.show()
            notifyPasteStackStateChanged()
            log.info("Paste stack live collection enabled (items: \(stackState.count))")
        } else {
            deactivatePasteStackCollection()
            if stackState.isEmpty {
                PasteQueueHUDController.shared.hide(style: .earlyManual)
            } else {
                PasteQueueHUDController.shared.update()
            }
            notifyPasteStackStateChanged()
            log.info("Paste stack live collection disabled (items kept in queue: \(stackState.count))")
        }
    }

    // MARK: - Capture Ingestion

    func handlePasteStackCapture(_ event: PasteStackCaptureEvent) {
        guard isQueueMode && isCollectingCopies else { return }
        cancelDoneConfirmationIfNeeded()
        clearIdleReminderToastIfNeeded()
        resetIdleReminderIfCollecting()

        // Evaluate synchronous Smart Rules before enqueuing so `.ignore` secrets never enter
        // the HUD/RAM/Spotlight, `.markSensitive` items stay strictly ephemeral, and built-in
        // `.transform` rules match history without mutating the shared `event.item` reference.
        let ruleActions = SmartRuleService.shared.processItem(event.item)
        if ruleActions.contains(where: { if case .ignore = $0 { return true }; return false }) {
            handlePasteStackPrivateSkip()
            return
        }

        let isMarkedSensitive = event.item.tagId == 999
            || ruleActions.contains(where: { if case .markSensitive = $0 { return true }; return false })
        let effectiveIsEphemeral = event.isEphemeral || isMarkedSensitive

        var itemToEnqueue = event.item
        if let transformName = ruleActions.compactMap({ action -> String? in
            if case .transform(let typeName) = action { return typeName }
            return nil
        }).first,
           itemToEnqueue.pasteboardType == .string,
           let transformType = TransformType.fromStableCode(transformName) ?? TransformType(rawValue: transformName),
           let transformedText = TextTransformer.shared.transform(itemToEnqueue.searchText, type: transformType) {
            itemToEnqueue = DeckDataStore.shared.makeTransformedItem(from: itemToEnqueue, newText: transformedText)
        }

        let now = ProcessInfo.processInfo.systemUptime
        let fingerprint = Self.contentFingerprint(for: itemToEnqueue)
        if effectiveIsEphemeral,
           stackState.coalescingEntryID(for: fingerprint, now: now) == nil {
            let incomingBytes = ClipboardService.estimatedRetainedEphemeralBytes(for: itemToEnqueue)
            guard stackState.canAdmitEphemeralBytes(
                incomingBytes,
                measure: ClipboardService.estimatedRetainedEphemeralBytes(for:)
            ) else {
                log.warn("Skipped ephemeral Paste Stack item: aggregate ephemeral RAM cap reached (\(incomingBytes) bytes incoming)")
                showFooterToast(.stackFull(stackState.count))
                if DeckUserDefaults.soundEnabled {
                    NSSound.beep()
                }
                return
            }
        }

        lastListPinAlignment = (order == .oldestFirst) ? .top : .bottom
        lastRemovedViaDiscard = false

        let result = stackState.enqueue(
            payload: itemToEnqueue,
            contentFingerprint: fingerprint,
            isEphemeral: effectiveIsEphemeral,
            now: now,
            allowAdjacentCoalesce: true
        )

        switch result {
        case .inserted(let id):
            lastArrivalEntryID = id
            lastArrivalWasUndo = false
            reconcilePasteStackLifecycleObservers()
            reconcileGlobalEventTap()
            PasteQueueHUDController.shared.show()
            notifyPasteStackStateChanged()
        case .coalesced(let existingID):
            coalescePulseEntryID = existingID
            coalescePulseEpoch &+= 1
            PasteQueueHUDController.shared.update()
        case .full(let limit):
            showFooterToast(.stackFull(limit))
            if DeckUserDefaults.soundEnabled {
                NSSound.beep()
            }
        }
    }

    func handlePasteStackPrivateSkip() {
        guard isQueueMode && isCollectingCopies else { return }
        showFooterToast(.skippedPrivate)
    }

    // MARK: - Collection Lifecycle, Toasts & Stale-Session Reminder

    func activatePasteStackCollection() {
        ClipboardService.shared.setPasteStackCollecting(
            true,
            onCapture: { [weak self] event in
                self?.handlePasteStackCapture(event)
            },
            onPrivateSkip: { [weak self] in
                self?.handlePasteStackPrivateSkip()
            }
        )
        reconcilePasteStackLifecycleObservers()
        resetIdleReminderIfCollecting()
        reconcileGlobalEventTap(allowPermissionPrompt: true)
    }

    func deactivatePasteStackCollection() {
        isCollectingCopies = false
        cancelCopySelectionTask()
        ClipboardService.shared.setPasteStackCollecting(false, onCapture: nil, onPrivateSkip: nil)
        cancelIdleReminder()
        // Keep lock/sleep observers armed while any ephemeral item still resides in RAM (`NIT-05`).
        reconcilePasteStackLifecycleObservers()
        if footerToast == .idleReminder || footerToast == .skippedPrivate {
            cancelFooterToastTimer()
            footerToast = nil
        }
        reconcileGlobalEventTap()
    }

    func clearIdleReminderToastIfNeeded() {
        if footerToast == .idleReminder {
            footerToast = nil
        }
    }

    var shouldCloseOnSystemLifecycleEvent: Bool {
        isCollectingCopies
            || hasEphemeralContent
            || isPasteDeliveryInFlight
            || (isQueueMode && DeckUserDefaults.securityModeEnabled)
    }

    func reconcilePasteStackLifecycleObservers() {
        if shouldCloseOnSystemLifecycleEvent {
            observePasteStackLifecycle()
        } else {
            removePasteStackLifecycleObservers()
        }
    }

    func ensureAccessibilityPermissionForPasteStack() -> Bool {
        #if DEBUG
        if MemOptIsolation.isActive { return true }
        #endif
        guard AXIsProcessTrusted() else {
            AccessibilityPermission.ask()
            return false
        }
        return true
    }

    func cancelDoneConfirmationWorkItemOnly() {
        doneConfirmationWorkItem?.cancel()
        doneConfirmationWorkItem = nil
    }

    func cancelDoneConfirmationIfNeeded() {
        cancelDoneConfirmationWorkItemOnly()
        isShowingDoneConfirmation = false
    }

    func showFooterToast(_ toast: PasteQueueFooterToast) {
        cancelFooterToastTimer()
        footerToast = toast
        PasteQueueHUDController.shared.update()

        guard toast != .idleReminder else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.footerToast == toast else { return }
            self.footerToast = nil
            self.footerToastWorkItem = nil
            PasteQueueHUDController.shared.update()
        }
        footerToastWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.footerToastDuration, execute: work)
    }

    func cancelFooterToastTimer() {
        footerToastWorkItem?.cancel()
        footerToastWorkItem = nil
    }

    func resetIdleReminderIfCollecting() {
        cancelIdleReminder()
        guard isCollectingCopies else { return }

        #if DEBUG
        if MemOptIsolation.isActive { return }
        #endif

        let work = DispatchWorkItem { [weak self] in
            guard let self, self.isCollectingCopies else { return }
            self.staleSessionWorkItem = nil
            self.showFooterToast(.idleReminder)
        }
        staleSessionWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.staleSessionReminderInterval, execute: work)
    }

    func cancelIdleReminder() {
        staleSessionWorkItem?.cancel()
        staleSessionWorkItem = nil
    }

    func observePasteStackLifecycle() {
        guard pasteStackLifecycleObservers.isEmpty else { return }

        // All observers below are delivered on `queue: .main`; purge synchronously inside the
        // notification callback so ephemeral RAM is wiped before sleep/lock/termination completes.
        let closeImmediately: @Sendable (Notification) -> Void = { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.shouldCloseOnSystemLifecycleEvent else { return }
                self.closeQueue(style: .immediate)
            }
        }

        let workspaceCenter = NSWorkspace.shared.notificationCenter
        pasteStackLifecycleObservers.append(
            workspaceCenter.addObserver(
                forName: NSWorkspace.sessionDidResignActiveNotification,
                object: nil,
                queue: .main,
                using: closeImmediately
            )
        )
        pasteStackLifecycleObservers.append(
            workspaceCenter.addObserver(
                forName: NSWorkspace.screensDidSleepNotification,
                object: nil,
                queue: .main,
                using: closeImmediately
            )
        )
        pasteStackLifecycleObservers.append(
            workspaceCenter.addObserver(
                forName: NSWorkspace.willSleepNotification,
                object: nil,
                queue: .main,
                using: closeImmediately
            )
        )
        pasteStackLifecycleObservers.append(
            DistributedNotificationCenter.default().addObserver(
                forName: Notification.Name("com.apple.screenIsLocked"),
                object: nil,
                queue: .main,
                using: closeImmediately
            )
        )
        pasteStackLifecycleObservers.append(
            NotificationCenter.default.addObserver(
                forName: NSApplication.willTerminateNotification,
                object: nil,
                queue: .main,
                using: closeImmediately
            )
        )
    }

    func removePasteStackLifecycleObservers() {
        guard !pasteStackLifecycleObservers.isEmpty else { return }
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        let distributedCenter = DistributedNotificationCenter.default()
        for token in pasteStackLifecycleObservers {
            workspaceCenter.removeObserver(token)
            distributedCenter.removeObserver(token)
            NotificationCenter.default.removeObserver(token)
        }
        pasteStackLifecycleObservers.removeAll()
    }

    func notifyPasteStackStateChanged() {
        NotificationCenter.default.post(name: .pasteStackStateChanged, object: nil)
    }

    static func contentFingerprint(for item: ClipboardItem) -> String {
        if !item.uniqueId.isEmpty {
            return item.uniqueId
        }
        return item.searchText
    }

    static func isTextCompatibleForPasteAll(_ item: ClipboardItem) -> Bool {
        // Never touch `isSearchTextComplete` here because `canPasteAllText` is evaluated on every
        // HUD render and reading it would synchronously hydrate deferred SQLite rows on MainActor.
        // `ClipboardService.pasteJoinedPlainText` still verifies completeness at actual paste time.
        guard !item.isUnsupported else { return false }
        switch item.itemType {
        case .text, .richText, .code, .url, .color:
            return true
        case .image, .file:
            return false
        }
    }
}
