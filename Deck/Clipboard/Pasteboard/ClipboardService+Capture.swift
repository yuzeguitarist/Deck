// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Carbon
import CoreGraphics

extension ClipboardService {
    @MainActor
    func checkForChanges() async {
        // The worker checks for new copies when it returns. Even changeCount can block behind it.
        guard !isHandedOver, universalClipboardFetch?.state != .underWay else { return }
        if isCheckingForChanges {
            hasPendingCheckForChanges = true
            return
        }

        isCheckingForChanges = true
        defer { isCheckingForChanges = false }

        repeat {
            hasPendingCheckForChanges = false
            await checkForChangesInternal()
        } while hasPendingCheckForChanges && !isHandedOver && universalClipboardFetch?.state != .underWay
        placeReceived()
    }

    @MainActor
    private func retryUnpopulatedPasteboard(changeCount pendingChangeCount: Int) async {
        // clearContents() can notify pboard before the writer supplies its payload.
        // The subsequent write can leave changeCount unchanged.
        let trackedChangeCount = changeCount
        for delay in [20, 50, 100, 250, 500] {
            do {
                try await Task.sleep(for: .milliseconds(delay))
            } catch {
                return
            }

            guard universalClipboardFetch?.state != .underWay else { return }
            if (isPaused && !isPasteStackCollecting) || changeCount != trackedChangeCount || pasteboard.changeCount != pendingChangeCount ||
                Self.pasteboardHasUniversalClipboardMarker(pasteboard) ||
                pasteboard.pasteboardItems?.first?.types.isEmpty == false {
                hasPendingCheckForChanges = true
                return
            }
        }

        // Stop fast retries for an intentional clear. The existing watchdog can
        // still capture a writer that finishes after this window.
        unpopulatedPasteboardChangeCount = pendingChangeCount
        changeCount = pendingChangeCount
        adjustPollInterval(success: true)
    }

