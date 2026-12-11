// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import AudioToolbox

extension ClipboardService {
    @MainActor
    func shutdown() {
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
        appActivationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else {
                return
            }
            MainActor.assumeIsolated {
                guard app.bundleIdentifier != Bundle.main.bundleIdentifier,
                      !Self.isScreenshotTool(app) else { return }
                self?.lastContentApplication = app
            }
        }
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
        log.info("Clipboard recording paused for \(Int(duration / 60)) minutes")
    }

    func resumeRecording() {
        // Align with the system pasteboard generation so copies made while paused are not recorded as new changes after resume.
        changeCount = pasteboard.changeCount
        isPaused = false
        startListening()
        log.info("Clipboard recording resumed")
    }

    @MainActor
    @discardableResult
    func copyPlainTextFromDeck(_ text: String, sourceItem: ClipboardItem? = nil) -> Bool {
        pasteboard.clearContents()
        let didWrite = pasteboard.setString(text, forType: .string)
        guard didWrite else { return false }

        // Mark this as a Deck-originated pasteboard write so the poller does not re-parse it; the item is written to history directly below,
        // which records it without redoing type detection and semantic-vector generation.
        _ = pasteboard.setData(Data([1]), forType: deckPasteboardType)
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
            contentLength: data.count,
            tagId: -1,
            itemType: .text
        )
        DeckDataStore.shared.addParsedItemWithRules(
            derivedItem,
            shouldScheduleSemanticEmbedding: false
        )
        return true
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
        universalClipboardReadQuarantine = (
            changeCount: currentChangeCount,
            firstSeenUptime: now,
            expiresAtUptime: now + universalClipboardReadQuarantineDuration
        )
        // In event-driven mode the fallback poll is sparse, so re-check once after the grace period and once after the quarantine expires.
        for delay in [universalClipboardTextCaptureGrace, universalClipboardReadQuarantineDuration] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay + 0.1) { [weak self] in
                Task { @MainActor in
                    await self?.checkForChangesIfPasteboardChanged()
                }
            }
        }

        log.warn(
            "Universal Clipboard remote generation detected; " +
            "skipping Deck synchronous pasteboard reads for changeCount=\(currentChangeCount) " +
            "for up to \(Int(universalClipboardReadQuarantineDuration))s"
        )
    }

    /// Handoff content is quarantined first so a synchronous read cannot block the main thread; plain text is recorded after the grace period, or after the quarantine expires (#173).
    @MainActor
    func shouldDeferUniversalClipboardCapture(
        changeCount currentChangeCount: Int,
        pasteboardTypes: [NSPasteboard.PasteboardType]? = nil
    ) -> Bool {
        let resolvedTypes = pasteboardTypes ?? (pasteboard.types ?? [])
        guard Self.pasteboardHasUniversalClipboardMarker(in: resolvedTypes) else { return false }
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
        if now >= quarantine.expiresAtUptime ||
            pasteboard.changeCount != quarantine.changeCount ||
            !Self.pasteboardHasUniversalClipboardMarker(pasteboard) {
            universalClipboardReadQuarantine = nil
        }
    }

    /// Whatever the time, content from another device is read on the main thread only once it is here. The person
    /// wants to paste it, so it is asked for.
    @MainActor
    private func isSynchronousUniversalClipboardReadQuarantined() -> Bool {
        clearUniversalClipboardReadQuarantineIfStale()
        guard Self.pasteboardHasUniversalClipboardMarker(pasteboard) else { return false }
        return !hasFetchedUniversalClipboard(changeCount: pasteboard.changeCount, isAskedFor: true)
    }

    /// Whether the pasteboard holds content from another device that is not here.
    func isWaitingForUniversalClipboard(_ pasteboard: NSPasteboard) -> Bool {
        guard Self.pasteboardHasUniversalClipboardMarker(pasteboard) else { return false }
        guard let fetch = universalClipboardFetch, fetch.changeCount == pasteboard.changeCount else { return true }
        return fetch.state != .here
    }

    /// Asks for the content from another device on a thread of its own, once for a generation, and checks the
    /// pasteboard again when it is here. Returns whether it is here already.
    ///
    /// An answer that takes long ends it, and Deck asks for none by itself for a week. What came late is here all
    /// the same. What did not come is given up.
    ///
    /// - Parameter isAskedFor: The person pastes. Then it is asked for also within that week.
    @MainActor
    func hasFetchedUniversalClipboard(changeCount currentChangeCount: Int, isAskedFor: Bool = false) -> Bool {
        if let fetch = universalClipboardFetch {
            if fetch.changeCount == currentChangeCount, !(fetch.state == .notAsked && isAskedFor) { return fetch.state == .here }
            guard fetch.state != .underWay else { return false }
        }
        guard isAskedFor || Date().timeIntervalSince1970 >= DeckUserDefaults.universalClipboardPausedUntil else {
            universalClipboardFetch = (currentChangeCount, .notAsked)
            return false
        }
        universalClipboardFetch = (currentChangeCount, .underWay)
        let limit = universalClipboardAnswerLimit
        let pasteboardName = pasteboard.name
        let thread = Thread { [weak self] in
            guard self != nil else { return }
            let pasteboard = NSPasteboard(name: pasteboardName)
            // The first request brings all of it. The others only make sure, and none follows a slow one.
            var (isHere, isSlow, hasAsked) = (true, false, false)
            let item = pasteboard.pasteboardItems?.first
            let types = item?.types ?? []
            for type in types.sorted(by: { $0 == .string && $1 != .string }) where !isSlow && pasteboard.changeCount == currentChangeCount {
                let start = ProcessInfo.processInfo.systemUptime
                let data = item?.data(forType: type)
                isSlow = ProcessInfo.processInfo.systemUptime - start >= limit
                if isSlow { isHere = data != nil }
                hasAsked = true
            }
            // Another copy came first: nothing was asked for, and nothing is known of the other device.
            let isReplaced = pasteboard.changeCount != currentChangeCount
            let state: UniversalClipboardFetch = hasAsked ? (isHere ? .here : .givenUp) : isReplaced ? .notAsked : .here
            Task { @MainActor [weak self] in
                await self?.endUniversalClipboardFetch(changeCount: currentChangeCount, state: state, isSlow: hasAsked ? isSlow : nil)
            }
        }
        thread.name = "deck.universal-clipboard"
        thread.qualityOfService = .utility
        thread.start()
        return false
    }

    @MainActor
    /// - Parameter isSlow: Nil when nothing was asked for.
    private func endUniversalClipboardFetch(changeCount fetched: Int, state: UniversalClipboardFetch, isSlow: Bool?) async {
        if universalClipboardFetch?.changeCount == fetched { universalClipboardFetch = (fetched, state) }
        if isSlow == true {
            DeckUserDefaults.universalClipboardPausedUntil = Date().timeIntervalSince1970 + universalClipboardPause
            await log.warn("The clipboard of another device took more than \(Int(universalClipboardAnswerLimit)) s. Deck asks for none by itself for a week.")
        } else if isSlow == false {
            DeckUserDefaults.universalClipboardPausedUntil = 0
        }
        // Deck did not ask for it by itself and counted it as seen. The person pasted it, it is here, and it is
        // recorded like any other copy. What counts as seen for another reason, as a copy made while recording
        // was paused, stays out.
        if state == .here, universalClipboardUnrecorded == fetched, changeCount == fetched, pasteboard.changeCount == fetched {
            (universalClipboardUnrecorded, changeCount) = (nil, fetched - 1)
        }
        await checkForChanges()
    }

    /// Whether Deck records nothing of this clipboard of another device, whatever it holds. Its types say so, and
    /// it is not asked for.
    @MainActor
    func discardsUniversalClipboardUnread(pasteboardTypes: [NSPasteboard.PasteboardType]? = nil) -> Bool {
        if pasteboardHasPrivacyMarker(in: pasteboardTypes), DeckPrivatePasteboardEventBridge.generalPasteboardShouldExcludeFromHistory() { return true }
        return DeckUserDefaults.ignoreSensitiveContent && pasteboardHasSensitiveMarker(in: pasteboardTypes)
    }
}
