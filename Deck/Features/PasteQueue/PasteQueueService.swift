// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Carbon

extension Notification.Name {
    static let pasteStackStateChanged = Notification.Name("pasteStackStateChanged")
}

/// Non-revealing status banner displayed inside the fixed-height HUD footer.
enum PasteQueueFooterToast: Equatable, Sendable {
    case skippedPrivate
    case stackFull(Int)
    case idleReminder
}

/// Dismissal choreography style passed to `PasteQueueHUDController.hide(style:)`.
enum PasteQueueHUDDismissalStyle: Equatable, Sendable {
    case immediate
    case earlyManual
    case completedDone
}

@Observable
final class PasteQueueService: @unchecked Sendable {
    static let shared = PasteQueueService()
    private(set) static weak var existing: PasteQueueService?

    enum TypingPasteStopReason: String {
        case userInput
        case escapeKey
        case interruptShortcut
        case repeatedShortcut
        case deckHotKey
        case deckModifierTap
        case screenLocked
        case sessionInactive
        case systemSleep
        case appTerminating
        case safetyLimit
        case focusChanged
    }

    struct TypingPasteRuntimeState {
        var activeSessionID: UUID?
        var targetAppPID: pid_t?
        var suppressShortcutStartUntil: TimeInterval = 0
    }

    private enum PendingPasteTarget {
        case next
        case entry(UUID)
        case pasteAll
    }

    private struct PendingPasteRequest {
        let target: PendingPasteTarget
        let asPlainTextOverride: Bool?
        let triggeredByChordedShortcut: Bool
    }

    // MARK: - Unified Paste Stack / Queue State

    var stackState: PasteStackState<ClipboardItem> = PasteStackState(
        order: DeckUserDefaults.pasteStackOrder
    )
    var isQueueMode: Bool = false
    /// True while Paste Stack is actively collecting newly copied items into `stackState`.
    var isCollectingCopies: Bool = false
    /// HUD `Aa` plain-text batch toggle; resets to `false` whenever the stack closes.
    var forcePlainText: Bool = false
    var footerToast: PasteQueueFooterToast?
    var isShowingDoneConfirmation: Bool = false
    var lastArrivalEntryID: UUID?
    /// True ONLY when `lastArrivalEntryID` came from `undoLastPaste()` (independent of FIFO/LIFO order).
    var lastArrivalWasUndo: Bool = false
    var coalescePulseEntryID: UUID?
    var coalescePulseEpoch: Int = 0
    var lastListPinAlignment: PasteQueueListPinAlignment = .top
    var lastRemovedViaDiscard: Bool = false

    var isTypingPasteActive: Bool = false

    var entries: [PasteStackEntry<ClipboardItem>] { stackState.entries }
    /// Backward-compatible view of the remaining queue items in paste order (`queue[0]` is always next).
    var queue: [ClipboardItem] { stackState.entries.map(\.payload) }
    var order: PasteStackOrder { stackState.order }
    var hasNext: Bool { !stackState.isEmpty }
    var remainingCount: Int { stackState.count }
    var totalCount: Int { max(stackState.totalAddedCount, stackState.count) }
    var canUndoLastPaste: Bool { stackState.canUndoLastPop }
    var hasEphemeralContent: Bool {
        stackState.entries.contains(where: \.isEphemeral)
            || stackState.lastPoppedForUndo?.isEphemeral == true
    }

    var canPasteAllText: Bool {
        stackState.count >= 2 && stackState.entries.allSatisfy { Self.isTextCompatibleForPasteAll($0.payload) }
    }

    private var pendingNextRequestCount: Int {
        pendingPasteRequests.reduce(0) { partial, request in
            if case .next = request.target { return partial + 1 }
            return partial
        }
    }

    private var pendingSinglePasteRequestCount: Int {
        pendingPasteRequests.reduce(0) { partial, request in
            switch request.target {
            case .next, .entry:
                return partial + 1
            case .pasteAll:
                return partial
            }
        }
    }

    private var hasPendingPasteAll: Bool {
        pendingPasteRequests.contains {
            if case .pasteAll = $0.target { return true }
            return false
        }
    }