    @MainActor
    private func checkForChangesInternal() async {
        let isPausedEphemeralOnly = isPaused && isPasteStackCollecting
        guard !isPaused || isPausedEphemeralOnly else {
            unpopulatedPasteboardChangeCount = nil
            changeCount = pasteboard.changeCount
            return
        }

        let currentChangeCount = pasteboard.changeCount
        noteContents(currentChangeCount)
        let trackedChangeCountBeforeCapture = changeCount
        let isLateWrite = unpopulatedPasteboardChangeCount == currentChangeCount &&
            pasteboard.types?.isEmpty == false
        guard currentChangeCount != trackedChangeCountBeforeCapture || isLateWrite else {
            clearUniversalClipboardReadQuarantineIfStale()
            adjustPollInterval(success: false)
            return
        }

        let dataStore = DeckDataStore.shared
        let resetSerial = dataStore.historyResetSerial
        let pauseGeneration = recordingPauseGeneration
        var captureChangeCount = currentChangeCount

        func captureStillActive() -> Bool {
            if isPausedEphemeralOnly {
                return !isHandedOver && isPasteStackCollecting
            }
            return dataStore.historyResetSerial == resetSerial && !isHandedOver
                && SensitiveContentDetector.canCommitCapture(
                    pauseGeneration: pauseGeneration,
                    currentPauseGeneration: recordingPauseGeneration,
                    isPaused: isPaused
                )
        }

        func acknowledgeCapture() {
            // Preserve any explicit acknowledgment by pause/resume or a Deck write.
            if changeCount == trackedChangeCountBeforeCapture || changeCount == currentChangeCount {
                changeCount = captureChangeCount
                if !isPausedEphemeralOnly {
                    onGenerationAcknowledged?(captureChangeCount)
                }
            }
            if (!isPaused || isPasteStackCollecting), !isHandedOver, pasteboard.changeCount != changeCount {
                hasPendingCheckForChanges = true
            }
        }

        defer {
            if dataStore.historyResetSerial != resetSerial {
                // A reset consumes this generation without saving it. A later copy can still be inspected.
                if unpopulatedPasteboardChangeCount == captureChangeCount {
                    unpopulatedPasteboardChangeCount = nil
                }
                acknowledgeCapture()
            }
        }

        let cachedTypes = pasteboard.types
        let isRemoteGeneration = cachedTypes.map { Self.pasteboardHasUniversalClipboardMarker(in: $0) } ?? false

        if shouldDeferUniversalClipboardCapture(changeCount: currentChangeCount, pasteboardTypes: cachedTypes) {
            adjustPollInterval(success: true)
            return
        } else if !isRemoteGeneration {
            universalClipboardReadQuarantine = nil
        } else if discardsUniversalClipboardUnread(pasteboardTypes: cachedTypes) {
            unpopulatedPasteboardChangeCount = nil
            changeCount = currentChangeCount
            adjustPollInterval(success: true)
            if shouldDeliverToPasteStack(changeCount: currentChangeCount),
               DeckUserDefaults.ignoreSensitiveContent,
               pasteboardHasSensitiveMarker(in: cachedTypes) {
                onPasteStackPrivateSkip?()
            }
            return
        } else if !hasFetchedUniversalClipboard(changeCount: currentChangeCount) {
            // What Deck does not ask for, or has given up, is not recorded.
            if let fetch = universalClipboardFetch, fetch.changeCount == currentChangeCount, fetch.state != .underWay {
                if fetch.state != .givenUp { universalClipboardUnrecorded = currentChangeCount }
                unpopulatedPasteboardChangeCount = nil
                changeCount = currentChangeCount
            }
            adjustPollInterval(success: true)
            return
        }
        unpopulatedPasteboardChangeCount = nil

        guard let pasteboardTypes = cachedTypes, !pasteboardTypes.isEmpty else {
            await retryUnpopulatedPasteboard(changeCount: currentChangeCount)
            return
        }

        if pasteboardTypes.contains(deckPasteboardType) {
            changeCount = currentChangeCount
            lastPastedItem = nil
            lastPastedChangeCount = nil
            adjustPollInterval(success: true)
            return
        }

        if lastPastedItem != nil {
            if let lastPastedChangeCount, currentChangeCount <= lastPastedChangeCount {
                changeCount = currentChangeCount
                adjustPollInterval(success: true)
                return
            }
            changeCount = currentChangeCount
            lastPastedItem = nil
            lastPastedChangeCount = nil
        }

        if !isPausedEphemeralOnly {
            await recordPrivatePasteboardProbeFallbackChangeIfNeeded(
                currentChangeCount: currentChangeCount,
                trackedChangeCountBeforeCapture: trackedChangeCountBeforeCapture
            )
        }
        guard captureStillActive() else { return }
        guard pasteboard.changeCount == currentChangeCount else {
            hasPendingCheckForChanges = true
            adjustPollInterval(success: false)
            return
        }

        let isAutoGenerated = pasteboardTypes.contains(autoGeneratedPasteboardType)
        let hasSensitiveMarker = pasteboardHasSensitiveMarker(in: pasteboardTypes)
        let eligibleForPasteStack = shouldDeliverToPasteStack(changeCount: currentChangeCount)

        // Match Spotlight's history filter when the private selector exists.
        // Some apps/generations are explicitly marked as "do not keep in history";
        // Deck should not defeat that system-level privacy signal.
        // Exception 1: macOS reports "do not keep in history" for all content handed off from iPhone/iPad, so honoring it
        // would keep Universal Clipboard content out of Deck forever (#173). Handoff content is skipped only if it carries a privacy marker.
        // Exception 2: When Paste Stack is actively collecting, non-concealed `_shouldExcludeFromHistory` copies (such as
        // Mimestream, which uses TransientType without ConcealedType) are admitted strictly as ephemeral RAM-only Paste Stack
        // entries — never written to SQLite/sync/disk, always replayed with TransientType, and purged on pop/close/lock.
        // Concealed password-manager markers (`ConcealedType`, `com.apple.password`, `com.apple.securetext`,
        // `com.agilebits.onepassword`) are NEVER admitted into Paste Stack even if `ignoreSensitiveContent` is off,
        // and `AutoGeneratedType` is silently skipped.
        let shouldRespectSystemExclusion = !isRemoteGeneration || pasteboardHasPrivacyMarker(in: pasteboardTypes)
        // The mark belongs to the Mac's clipboard; a check that records a clipboard of its own ignores it.
        let isSystemExcludedFromHistory = shouldRespectSystemExclusion
            && pasteboard.name == .general
            && DeckPrivatePasteboardEventBridge.generalPasteboardShouldExcludeFromHistory()
        if isSystemExcludedFromHistory && (!eligibleForPasteStack || isAutoGenerated || hasSensitiveMarker) {
            changeCount = currentChangeCount
            adjustPollInterval(success: true)
            if eligibleForPasteStack && hasSensitiveMarker && !isAutoGenerated {
                onPasteStackPrivateSkip?()
            }
            await log.debug("Pasteboard generation is excluded from system history, skipping")
            return
        }

        // Evaluate all explicit privacy / sensitive rules BEFORE ephemeral Paste Stack capture so
        // concealed password manager items and ignored apps never enter memory or the floating HUD.
        let capturingApp = getSourceApplication()
        var prefetchedPlainString: String?
        if containsSensitiveContent(
            forApp: capturingApp,
            pasteboardTypes: pasteboardTypes,
            prefetchedString: &prefetchedPlainString
        ) {
            changeCount = currentChangeCount
            adjustPollInterval(success: true)
            if eligibleForPasteStack && !isAutoGenerated {
                onPasteStackPrivateSkip?()
            }
            await log.debug("Detected sensitive content, skipping")
            return
        }

        if let capturingApp, isIgnoredApplication(capturingApp) {
            changeCount = currentChangeCount
            adjustPollInterval(success: true)
            if eligibleForPasteStack && !isAutoGenerated {
                onPasteStackPrivateSkip?()
            }
            await log.debug("Content from ignored app: \(capturingApp.localizedName ?? "Unknown")")
            return
        }

        let sourceApp = attributedSourceApplication(capturingApp, pasteboardTypes: pasteboardTypes)
        // Re-check ignored app and sensitive window title after screenshot attribution (D-2).
        if let sourceApp, sourceApp.processIdentifier != capturingApp?.processIdentifier {
            if isIgnoredApplication(sourceApp) {
                changeCount = currentChangeCount
                adjustPollInterval(success: true)
                if eligibleForPasteStack && !isAutoGenerated {
                    onPasteStackPrivateSkip?()
                }
                await log.debug("Attributed content from ignored app: \(sourceApp.localizedName ?? "Unknown")")
                return
            }
            if DeckUserDefaults.smartWindowTitleDetection && isSensitiveWindowTitle(for: sourceApp) {
                changeCount = currentChangeCount
                adjustPollInterval(success: true)
                if eligibleForPasteStack && !isAutoGenerated {
                    onPasteStackPrivateSkip?()
                }
                await log.debug("Attributed content from sensitive window title, skipping")
                return
            }
        }

        // Ephemeral-only capture for `_shouldExcludeFromHistory` (e.g. Mimestream) or copies made
        // while history recording is paused: parse purely in RAM and deliver ONLY to Paste Stack.
        if isSystemExcludedFromHistory || isPausedEphemeralOnly {
            // Silently ignore snippet-expander AutoGeneratedType and pre-existing stale generations;
            // unconditionally reject concealed password markers from ephemeral HUD capture.
            guard shouldDeliverToPasteStack(changeCount: currentChangeCount), !isAutoGenerated, !hasSensitiveMarker else {
                changeCount = currentChangeCount
                adjustPollInterval(success: true)
                if eligibleForPasteStack && hasSensitiveMarker && !isAutoGenerated {
                    onPasteStackPrivateSkip?()
                }
                return
            }
            guard pasteboard.changeCount == currentChangeCount else {
                hasPendingCheckForChanges = true
                adjustPollInterval(success: false)
                return
            }
            guard let pasteboardItems = pasteboard.pasteboardItems,
                  let firstItem = pasteboardItems.first,
                  !firstItem.types.isEmpty else {
                await retryUnpopulatedPasteboard(changeCount: currentChangeCount)
                return
            }
            guard let snapshot = makePasteboardSnapshot(
                sourceApp: sourceApp,
                expectedChangeCount: currentChangeCount,
                prefetchedItems: pasteboardItems,
                prefetchedPlainString: prefetchedPlainString
            ) else {
                if pasteboard.changeCount != currentChangeCount {
                    hasPendingCheckForChanges = true
                    adjustPollInterval(success: false)
                } else {
                    changeCount = currentChangeCount
                    adjustPollInterval(success: true)
                }
                return
            }

            let estimatedBytes = Self.estimatedRawSnapshotBytes(snapshot)
            guard estimatedBytes <= Self.maxEphemeralPasteStackBytes else {
                await log.warn("Skipped oversized ephemeral Paste Stack item (\(estimatedBytes) bytes)")
                acknowledgeCapture()
                adjustPollInterval(success: true)
                return
            }

            let (ephemeralPayload, ephemeralRepresentations) = await Self.parseEphemeralSnapshot(snapshot)
            guard captureStillActive(), shouldDeliverToPasteStack(changeCount: currentChangeCount) else { return }

            var ephemeralItem = ephemeralPayload.map {
                ClipboardItem(parsedPayload: $0, representationData: ephemeralRepresentations)
            } ?? makeUnsupportedItem(snapshot: snapshot, fallbackTypes: snapshot.firstItem?.types ?? [])

            var retainedBytes = Self.estimatedRetainedEphemeralBytes(for: ephemeralItem)
            if retainedBytes > Self.maxEphemeralPasteStackBytes,
               ephemeralRepresentations != nil,
               let ephemeralPayload {
                // Drop auxiliary multi-format representations first so a primary payload under 50 MB still fits.
                ephemeralItem = ClipboardItem(parsedPayload: ephemeralPayload, representationData: nil)
                retainedBytes = Self.estimatedRetainedEphemeralBytes(for: ephemeralItem)
            }

            guard retainedBytes <= Self.maxEphemeralPasteStackBytes else {
                await log.warn("Skipped oversized parsed ephemeral Paste Stack item (\(retainedBytes) bytes)")
                acknowledgeCapture()
                adjustPollInterval(success: true)
                return
            }

            if DeckUserDefaults.soundEnabled,
               localCopyFeedbackChangeCount != snapshot.changeCount {
                self.playSound()
            }
            localCopyFeedbackChangeCount = nil

            onPasteStackCapture?(
                PasteStackCaptureEvent(
                    item: ephemeralItem,
                    isEphemeral: true,
                    changeCount: currentChangeCount
                )
            )
            acknowledgeCapture()
            adjustPollInterval(success: true)
            return
        }

        let cleanedChangeCount = DeckUserDefaults.cleanTrackingParams
            ? ClipboardLinkCleaner.cleanedChangeCount(pasteboard, changeCount: currentChangeCount)
            : nil
        if cleanedChangeCount != nil {
            prefetchedPlainString = nil
        }
        captureChangeCount = cleanedChangeCount ?? currentChangeCount
        // The privacy decision applies to the inspected generation and its verified rewrite.
        guard pasteboard.changeCount == captureChangeCount else {
            hasPendingCheckForChanges = true
            adjustPollInterval(success: false)
            return
        }

        guard let pasteboardItems = pasteboard.pasteboardItems,
              let item = pasteboardItems.first,
              !item.types.isEmpty else {
            await retryUnpopulatedPasteboard(changeCount: captureChangeCount)
            return
        }

        let capture = Diagnostics.begin(.capture)
        guard let snapshot = makePasteboardSnapshot(
            sourceApp: sourceApp,
            expectedChangeCount: captureChangeCount,
            prefetchedItems: pasteboardItems,
            prefetchedPlainString: prefetchedPlainString
        ) else {
            if pasteboard.changeCount != captureChangeCount {
                hasPendingCheckForChanges = true
                adjustPollInterval(success: false)
            } else {
                capture?.finish(.failed)
                changeCount = captureChangeCount
                adjustPollInterval(success: true)
            }
            return
        }

        // Give immediate accepted-copy feedback after snapshot consistency is verified.
        AppDelegate.shared?.triggerStatusBarPulse()
        if DeckUserDefaults.soundEnabled,
           localCopyFeedbackChangeCount != snapshot.changeCount {
            self.playSound()
        }
        localCopyFeedbackChangeCount = nil

        // Pre-resolve IDE candidate before spawning detached work so non-IDE apps avoid AX IPC
        // and avoid touching IDEAnchorService.shared entirely.
        let sourceBundleHint = snapshot.firstItem?.stringByType["org.nspasteboard.source"]
        let ideTarget = IDEAnchorService.resolveIDE(
            sourceBundleId: sourceBundleHint,
            fallbackAppBundleId: sourceApp?.bundleIdentifier
        )
        let ideTargetPID: pid_t?
        if let ideTarget {
            if let sourceApp, sourceApp.bundleIdentifier == ideTarget.bundleId {
                ideTargetPID = sourceApp.processIdentifier
            } else {
                let candidates = NSRunningApplication.runningApplications(withBundleIdentifier: ideTarget.bundleId)
                ideTargetPID = (candidates.first(where: { $0.isActive }) ?? candidates.first)?.processIdentifier
            }
        } else {
            ideTargetPID = nil
        }
        let canCaptureAnchorOffMain = ideTarget.map { $0.ide != .zed && $0.ide != .sublime } ?? false

        // Avoid waking a Swift cooperative worker thread (and its 15s idle reap wakeup) for
        // tiny single-item plain-text snapshots that parse in ~2 us inline.
        let isLightweightPlainTextSnapshot: Bool = {
            let plainTextRaw = NSPasteboard.PasteboardType.string.rawValue
            guard !canCaptureAnchorOffMain,
                  snapshot.items.count == 1,
                  let item = snapshot.firstItem,
                  item.types.count == 1,
                  item.types.first == plainTextRaw,
                  let text = item.stringByType[plainTextRaw] else {
                return false
            }
            return text.utf8.count <= 16_384
        }()

        let (parsedPayload, representationData, offMainAnchor): (ClipboardItem.ParsedPayload?, Data?, SourceAnchor?)
        if isLightweightPlainTextSnapshot {
            let payload = ClipboardItem.parseSnapshotPayload(snapshot)
            let representations = payload.flatMap {
                ClipboardRepresentations(snapshot: snapshot, primaryType: PasteboardType($0.pasteboardTypeRaw),
                                         primaryData: $0.data)?.encode()
            }
            parsedPayload = payload
            representationData = representations
            offMainAnchor = nil
        } else {
            // Snapshot NSPasteboard on MainActor, then parse rich text / thumbnails / IDE anchor off the UI actor.
            (parsedPayload, representationData, offMainAnchor) = await Task.detached(priority: .userInitiated) { [snapshot, ideTarget, ideTargetPID, canCaptureAnchorOffMain] in
                let payload = ClipboardItem.parseSnapshotPayload(snapshot)
                let representations = payload.flatMap {
                    ClipboardRepresentations(snapshot: snapshot, primaryType: PasteboardType($0.pasteboardTypeRaw),
                                             primaryData: $0.data)?.encode()
                }
                var anchor: SourceAnchor?
                if canCaptureAnchorOffMain,
                   let payload,
                   PasteboardType(payload.pasteboardTypeRaw).isText(),
                   let ideTarget,
                   let pid = ideTargetPID {
                    anchor = IDEAnchorService.captureAXAnchorOffMain(
                        pid: pid,
                        bundleId: ideTarget.bundleId,
                        ide: ideTarget.ide
                    )
                }
                return (payload, representations, anchor)
            }.value
        }

        guard captureStillActive() else { return }

        // Create item once and reuse for rule evaluation and insertion.
        var workingItem = parsedPayload.map { ClipboardItem(parsedPayload: $0, representationData: representationData) }
            ?? makeUnsupportedItem(snapshot: snapshot, fallbackTypes: snapshot.firstItem?.types ?? [])

        if let offMainAnchor, pasteboard.changeCount == snapshot.changeCount {
            workingItem.sourceAnchor = offMainAnchor
        } else if !canCaptureAnchorOffMain,
                  ideTarget != nil,
                  workingItem.pasteboardType.isText(),
                  pasteboard.changeCount == snapshot.changeCount,
                  let anchor = IDEAnchorService.shared.captureAnchor(pasteboard: pasteboard, sourceApp: sourceApp),
                  pasteboard.changeCount == snapshot.changeCount {
            workingItem.sourceAnchor = anchor
        }

        // Only the text of a single, public copy made on this Mac may be replaced by a rule.
        var writeClipboard: ((String) -> Void)?
        if workingItem.pasteboardType == .string, snapshot.items.count == 1, let original = snapshot.firstItem,
           !isRemoteGeneration, !hasSensitiveMarker, !pasteboardHasPrivacyMarker(in: pasteboardTypes) {
            writeClipboard = { [revision = snapshot.changeCount] text in
                guard captureStillActive(), self.universalClipboardFetch?.state != .underWay else { return }
                self.writeRuleText(text, replacing: original, at: revision)
            }
        }

        let shouldAttemptStegoDecode: Bool = {
            switch workingItem.itemType {
            case .image:
                return true
            case .text, .code, .richText:
                // Zero-width decode is cheap; skip unless it looks like stego.
                return SteganographyService.hasZeroWidthScalar(in: workingItem.searchText)
            default:
                return false
            }
        }()

        if shouldAttemptStegoDecode {
            stegoDecodeTask?.cancel()
            let snapshot = StegoSnapshot(
                itemType: workingItem.itemType,
                text: workingItem.searchText,
                data: workingItem.data,
                filePaths: workingItem.filePaths
            )
            let decodeTask: Task<String?, Never> = Task.detached(priority: .utility) { [snapshot] in
                await SteganographyService.decodeCopy(
                    itemType: snapshot.itemType, text: snapshot.text, data: snapshot.data, filePaths: snapshot.filePaths
                )
            }
            stegoDecodeTask = decodeTask

            if let decodedText = await decodeTask.value {
                await log.debug("Detected stego payload, decoded text item")
                // A private message never inherits permission to replace its public carrier.
                writeClipboard = nil
                workingItem = makePlainTextItem(from: workingItem, newText: decodedText)
            }
        }

        if DeckUserDefaults.smartLineBreakRemoval,
           shouldApplySmartLineBreakRemoval(workingItem, sourceApp: sourceApp) {
            let originalText = workingItem.searchText
            let cleaned = await Self.removeSmartLineBreaksOffMain(originalText)
            if cleaned != workingItem.searchText {
                workingItem = makePlainTextItem(from: workingItem, newText: cleaned)
            }
        }

        // Later copies cannot invalidate the immutable snapshot or its privacy check.
        guard captureStillActive() else { return }

        // Deliver synchronously in strict `changeCount` order before async SQLite persistence.
        // Gate on `currentChangeCount` (before any LinkCleaner rewrite) so stale pre-open items never leak in,
        // and unconditionally veto concealed password-manager markers from Paste Stack even if `ignoreSensitiveContent` is off.
        if shouldDeliverToPasteStack(changeCount: currentChangeCount), !isAutoGenerated {
            if hasSensitiveMarker {
                onPasteStackPrivateSkip?()
            } else {
                onPasteStackCapture?(
                    PasteStackCaptureEvent(
                        item: workingItem,
                        isEphemeral: false,
                        changeCount: captureChangeCount
                    )
                )
            }
        }

        capture?.finish()
        dataStore.addParsedItemWithRules(workingItem, writeClipboard: writeClipboard)
        acknowledgeCapture()
        adjustPollInterval(success: true)
    }

