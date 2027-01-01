// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import AudioToolbox

extension ClipboardService {
    @MainActor
    func shutdown() {
        setPasteStackCollecting(false, onCapture: nil, onPrivateSkip: nil)
        stopListening()
        if let powerStateObserver {
            NotificationCenter.default.removeObserver(powerStateObserver)
            self.powerStateObserver = nil
        }
        if let appActivationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(appActivationObserver)
            self.appActivationObserver = nil
        }
        pauseTimer?.invalidate()
        pauseTimer = nil
        if copySoundID != 0 {
            AudioServicesDisposeSystemSoundID(copySoundID)
            copySoundID = 0
            copySoundLoaded = false
        }
    }

    func setupAppActivationTracking() {
        noteActivation(of: NSWorkspace.shared.frontmostApplication)
        appActivationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated { self?.noteActivation(of: app) }
        }
    }

    private func noteActivation(of app: NSRunningApplication?) {
        guard let app, app.bundleIdentifier != Bundle.main.bundleIdentifier, !Self.isScreenshotTool(app) else { return }
        lastContentApplication = app
    }

    private static let screenshotToolKeywords = [
        "snipaste", "pixpin", "cleanshot", "shottr", "ishot", "xnip", "screencaptureui"
    ]

    private static func isScreenshotTool(_ app: NSRunningApplication) -> Bool {
        if let bundleId = app.bundleIdentifier,
           screenshotToolKeywords.contains(where: { bundleId.range(of: $0, options: .caseInsensitive) != nil }) {
            return true
        }
        if let name = app.localizedName,
           screenshotToolKeywords.contains(where: { name.range(of: $0, options: .caseInsensitive) != nil }) {
            return true
        }
        return false
    }

    /// Screenshot tools bring themselves to the front while capturing; attribute the image to the app that was in use before the capture (#189).
    func attributedSourceApplication(
        _ app: NSRunningApplication?,
        pasteboardTypes: [NSPasteboard.PasteboardType]? = nil
    ) -> NSRunningApplication? {
        guard let app, Self.isScreenshotTool(app),
              let types = pasteboardTypes ?? pasteboard.types,
              types.contains(where: { $0.isImage() }),
              let previous = lastContentApplication,
              !previous.isTerminated else {
            return app
        }
        return previous
    }

    func setupPowerStateMonitoring() {
        powerStateObserver = NotificationCenter.default.addObserver(
            forName: .NSProcessInfoPowerStateDidChange,
            object: ProcessInfo.processInfo,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.updatePowerState()
            }
        }
        isLowPowerModeEnabled = ProcessInfo.processInfo.isLowPowerModeEnabled
    }

    @MainActor
    private func updatePowerState() {
        isLowPowerModeEnabled = ProcessInfo.processInfo.isLowPowerModeEnabled
    }

    func setupPauseTimer() {
        if let endTime = DeckUserDefaults.pauseEndTime, Date() < endTime {
            schedulePauseTimer(until: endTime)
        } else if DeckUserDefaults.pauseEndTime != nil {
            resumeRecording()
        }
    }

    private func schedulePauseTimer(until endTime: Date) {
        pauseTimer?.invalidate()
        let interval = endTime.timeIntervalSinceNow
        guard interval > 0 else {
            resumeRecording()
            return
        }
        pauseTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.resumeRecording()
            }
        }
    }

    // MARK: - Pause Control

    func pauseRecording() {
        // Record the current changeCount so content copied while paused is not recorded as new on resume.
        changeCount = pasteboard.changeCount
        // Clear any leftover timed-pause timer so indefinite pause is never silently auto-resumed (CL-05).
        pauseTimer?.invalidate()
        pauseTimer = nil
        DeckUserDefaults.pauseEndTime = nil
        isPaused = true
        // No fallback polling or global key monitor is needed while paused; stopping them sharply cuts CPU wakeups.
        stopListening()
        if isPasteStackCollecting {
            startPausedPasteStackPollingIfNeeded()
        }
        log.info("Clipboard recording paused")
    }

    func pauseRecording(for duration: TimeInterval) {
        // Same as above: snapshot changeCount first.
        changeCount = pasteboard.changeCount
        let endTime = Date().addingTimeInterval(duration)
        DeckUserDefaults.pauseEndTime = endTime
        isPaused = true
        schedulePauseTimer(until: endTime)
        stopListening()
        if isPasteStackCollecting {
            startPausedPasteStackPollingIfNeeded()
        }
        log.info("Clipboard recording paused for \(Int(duration / 60)) minutes")
    }

    func resumeRecording() {
        // Align with the system pasteboard generation so copies made while paused are not recorded as new changes after resume.
        stopPausedPasteStackPolling()
        changeCount = pasteboard.changeCount
        isPaused = false
        startListening()
        log.info("Clipboard recording resumed")
    }

    /// What a text is copied out of, which says where the copy belongs.
    enum CopyOrigin: Equatable {
        /// An item of the history, which the copy joins.
        case history
        /// An item of the Paste Stack. Like any other copy, one of a part of it joins the stack while that collects copies. What
        /// is in no history stays out of it in part as well.
        case pasteStack(isEphemeral: Bool)
    }

    @MainActor
    @discardableResult
    func copyPlainTextFromDeck(_ text: String, sourceItem: ClipboardItem? = nil, from origin: CopyOrigin = .history) -> Bool {
        let isEphemeral = origin == .pasteStack(isEphemeral: true)
        let revision = pasteboard.clearContents()
        let didWrite = pasteboard.setString(text, forType: .string)
        guard didWrite else { return false }

        // Mark this as a Deck-originated pasteboard write so the poller does not re-parse it; the item is written to history directly below,
        // which records it without redoing type detection and semantic-vector generation.
        _ = markPasteboardWrite(startedAt: revision, transient: isEphemeral)
        changeCount = pasteboard.changeCount
        lastPastedItem = nil
        lastPastedChangeCount = pasteboard.changeCount

        let sourceApp = sourceItem == nil ? getSourceApplication() : nil
        let data = Data(text.utf8)
        let derivedItem = ClipboardItem(
            pasteboardType: .string,
            data: data,
            previewData: nil,
            timestamp: Int64(Date().timeIntervalSince1970),
            appPath: sourceItem?.appPath ?? sourceApp?.bundleURL?.path ?? "",
            appName: sourceItem?.appName ?? sourceApp?.localizedName ?? "",
            customTitle: sourceItem?.customTitle,
            sourceAnchor: sourceItem?.sourceAnchor,
            searchText: text,
            contentLength: text.utf16.count,
            tagId: -1,
            itemType: .text
        )
        if !isEphemeral {
            DeckDataStore.shared.addParsedItemWithRules(
                derivedItem,
                shouldScheduleSemanticEmbedding: false
            )
        }
        if origin != .history {
            onPasteStackCapture?(PasteStackCaptureEvent(item: derivedItem, isEphemeral: isEphemeral, changeCount: changeCount))
        }
        return true
    }
    
    /// Copies the text that was recognized in an image, all of it or the given part. It is in the history at once and
    /// comes from the app that the image came from.
    @MainActor
    func copyRecognizedText(_ part: String? = nil, of image: ClipboardItem, from origin: CopyOrigin = .history) {
        let text = (part ?? image.ocrTextForImage ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, copyPlainTextFromDeck(text, sourceItem: image, from: origin) else { return }
        playLocalCopyFeedback()
    }

    func ensureCopySoundLoaded() {
        guard !copySoundLoaded else { return }
        copySoundLoaded = true
        let soundURL = Bundle.main.url(forResource: "copy", withExtension: "aiff")
            ?? Bundle.main.url(forResource: "Pop", withExtension: "aiff")
            ?? URL(fileURLWithPath: "/System/Library/Sounds/Pop.aiff")
        var soundID: SystemSoundID = 0
        if AudioServicesCreateSystemSoundID(soundURL as CFURL, &soundID) == kAudioServicesNoError {
            copySoundID = soundID
        }
    }

    @MainActor
    func playLocalCopyFeedback() {
        guard DeckUserDefaults.soundEnabled else { return }
        localCopyFeedbackChangeCount = pasteboard.changeCount
        playSound()
    }

    @MainActor
    static func shouldAvoidSynchronousUniversalClipboardRead() -> Bool {
        shared.isSynchronousUniversalClipboardReadQuarantined()
    }

    nonisolated static func pasteboardHasUniversalClipboardMarker(_ pasteboard: NSPasteboard = .general) -> Bool {
        pasteboard.types?.contains(.universalClipboard) == true
    }

    nonisolated static func pasteboardHasUniversalClipboardMarker(in types: [NSPasteboard.PasteboardType]) -> Bool {
        types.contains(.universalClipboard)
    }

    @MainActor
    private func quarantineUniversalClipboardRead(changeCount currentChangeCount: Int) {
        let now = ProcessInfo.processInfo.systemUptime
        let previous = universalClipboardReadQuarantine
        // Do not renew for the same generation, or polling would keep the quarantine from ever expiring.
        guard previous?.changeCount != currentChangeCount else { return }
        let reset = DeckDataStore.shared.historyResetSerial
        universalClipboardReadQuarantine = (
            changeCount: currentChangeCount,
            firstSeenUptime: now,
            expiresAtUptime: now + universalClipboardReadQuarantineDuration,
            reset: reset
        )
        // A phone can have saved this copy in its keyboard inbox. Ask over Deck's own channels
        // once per generation, without asking Continuity to bring the content.
        if pasteboard.name == .general, !pasteboardHasSensitiveMarker(), !pasteboardHasPrivacyMarker() {
            NotificationCenter.default.post(name: .remoteClipboardDetected, object: nil)
        }
        // Another app can fulfil a promise without changing the generation. Recheck only its
        // metadata, a bounded number of times, while this capture is still wanted.
        let pause = recordingPauseGeneration
        for delay in [universalClipboardTextCaptureGrace, 6, universalClipboardReadQuarantineDuration, universalClipboardReadQuarantineDuration + 5] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay + 0.1) { [weak self] in
                Task { @MainActor in
                    guard let self, self.universalClipboardFetch?.state != .underWay,
                          !self.isPaused, !self.isHandedOver, self.recordingPauseGeneration == pause,
                          DeckDataStore.shared.historyResetSerial == reset, self.pasteboard.changeCount == currentChangeCount else { return }
                    if self.universalClipboardUnrecorded == currentChangeCount, self.universalClipboardFetch?.state == .notAsked,
                       self.universalClipboardFetch?.changeCount == currentChangeCount, !self.discardsUniversalClipboardUnread() {
                        self.universalClipboardFetch = nil
                        _ = self.hasFetchedUniversalClipboard(changeCount: currentChangeCount)
                    } else {
                        await self.checkForChangesIfPasteboardChanged()
                    }
                }
            }
        }

        log.warn(
            "Universal Clipboard remote generation detected; " +
            "skipping Deck synchronous pasteboard reads for changeCount=\(currentChangeCount) " +
            "for up to \(Int(universalClipboardReadQuarantineDuration))s"
        )
    }

    /// Give Handoff time to settle before looking for data that is already here (#173).
    @MainActor
    func shouldDeferUniversalClipboardCapture(
        changeCount currentChangeCount: Int,
        pasteboardTypes: [NSPasteboard.PasteboardType]? = nil
    ) -> Bool {
        // A reset can also happen during the grace period, before the first worker starts.
        if let quarantine = universalClipboardReadQuarantine, quarantine.changeCount == currentChangeCount,
           quarantine.reset != DeckDataStore.shared.historyResetSerial {
            unpopulatedPasteboardChangeCount = nil
            changeCount = currentChangeCount
            return true
        }
        let resolvedTypes = pasteboardTypes ?? (pasteboard.types ?? [])
        guard Self.pasteboardHasUniversalClipboardMarker(in: resolvedTypes) else { return false }
        if let fetch = universalClipboardFetch, fetch.changeCount == currentChangeCount, fetch.state == .here || fetch.state == .givenUp { return false }
        quarantineUniversalClipboardRead(changeCount: currentChangeCount)
        guard let quarantine = universalClipboardReadQuarantine,
              quarantine.changeCount == currentChangeCount else { return true }

        let now = ProcessInfo.processInfo.systemUptime
        if now >= quarantine.expiresAtUptime { return false }

        let isTextOnly = resolvedTypes.contains(.string) && !resolvedTypes.contains(where: { $0.isImage() || $0.isFile() })
        return !(isTextOnly && now - quarantine.firstSeenUptime >= universalClipboardTextCaptureGrace)
    }

    @MainActor
    func clearUniversalClipboardReadQuarantineIfStale() {
        guard let quarantine = universalClipboardReadQuarantine else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if (now >= quarantine.expiresAtUptime && changeCount == quarantine.changeCount) ||
            pasteboard.changeCount != quarantine.changeCount ||
            !Self.pasteboardHasUniversalClipboardMarker(pasteboard) {
            universalClipboardReadQuarantine = nil
        }
    }

    /// Whatever the time, content from another device is read on the main thread only once it is here. The person
    /// wants to paste it, so it is asked for.
    @MainActor
    private func isSynchronousUniversalClipboardReadQuarantined() -> Bool {
        if universalClipboardFetch?.state == .underWay { return true }
        clearUniversalClipboardReadQuarantineIfStale()
        guard Self.pasteboardHasUniversalClipboardMarker(pasteboard) else { return false }
        return !hasFetchedUniversalClipboard(changeCount: pasteboard.changeCount, isAskedFor: true)
    }

    /// Whether the pasteboard holds content from another device that is not here.
    func isWaitingForUniversalClipboard(_ pasteboard: NSPasteboard) -> Bool {
        if universalClipboardFetch?.state == .underWay { return true }
        guard Self.pasteboardHasUniversalClipboardMarker(pasteboard) else { return false }
        guard let fetch = universalClipboardFetch, fetch.changeCount == pasteboard.changeCount else { return true }
        return fetch.state != .here
    }

    /// Inspects the promises on a thread of its own. Only an explicit paste may request a promise:
    /// even one automatic request can block the system pasteboard for every app on the Mac.
    ///
    /// An answer that takes long ends it, and Deck asks for none by itself for a week. What came late is here all
    /// the same. What did not come is given up.
    ///
    /// - Parameter isAskedFor: The person pastes. Then it is asked for also within that week.
    @MainActor
    func hasFetchedUniversalClipboard(changeCount currentChangeCount: Int, isAskedFor: Bool = false) -> Bool {
        guard universalClipboardFetch?.state != .underWay else { return false }
        let previous = universalClipboardFetch?.changeCount == currentChangeCount ? universalClipboardFetch?.state : nil
        if let previous, !isAskedFor || (previous != .notAsked && previous != .partial) {
            return previous == .here
        }
        guard isAskedFor || Date().timeIntervalSince1970 >= DeckUserDefaults.universalClipboardPausedUntil else {
            universalClipboardFetch = (currentChangeCount, .notAsked)
            return false
        }
        universalClipboardFetch = (currentChangeCount, .underWay)
        let reset = DeckDataStore.shared.historyResetSerial
        let mayAsk = isAskedFor && previous != .partial
        let limit = universalClipboardAnswerLimit
        let pasteboardName = pasteboard.name
        let thread = Thread { [weak self] in
            guard self != nil else { return }
            let pasteboard = NSPasteboard(name: pasteboardName)
            let (state, isSlow) = Self.inspectUniversalClipboard(pasteboard, currentChangeCount, mayAsk, limit)
            Task { @MainActor [weak self] in
                let result: UniversalClipboardFetch = previous == .partial && state == .notAsked ? .partial : state
                await self?.endUniversalClipboardFetch(changeCount: currentChangeCount, state: result, isSlow: isSlow, reset: reset)
            }
        }
        thread.name = "deck.universal-clipboard"
        thread.qualityOfService = .utility
        thread.start()
        return false
    }

    nonisolated private static func inspectUniversalClipboard(
        _ pasteboard: NSPasteboard, _ count: Int, _ isAskedFor: Bool, _ limit: TimeInterval
    ) -> (UniversalClipboardFetch, Bool?) {
        guard pasteboard.changeCount == count, let items = pasteboard.pasteboardItems, !items.isEmpty else { return (.notAsked, nil) }
        var slow: Bool?
        for item in items {
            let types = item.types.filter { $0 != .universalClipboard }
            guard !types.isEmpty else { return (isAskedFor ? .givenUp : .notAsked, slow) }
            for type in types.sorted(by: { $0 == .string && $1 != .string }) {
                if DeckPrivatePasteboardEventBridge.hasLocalData(for: type, in: item) { continue }
                // A slow first result does not mean that rich text or a second item is here too.
                guard slow != true else { return (.partial, true) }
                guard isAskedFor, pasteboard.changeCount == count else { return (.notAsked, nil) }
                let start = ProcessInfo.processInfo.systemUptime
                let data = item.data(forType: type)
                slow = ProcessInfo.processInfo.systemUptime - start >= limit
                guard let data, !data.isEmpty else { return (.givenUp, slow) }
            }
        }
        return (.here, slow)
    }

    @MainActor
    /// - Parameter isSlow: Nil when nothing was asked for.
    private func endUniversalClipboardFetch(changeCount fetched: Int, state: UniversalClipboardFetch, isSlow: Bool?, reset: UInt64) async {
        if isSlow == true {
            DeckUserDefaults.universalClipboardPausedUntil = Date().timeIntervalSince1970 + universalClipboardPause
            await log.warn("The clipboard of another device took more than \(Int(universalClipboardAnswerLimit)) s. Deck asks for none by itself for a week.")
        } else if isSlow == false, state == .here {
            DeckUserDefaults.universalClipboardPausedUntil = 0
        }
        if universalClipboardFetch?.changeCount == fetched { universalClipboardFetch = (fetched, state) }
        // Deck did not ask for it by itself and counted it as seen. The person pasted it, it is here, and it is
        // recorded like any other copy. What counts as seen for another reason, as a copy made while recording
        // was paused, stays out.
        if DeckDataStore.shared.historyResetSerial != reset {
            // A reset during the first inspection consumes this copy, never a newer one.
            if pasteboard.changeCount == fetched { changeCount = fetched }
        } else if state == .here, universalClipboardUnrecorded == fetched, changeCount == fetched, pasteboard.changeCount == fetched {
            (universalClipboardUnrecorded, changeCount) = (nil, fetched - 1)
        }
        await checkForChanges()
    }

    /// Whether Deck records nothing of this clipboard of another device, whatever it holds. Its types say so, and
    /// it is not asked for.
    @MainActor
    func discardsUniversalClipboardUnread(pasteboardTypes: [NSPasteboard.PasteboardType]? = nil) -> Bool {
        if pasteboardHasPrivacyMarker(in: pasteboardTypes), pasteboard.name == .general,
           DeckPrivatePasteboardEventBridge.generalPasteboardShouldExcludeFromHistory() { return true }
        return DeckUserDefaults.ignoreSensitiveContent && pasteboardHasSensitiveMarker(in: pasteboardTypes)
    }
}