    /// True when at least one entry remains unclaimed by queued/dispatched pastes and no Paste All is queued.
    var hasUnclaimedEntriesForPaste: Bool {
        PasteStackState<ClipboardItem>.canInterceptCommandV(
            entryCount: stackState.count,
            pendingNextCount: pendingSinglePasteRequestCount + dispatchedNextPasteCount,
            hasPendingPasteAll: hasPendingPasteAll
        )
    }

    /// True ONLY when an active Paste Stack holds at least one unclaimed item and `⌘V` interception is enabled.
    var isPasteStackInterceptingCommandV: Bool {
        isQueueMode && isCollectingCopies && cachedPasteStackInterceptsCommandV && hasUnclaimedEntriesForPaste
    }

    /// Primary paste shortcut badge displayed on Row #1 (`⌘V` during Paste Stack, else `queuePasteShortcut`).
    var activePasteShortcutDisplayString: String {
        if isCollectingCopies && cachedPasteStackInterceptsCommandV {
            return "⌘V"
        }
        return cachedQueuePasteShortcut.displayString
    }

    var hudDisplayState: PasteQueueHUDDisplayState {
        if isShowingDoneConfirmation {
            return .completedDone
        }
        if !stackState.isEmpty {
            return .items(count: stackState.count)
        }
        return .emptyReady
    }

    var shouldShowHUD: Bool {
        isShowingDoneConfirmation || (isQueueMode && (isCollectingCopies || !stackState.isEmpty))
    }

    // MARK: - Internal Delivery, Timers & Lifecycle State

    @ObservationIgnored var doneConfirmationWorkItem: DispatchWorkItem?
    @ObservationIgnored var footerToastWorkItem: DispatchWorkItem?
    @ObservationIgnored var staleSessionWorkItem: DispatchWorkItem?
    @ObservationIgnored var pasteStackLifecycleObservers: [NSObjectProtocol] = []
    @ObservationIgnored private var isPasteDeliveryInFlight = false
    @ObservationIgnored private var pendingPasteRequests: [PendingPasteRequest] = []
    @ObservationIgnored private var pasteDeliveryGeneration: UInt64 = 0
    @ObservationIgnored private var pasteSessionGeneration: UInt64 = 0
    @ObservationIgnored private var dispatchedNextPasteCount: Int = 0
    @ObservationIgnored var appleScriptPasteInFlightCount: Int = 0
    @ObservationIgnored var copyTriggerGeneration: UInt64 = 0
    @ObservationIgnored var copySelectionTask: Task<Void, Never>?
    @ObservationIgnored var hasLoggedKeyDownTapCreationFailure = false

    // Uses a CGEvent tap instead of an NSEvent monitor, which is more reliable.
    // A low-frequency flagsChanged tap stays resident; a keyDown tap is attached only when a Deck shortcut might match,
    // so ordinary typing does not wake Deck on every keyDown.
    var eventTap: CFMachPort?
    var runLoopSource: CFRunLoopSource?
    var keyDownEventTap: CFMachPort?
    var keyDownRunLoopSource: CFRunLoopSource?
    var keyDownTapAutoRemoveWorkItem: DispatchWorkItem?
    var fallbackMonitor: Any?
    @ObservationIgnored var cachedVKeyCode: UInt16 = KeyCode.v
    @ObservationIgnored var cachedCKeyCode: UInt16 = KeyCode.c
    @ObservationIgnored private var inputSourceObserver: NSObjectProtocol?