    @MainActor
    private func writeRuleText(_ text: String, replacing original: ClipboardItem.PasteboardSnapshot.Item, at revision: Int) {
        let replacement = NSPasteboardItem()
        guard replacement.setString(text, forType: .string),
              let backup = NSPasteboardItem(capturedTypes: original.types, dataByType: original.dataByType,
                                           stringByType: original.stringByType) else { return }
        // A successful restore is also our write and must not run the script a second time.
        for item in [replacement, backup] {
            guard item.setData(Data([1]), forType: deckPasteboardType) else { return }
        }
        guard let written = pasteboard.replaceItem(ifUnchangedSince: revision, with: replacement, backup: backup) else { return }
        changeCount = written
        lastPastedItem = nil
        lastPastedAsText = false
        lastPastedChangeCount = written
        onGenerationAcknowledged?(written)
    }

    private nonisolated static func estimatedRawSnapshotBytes(_ snapshot: ClipboardItem.PasteboardSnapshot) -> Int {
        var total = snapshot.fallbackImageData?.count ?? 0
        for item in snapshot.items {
            for data in item.dataByType.values {
                total += data.count
            }
            for (type, string) in item.stringByType where item.dataByType[type] == nil {
                total += string.utf8.count
            }
        }
        return total
    }

    private static func parseEphemeralSnapshot(
        _ snapshot: ClipboardItem.PasteboardSnapshot
    ) async -> (ClipboardItem.ParsedPayload?, Data?) {
        let plainTextRaw = NSPasteboard.PasteboardType.string.rawValue
        let isLightweightPlainText: Bool = {
            guard snapshot.items.count == 1,
                  let item = snapshot.firstItem,
                  item.types.count == 1,
                  item.types.first == plainTextRaw,
                  let text = item.stringByType[plainTextRaw] else {
                return false
            }
            return text.utf8.count <= 16_384
        }()

        if isLightweightPlainText {
            let payload = ClipboardItem.parseSnapshotPayload(snapshot)
            let representations = payload.flatMap {
                ClipboardRepresentations(
                    snapshot: snapshot,
                    primaryType: PasteboardType($0.pasteboardTypeRaw),
                    primaryData: $0.data
                )?.encode()
            }
            return (payload, representations)
        }

        return await Task.detached(priority: .userInitiated) { [snapshot] in
            let payload = ClipboardItem.parseSnapshotPayload(snapshot)
            let representations = payload.flatMap {
                ClipboardRepresentations(
                    snapshot: snapshot,
                    primaryType: PasteboardType($0.pasteboardTypeRaw),
                    primaryData: $0.data
                )?.encode()
            }
            return (payload, representations)
        }.value
    }

    /// Estimates the actual in-RAM footprint retained by an ephemeral Paste Stack item
    /// (accounting for shared-string storage, auxiliary pasteboard representations, and preview thumbnails).
    static func estimatedRetainedEphemeralBytes(for item: ClipboardItem) -> Int {
        let primaryBytes = item.inlineDataIsSearchText
            ? item.listText.utf8.count
            : (item.inlineData.count + item.listText.utf8.count)
        let representationBytes = item.inlineRepresentationData?.count ?? 0
        let previewBytes = item.previewData?.count ?? 0
        return primaryBytes + representationBytes + previewBytes
    }

    func isIgnoredApplication(_ app: NSRunningApplication) -> Bool {
        DeckUserDefaults.ignoredApps.contains { ignored in
            if let bundleId = ignored.bundleIdentifier,
               bundleId == app.bundleIdentifier {
                return true
            }
            return ignored.path == app.bundleURL?.path
        }
    }

    private static let lineBreakRemovalBundleIds: Set<String> = [
        "com.apple.Preview",
        "com.adobe.Reader",
        "com.adobe.Acrobat.Pro",
        "com.readdle.PDFExpert-Mac",
        "com.google.Chrome",
        "com.google.Chrome.beta",
        "com.google.Chrome.canary",
        "com.apple.Safari",
        "com.apple.SafariTechnologyPreview",
        "org.mozilla.firefox",
        "org.mozilla.firefoxdeveloperedition",
        "com.microsoft.edgemac",
        "com.brave.Browser",
        "com.brave.Browser.Beta",
        "com.vivaldi.Vivaldi",
        "org.chromium.Chromium",
        "company.thebrowser.Browser",
        "com.opera.Opera",
        "com.operasoftware.OperaGX",
        "com.openai.atlas"
    ]