    @ObservationIgnored var typingPanicEventTap: CFMachPort?
    @ObservationIgnored var typingPanicRunLoopSource: CFRunLoopSource?
    @ObservationIgnored var typingPasteLifecycleObservers: [NSObjectProtocol] = []
    @ObservationIgnored nonisolated let typingStateLock = NSLock()
    @ObservationIgnored nonisolated(unsafe) var typingRuntimeState = TypingPasteRuntimeState()
    nonisolated let typingQueue = DispatchQueue(label: "com.deck.typingPaste.queue", qos: .userInitiated)
    nonisolated let typingInterKeyDelay: TimeInterval = 0.0025
    nonisolated static let typingPasteSyntheticEventMarker: Int64 = DeckSyntheticKeyboardEvent.marker
    nonisolated static let typingPasteShortcutSuppressInterval: TimeInterval = 0.8
    nonisolated static let maxDirectTypingPasteCharacters = 5_000
    static let staleSessionReminderInterval: TimeInterval = 15 * 60
    static let footerToastDuration: TimeInterval = 1.8

    // MARK: - Hotkey Settings Cache

    /// Reading `UserDefaults` in a hot callback (global keyDown) is noticeably expensive.
    /// Key settings are cached so each keypress avoids JSON decoding and disk sync.
    var cachedTypingPasteEnabled: Bool = DeckUserDefaults.typingPasteEnabled
    var cachedTypingPasteShortcut: KeyboardShortcut = DeckUserDefaults.typingPasteShortcut
    /// Queue "paste in order" / link-card paste shortcut; empty means disabled. The panel and the capsule show this one.
    private(set) var cachedQueuePasteShortcut: KeyboardShortcut = DeckUserDefaults.queuePasteShortcut
    private(set) var cachedPasteStackInterceptsCommandV: Bool = DeckUserDefaults.pasteStackInterceptsCommandV
    @ObservationIgnored private var lastTypingPasteShortcutData: Data?
    @ObservationIgnored private var lastQueuePasteShortcutData: Data?
    @ObservationIgnored private var hasSyncedHotkeyDefaults = false
    private var userDefaultsObserver: NSObjectProtocol?

    private init() {
        Self.existing = self
        refreshKeyboardLayoutKeyCodes()
        observeKeyboardInputSourceChanges()
        refreshCachedHotkeySettings()
        observeUserDefaultsChanges()
        setupGlobalHotkey()
    }

    private func observeUserDefaultsChanges() {
        // Keep cache in sync without doing reads on every keyDown.
        userDefaultsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: UserDefaults.standard,
            queue: nil
        ) { [weak self] _ in
            // didChangeNotification is synchronous; defer one tick to avoid re-entrant
            // read/write on the same DeckUserDefaults property wrapper storage.
            DispatchQueue.main.async { [weak self] in
                self?.refreshCachedHotkeySettings()
            }
        }
    }

    private func observeKeyboardInputSourceChanges() {
        inputSourceObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refreshKeyboardLayoutKeyCodes()
            }
        }
    }

    func refreshKeyboardLayoutKeyCodes() {
        cachedVKeyCode = KeyCode.virtualKeyCode(forASCIILetter: "v", fallback: KeyCode.v)
        cachedCKeyCode = KeyCode.virtualKeyCode(forASCIILetter: "c", fallback: KeyCode.c)
    }

    private func refreshCachedHotkeySettings() {
        let newTypingEnabled = readTypingPasteEnabledFromUserDefaults()
        let newTypingData = UserDefaults.standard.data(forKey: PrefKey.typingPasteShortcut.rawValue)
        let newQueueData = UserDefaults.standard.data(forKey: PrefKey.queuePasteShortcut.rawValue)
        let newInterceptsCommandV = readPasteStackInterceptsCommandVFromUserDefaults()

        // Skip JSON decoding and event-tap reconciliation when unrelated UserDefaults keys change.
        if hasSyncedHotkeyDefaults,
           newTypingEnabled == cachedTypingPasteEnabled,
           newTypingData == lastTypingPasteShortcutData,
           newQueueData == lastQueuePasteShortcutData,
           newInterceptsCommandV == cachedPasteStackInterceptsCommandV {
            return
        }

        let interceptsChanged = cachedPasteStackInterceptsCommandV != newInterceptsCommandV
        hasSyncedHotkeyDefaults = true
        lastTypingPasteShortcutData = newTypingData
        lastQueuePasteShortcutData = newQueueData

        cachedTypingPasteEnabled = newTypingEnabled
        cachedTypingPasteShortcut = decodeTypingPasteShortcut(from: newTypingData)
        cachedQueuePasteShortcut = DeckUserDefaults.queuePasteShortcut
        cachedPasteStackInterceptsCommandV = newInterceptsCommandV
        reconcileGlobalEventTap()
        if interceptsChanged && shouldShowHUD {
            PasteQueueHUDController.shared.update()
        }
    }

    private func readTypingPasteEnabledFromUserDefaults() -> Bool {
        let key = PrefKey.typingPasteEnabled.rawValue
        if UserDefaults.standard.object(forKey: key) == nil {
            return true
        }
        return UserDefaults.standard.bool(forKey: key)
    }

    private func readPasteStackInterceptsCommandVFromUserDefaults() -> Bool {
        let key = PrefKey.pasteStackInterceptsCommandV.rawValue
        if UserDefaults.standard.object(forKey: key) == nil {
            return true
        }
        return UserDefaults.standard.bool(forKey: key)
    }

    private func decodeTypingPasteShortcut(from data: Data?) -> KeyboardShortcut {
        guard let data,
              let shortcut = try? JSONDecoder().decode(KeyboardShortcut.self, from: data),
              !shortcut.isEmpty else {
            return .defaultTypingPaste
        }
        return shortcut
    }

    func reconcileGlobalEventTap() {
        if needsGlobalEventTap {
            if eventTap == nil {
                setupGlobalHotkey()
            } else {
                reconcileKeyDownTapForCurrentShortcut()
            }
        } else {
            removeEventTap()
        }
    }

    // MARK: - Queue Management (Unified + Backward Compatible)

    func toggleQueueMode() {
        if isQueueMode {
            closeQueue(style: .earlyManual)
            return
        }

        cancelDoneConfirmationIfNeeded()
        isQueueMode = true
        isCollectingCopies = false
        forcePlainText = false
        footerToast = nil
        lastRemovedViaDiscard = false
        stackState.clear()
        reconcilePasteStackLifecycleObservers()
        reconcileGlobalEventTap()
        notifyPasteStackStateChanged()
        log.info("Paste queue mode: ON")
    }

    /// Immediately closes Paste Stack / Queue Mode, disarms taps, purges ephemeral RAM, and dismisses the HUD.
    func closeQueue(style: PasteQueueHUDDismissalStyle = .earlyManual) {
        let wasCollecting = isCollectingCopies
        cancelDoneConfirmationIfNeeded()
        cancelFooterToastTimer()
        cancelIdleReminder()
        removePasteStackLifecycleObservers()
        cancelCopySelectionTask()

        pasteSessionGeneration &+= 1
        pasteDeliveryGeneration &+= 1
        dispatchedNextPasteCount = 0
        isPasteDeliveryInFlight = false
        pendingPasteRequests.removeAll()

        isQueueMode = false
        isCollectingCopies = false
        forcePlainText = false
        isShowingDoneConfirmation = false
        footerToast = nil
        lastArrivalEntryID = nil
        lastArrivalWasUndo = false
        coalescePulseEntryID = nil
        lastRemovedViaDiscard = false
        stackState.clear()

        if wasCollecting || ClipboardService.shared.isPasteStackCollecting {
            ClipboardService.shared.setPasteStackCollecting(false, onCapture: nil, onPrivateSkip: nil)
        }
        reconcileGlobalEventTap()
        PasteQueueHUDController.shared.hide(style: style)
        notifyPasteStackStateChanged()
        log.info("Paste queue/stack closed (style: \(style))")
    }

    func addToQueue(_ item: ClipboardItem) {
        guard isQueueMode else { return }
        cancelDoneConfirmationIfNeeded()
        guard !stackState.entries.contains(where: { $0.payload.uniqueId == item.uniqueId }) else { return }

        clearIdleReminderToastIfNeeded()
        lastListPinAlignment = (order == .oldestFirst) ? .top : .bottom
        lastRemovedViaDiscard = false

        let result = stackState.enqueue(
            payload: item,
            contentFingerprint: Self.contentFingerprint(for: item),
            isEphemeral: false,
            now: ProcessInfo.processInfo.systemUptime,
            allowAdjacentCoalesce: false
        )

        switch result {
        case .inserted(let id):
            lastArrivalEntryID = id
            lastArrivalWasUndo = false
            resetIdleReminderIfCollecting()
            reconcilePasteStackLifecycleObservers()
            reconcileGlobalEventTap()
            log.debug("Added item to paste queue (total: \(stackState.count))")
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

    func removeFromQueue(_ item: ClipboardItem) {
        // Remove only the most recent matching entry so Panel deselect preserves earlier deliberate duplicates.
        guard let removed = stackState.removeLastEntry(where: { $0.payload.uniqueId == item.uniqueId }) else { return }
        prunePendingPasteRequests(removedEntryID: removed.id)

        clearIdleReminderToastIfNeeded()
        lastArrivalEntryID = nil
        lastArrivalWasUndo = false
        lastListPinAlignment = .bottom
        lastRemovedViaDiscard = true
        resetIdleReminderIfCollecting()
        reconcilePasteStackLifecycleObservers()
        reconcileGlobalEventTap()

        if stackState.isEmpty {
            if isCollectingCopies {
                PasteQueueHUDController.shared.update()
            } else {
                PasteQueueHUDController.shared.hide(style: .earlyManual)
            }
        } else {
            PasteQueueHUDController.shared.update()
        }
        notifyPasteStackStateChanged()
    }

    func removeEntry(id: UUID) {
        lastListPinAlignment = .bottom
        lastRemovedViaDiscard = true
        guard let removed = stackState.removeEntry(id: id) else { return }
        prunePendingPasteRequests(removedEntryID: removed.id)

        clearIdleReminderToastIfNeeded()
        lastArrivalEntryID = nil
        lastArrivalWasUndo = false
        resetIdleReminderIfCollecting()
        reconcilePasteStackLifecycleObservers()
        reconcileGlobalEventTap()

        if stackState.isEmpty {
            if isCollectingCopies {
                PasteQueueHUDController.shared.update()
            } else {
                PasteQueueHUDController.shared.hide(style: .earlyManual)
            }
        } else {
            PasteQueueHUDController.shared.update()
        }
        notifyPasteStackStateChanged()
    }

    func clearQueue(keepCollectingOpen: Bool = false) {
        cancelDoneConfirmationIfNeeded()
        cancelFooterToastTimer()
        cancelCopySelectionTask()
        pasteSessionGeneration &+= 1
        pasteDeliveryGeneration &+= 1
        dispatchedNextPasteCount = 0
        isPasteDeliveryInFlight = false
        pendingPasteRequests.removeAll()

        stackState.clear()
        lastArrivalEntryID = nil
        lastArrivalWasUndo = false
        coalescePulseEntryID = nil
        footerToast = nil
        lastRemovedViaDiscard = false
        reconcilePasteStackLifecycleObservers()
        reconcileGlobalEventTap()

        if keepCollectingOpen && isCollectingCopies {
            resetIdleReminderIfCollecting()
            PasteQueueHUDController.shared.show()
        } else {
            PasteQueueHUDController.shared.hide(style: .earlyManual)
        }
        notifyPasteStackStateChanged()
    }

    func undoLastPaste() {
        guard stackState.canUndoLastPop else { return }
        clearIdleReminderToastIfNeeded()
        lastListPinAlignment = .bottom
        lastRemovedViaDiscard = false
        guard let restored = stackState.undoLastPop() else {
            // Stack reached capacity while undo slot was held: surface explicit feedback instead of failing silently.
            showFooterToast(.stackFull(stackState.capacity))
            if DeckUserDefaults.soundEnabled {
                NSSound.beep()
            }
            return
        }

        cancelDoneConfirmationIfNeeded()
        lastArrivalEntryID = restored.id
        lastArrivalWasUndo = true
        resetIdleReminderIfCollecting()
        reconcilePasteStackLifecycleObservers()
        reconcileGlobalEventTap()
        PasteQueueHUDController.shared.show()
        notifyPasteStackStateChanged()
    }

    func toggleOrder() {
        clearIdleReminderToastIfNeeded()
        stackState.toggleOrder()
        DeckUserDefaults.pasteStackOrder = stackState.order
        resetIdleReminderIfCollecting()
        PasteQueueHUDController.shared.update()
    }

    func setOrder(_ newOrder: PasteStackOrder) {
        guard newOrder != stackState.order else { return }
        clearIdleReminderToastIfNeeded()
        stackState.setOrder(newOrder)
        DeckUserDefaults.pasteStackOrder = stackState.order
        resetIdleReminderIfCollecting()
        PasteQueueHUDController.shared.update()
    }

    func togglePlainText() {
        clearIdleReminderToastIfNeeded()
        forcePlainText.toggle()
        resetIdleReminderIfCollecting()
        PasteQueueHUDController.shared.update()
    }

    func reorderEntry(fromIndex: Int, toIndex: Int) {
        guard stackState.moveEntry(fromIndex: fromIndex, toIndex: toIndex) else { return }
        clearIdleReminderToastIfNeeded()
        resetIdleReminderIfCollecting()
        PasteQueueHUDController.shared.update()
    }

    /// Pushes out the 15-minute stale-session timer on HUD hover without clearing an already-shown
    /// `.idleReminder` banner (so its `[Close]` button stays clickable!).
    func noteHUDInteraction() {
        resetIdleReminderIfCollecting()
    }

    func isInQueue(_ item: ClipboardItem) -> Bool {
        stackState.entries.contains { $0.payload.uniqueId == item.uniqueId }
    }

    func queuePosition(of item: ClipboardItem) -> Int? {
        stackState.entries.firstIndex { $0.payload.uniqueId == item.uniqueId }
    }

    func cancelCopySelectionTask() {
        copyTriggerGeneration &+= 1
        copySelectionTask?.cancel()
        copySelectionTask = nil
    }

    /// Atomically reserves a `.next` paste slot synchronously inside the global event tap callback
    /// so rapid bursts cannot swallow extra `⌘V` presses beyond the remaining stack count.
    func dispatchNextPasteFromEventTap(
        asPlainTextOverride: Bool? = nil,
        triggeredByChordedShortcut: Bool
    ) {
        let sessionGen = pasteSessionGeneration
        dispatchedNextPasteCount += 1
        DispatchQueue.main.async { [weak self] in
            guard let self, self.pasteSessionGeneration == sessionGen else { return }
            self.dispatchedNextPasteCount = max(0, self.dispatchedNextPasteCount - 1)
            self.pasteNext(
                asPlainTextOverride: asPlainTextOverride,
                triggeredByChordedShortcut: triggeredByChordedShortcut
            )
        }
    }

    private func prunePendingPasteRequests(removedEntryID: UUID? = nil) {
        if let removedEntryID {
            pendingPasteRequests.removeAll { request in
                if case .entry(let id) = request.target {
                    return id == removedEntryID
                }
                return false
            }
        }
        if !canPasteAllText {
            pendingPasteRequests.removeAll { request in
                if case .pasteAll = request.target { return true }
                return false
            }
        }
        var excessNext = pendingNextRequestCount - stackState.count
        if excessNext > 0 {
            for index in pendingPasteRequests.indices.reversed() where excessNext > 0 {
                if case .next = pendingPasteRequests[index].target {
                    pendingPasteRequests.remove(at: index)
                    excessNext -= 1
                }
            }
        }
    }

    private static func resolvedPastedAsText(for item: ClipboardItem, forcePlainText: Bool) -> Bool {
        guard forcePlainText else { return false }
        if item.itemType == .image || item.isFileURLImage {
            return item.ocrTextForImage != nil
        }
        return true
    }

    // MARK: - Sequential & Out-of-Order Paste

    /// Get next item in queue and remove it from the head.
    func dequeueNext() -> ClipboardItem? {
        let popped = stackState.popNext()
        reconcileGlobalEventTap()
        return popped?.payload
    }

    func pasteNext(asPlainTextOverride: Bool? = nil, triggeredByChordedShortcut: Bool = false) {
        if isPasteDeliveryInFlight {
            pendingPasteRequests.append(
                PendingPasteRequest(
                    target: .next,
                    asPlainTextOverride: asPlainTextOverride,
                    triggeredByChordedShortcut: triggeredByChordedShortcut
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

        clearIdleReminderToastIfNeeded()
        lastArrivalEntryID = nil
        lastArrivalWasUndo = false
        lastListPinAlignment = .bottom
        lastRemovedViaDiscard = false
        _ = stackState.popNext()
        resetIdleReminderIfCollecting()

        deliverSyntheticPaste(
            item: entry.payload,
            asPlainText: pastedAsText,
            triggeredByChordedShortcut: triggeredByChordedShortcut
        )
        finishMutationAfterPaste()
    }

    func pasteEntry(id: UUID, asPlainTextOverride: Bool? = nil) {
        if isPasteDeliveryInFlight {
            pendingPasteRequests.append(
                PendingPasteRequest(
                    target: .entry(id),
                    asPlainTextOverride: asPlainTextOverride,
                    triggeredByChordedShortcut: false
                )
            )
            return
        }

        guard let entry = stackState.entries.first(where: { $0.id == id }) else { return }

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

        clearIdleReminderToastIfNeeded()
        lastArrivalEntryID = nil
        lastArrivalWasUndo = false
        lastListPinAlignment = .bottom
        lastRemovedViaDiscard = false
        _ = stackState.popEntry(id: id)
        resetIdleReminderIfCollecting()

        deliverSyntheticPaste(
            item: entry.payload,
            asPlainText: pastedAsText,
            triggeredByChordedShortcut: false
        )
        finishMutationAfterPaste()
    }

    /// Joins all remaining text-compatible items with `"\n"`, pastes once, and completes the session.
    func pasteAllTextItems() {
        guard canPasteAllText else { return }
        if isPasteDeliveryInFlight {
            if !hasPendingPasteAll {
                pendingPasteRequests.append(
                    PendingPasteRequest(
                        target: .pasteAll,
                        asPlainTextOverride: true,
                        triggeredByChordedShortcut: false
                    )
                )
            }
            return
        }

        let allEntries = stackState.entries
        let joined = allEntries.map(\.payload.searchText).joined(separator: "\n")
        let anyEphemeral = allEntries.contains(where: \.isEphemeral)
        let allComplete = allEntries.allSatisfy(\.payload.isSearchTextComplete)

        guard ClipboardService.shared.pasteJoinedPlainText(
            joined,
            items: allEntries.map(\.payload),
            recordInHistory: !anyEphemeral
        ) else {
            if allComplete {
                NSSound.beep()
            }
            return
        }

        clearIdleReminderToastIfNeeded()
        lastArrivalEntryID = nil
        lastArrivalWasUndo = false
        lastListPinAlignment = .bottom
        lastRemovedViaDiscard = false
        stackState.clear()

        deliverSyntheticPaste(
            item: nil,
            asPlainText: true,
            triggeredByChordedShortcut: false
        )
        completeSessionAfterFinalPaste()
    }

    // MARK: - Synthetic Paste Delivery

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
    private func completeSessionAfterFinalPaste() {
        let wasCollecting = isCollectingCopies
        cancelIdleReminder()
        cancelFooterToastTimer()
        removePasteStackLifecycleObservers()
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

    private func deliverSyntheticPaste(
        item: ClipboardItem?,
        asPlainText: Bool,
        triggeredByChordedShortcut: Bool
    ) {
        isPasteDeliveryInFlight = true
        let generation = pasteDeliveryGeneration
        let shortcut = ClipboardService.shared.resolvedSimulatedPasteShortcut(
            for: item,
            asPlainText: asPlainText,
            targetApplication: NSWorkspace.shared.frontmostApplication
        )
        // Bare Cmd+V / HUD click has no Shift/Option/Control held, so 25ms settle feels instantaneous;
        // chorded shortcuts (Ctrl+Cmd+V / Opt+Shift+Cmd+V) keep 80ms for modifier release.
        let prePostDelay: TimeInterval = triggeredByChordedShortcut ? 0.08 : 0.025

        simulatePaste(shortcut: shortcut, prePostDelay: prePostDelay, generation: generation) { [weak self] in
            guard let self, self.pasteDeliveryGeneration == generation else { return }
            self.isPasteDeliveryInFlight = false
            self.drainNextPendingPasteRequest()
        }
    }

    private func drainNextPendingPasteRequest() {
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
                    triggeredByChordedShortcut: next.triggeredByChordedShortcut
                )
            case .entry(let id):
                guard stackState.entries.contains(where: { $0.id == id }) else {
                    continue
                }
                pasteEntry(id: id, asPlainTextOverride: next.asPlainTextOverride)
            case .pasteAll:
                guard canPasteAllText else { continue }
                pasteAllTextItems()
            }
        }
    }

    private func simulatePaste(
        shortcut: ClipboardService.SimulatedPasteShortcut,
        prePostDelay: TimeInterval,
        generation: UInt64,
        completion: @escaping @MainActor () -> Void
    ) {
        #if DEBUG
        // An isolated run does not type into the person's apps.
        if MemOptIsolation.isActive {
            completion()
            return
        }
        #endif

        guard AXIsProcessTrusted() else {
            guard pasteDeliveryGeneration == generation else { return }
            executeAppleScriptPasteFallback(shortcut: shortcut, generation: generation, completion: completion)
            return
        }

        let vKeyCode = CGKeyCode(cachedVKeyCode)

        // Use a separate event source so events do not clash with user input.
        // privateState keeps the events from mixing with the user's key state.
        DispatchQueue.main.asyncAfter(deadline: .now() + prePostDelay) { [weak self] in
            guard let self, self.pasteDeliveryGeneration == generation else { return }
            let source = CGEventSource(stateID: .privateState)
            source?.localEventsSuppressionInterval = 0.0

            guard let source else {
                self.executeAppleScriptPasteFallback(shortcut: shortcut, generation: generation, completion: completion)
                return
            }

            guard let keyDown = CGEvent(keyboardEventSource: source, virtualKey: vKeyCode, keyDown: true),
                  let keyUp = CGEvent(keyboardEventSource: source, virtualKey: vKeyCode, keyDown: false) else {
                self.executeAppleScriptPasteFallback(shortcut: shortcut, generation: generation, completion: completion)
                return
            }

            keyDown.flags = shortcut.eventFlags
            keyUp.flags = shortcut.eventFlags
            DeckSyntheticKeyboardEvent.mark(keyDown)
            DeckSyntheticKeyboardEvent.mark(keyUp)

            keyDown.post(tap: .cghidEventTap)

            // Delay keyUp slightly so the target app handles the keystroke correctly, then wait
            // briefly before releasing the pasteboard for the next queued item.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { [weak self] in
                keyUp.post(tap: .cghidEventTap)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) { [weak self] in
                    guard let self, self.pasteDeliveryGeneration == generation else { return }
                    completion()
                }
            }
        }
    }

    private func executeAppleScriptPasteFallback(
        shortcut: ClipboardService.SimulatedPasteShortcut,
        generation: UInt64,
        completion: @escaping @MainActor () -> Void
    ) {
        appleScriptPasteInFlightCount += 1
        runAppleScriptPaste(shortcut: shortcut)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            guard let self else { return }
            self.appleScriptPasteInFlightCount = max(0, self.appleScriptPasteInFlightCount - 1)
            guard self.pasteDeliveryGeneration == generation else { return }
            completion()
        }
    }

    private func runAppleScriptPaste(shortcut: ClipboardService.SimulatedPasteShortcut = .commandV) {
        let script = "tell application \"System Events\" to keystroke \"v\" using \(shortcut.appleScriptModifier) down"
        var error: NSDictionary?
        if let appleScript = NSAppleScript(source: script) {
            _ = appleScript.executeAndReturnError(&error)
        }
        if let error {
            log.warn("AppleScript paste failed: \(error)")
        }
    }
}