    private static let lineBreakRemovalKeywords: [String] = [
        "preview",
        "adobe",
        "acrobat",
        "pdf",
        "safari",
        "chrome",
        "chromium",
        "firefox",
        "edge",
        "brave",
        "vivaldi",
        "arc",
        "opera",
        "atlas"
    ]

    private func shouldApplySmartLineBreakRemoval(_ item: ClipboardItem, sourceApp: NSRunningApplication?) -> Bool {
        guard item.itemType == .text else { return false }
        guard CharacterIndexedText.containsLineFeed(item.searchText) else { return false }

        let bundleId = sourceApp?.bundleIdentifier ?? ""
        if Self.lineBreakRemovalBundleIds.contains(bundleId) {
            return true
        }

        let name = (sourceApp?.localizedName ?? item.appName).lowercased()
        if Self.lineBreakRemovalKeywords.contains(where: { name.contains($0) }) {
            return true
        }

        let path = (sourceApp?.bundleURL?.lastPathComponent ?? item.appPath).lowercased()
        return Self.lineBreakRemovalKeywords.contains(where: { path.contains($0) })
    }

    private func makePlainTextItem(from item: ClipboardItem, newText: String) -> ClipboardItem {
        let utf16View = newText.utf16
        let utf16Length = utf16View.count
        let previewString: String
        if utf16Length > 250 {
            let endIndex = utf16View.index(utf16View.startIndex, offsetBy: 250)
            previewString = String(utf16View[..<endIndex]) ?? String(newText.prefix(250))
        } else {
            previewString = newText
        }
        let previewData = Data(previewString.utf8)

        return ClipboardItem(
            pasteboardType: .string,
            data: Data(newText.utf8),
            previewData: previewData,
            timestamp: item.timestamp,
            appPath: item.appPath,
            appName: item.appName,
            sourceAnchor: item.sourceAnchor,
            searchText: newText,
            contentLength: utf16Length,
            tagId: item.tagId,
            isTemporary: item.isTemporary,
            receivedFromLAN: item.receivedFromLAN,
            id: item.id,
            uniqueId: nil,
            blobPath: item.blobPath
        )
    }
}
