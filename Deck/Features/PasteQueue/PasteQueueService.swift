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

    enum PendingPasteTarget {
        case next
        case entry(UUID)
        case pasteAll
    }

    enum QueueAdditionOutcome: Equatable {
        case inserted
        case alreadyPresent
        case full
    }

    struct PendingPasteRequest {
        let target: PendingPasteTarget
        let asPlainTextOverride: Bool?
        let triggeredByChordedShortcut: Bool
        let expectedTargetPID: pid_t?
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
    /// Incremented whenever paste-claim availability changes so observed HUD badges & Paste All re-evaluate.
    var pasteClaimEpoch: Int = 0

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

    /// Rows that will remain once already-accepted single-item pastes ahead of any Paste All complete.
    var entriesRemainingBeforePasteAll: [PasteStackEntry<ClipboardItem>] {
        _ = pasteClaimEpoch
        var remaining = stackState.entries
        if let commit = inFlightPasteCommit {
            switch commit.kind {
            case .single(let entryID, _, _, _, _):
                remaining.removeAll { $0.id == entryID }
            case .pasteAll:
                return []
            }
        }
        for request in pendingPasteRequests {
            switch request.target {
            case .pasteAll:
                return remaining
            case .entry(let id):
                remaining.removeAll { $0.id == id }
            case .next:
                if !remaining.isEmpty {
                    remaining.removeFirst()
                }
            }
        }
        for _ in 0..<dispatchedNextPasteCount where !remaining.isEmpty {
            remaining.removeFirst()
        }
        return remaining
    }

    var canPasteAllText: Bool {
        _ = pasteClaimEpoch
        guard !hasPendingPasteAll else { return false }
        let remaining = entriesRemainingBeforePasteAll
        return remaining.count >= 2 && remaining.allSatisfy { Self.isTextCompatibleForPasteAll($0.payload) }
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

    var hasPendingPasteAll: Bool {
        if case .pasteAll = inFlightPasteCommit?.kind {
            return true
        }
        return pendingPasteRequests.contains {
            if case .pasteAll = $0.target { return true }
            return false
        }
    }

    /// True when at least one entry remains unclaimed by queued/dispatched/in-flight pastes and no Paste All is queued.
    var hasUnclaimedEntriesForPaste: Bool {
        _ = pasteClaimEpoch
        return PasteStackState<ClipboardItem>.canInterceptCommandV(
            entryCount: stackState.count,
            pendingNextCount: (inFlightPasteCommit?.claimedCount ?? 0) + pendingSinglePasteRequestCount + dispatchedNextPasteCount,
            hasPendingPasteAll: hasPendingPasteAll
        )
    }

    /// True ONLY when an active Paste Stack holds at least one unclaimed item and `⌘V` interception is enabled.
    var isPasteStackInterceptingCommandV: Bool {
        isQueueMode && isCollectingCopies && cachedPasteStackInterceptsCommandV && hasUnclaimedEntriesForPaste
    }

    /// Primary paste shortcut badge displayed on Row #1 (`⌘V` strictly while Paste Stack intercepts `⌘V`,
    /// empty when all remaining entries are already claimed, else `queuePasteShortcut`).
    var activePasteShortcutDisplayString: String {
        if isPasteStackInterceptingCommandV {
            return "⌘V"
        }
        if isCollectingCopies && cachedPasteStackInterceptsCommandV && !stackState.isEmpty {
            return ""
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
    @ObservationIgnored var isPasteDeliveryInFlight = false
    @ObservationIgnored var pendingPasteRequests: [PendingPasteRequest] = []
    @ObservationIgnored var pasteDeliveryGeneration: UInt64 = 0
    @ObservationIgnored var pasteSessionGeneration: UInt64 = 0
    @ObservationIgnored var dispatchedNextPasteCount: Int = 0
    @ObservationIgnored var inFlightPasteWorkItem: DispatchWorkItem?
    @ObservationIgnored var inFlightPasteCommit: PendingPasteCommit?
    @ObservationIgnored var hasPendingAppleScriptSettle = false
    @ObservationIgnored var appleScriptPasteInFlightCount: Int = 0
    @ObservationIgnored var consumedPhysicalPasteKey: (keyCode: UInt16, modifiers: NSEvent.ModifierFlags)?
    @ObservationIgnored var copyTriggerGeneration: UInt64 = 0
    @ObservationIgnored var copySelectionTask: Task<Void, Never>?
    @ObservationIgnored var hasLoggedEventTapCreationFailure = false
    @ObservationIgnored var hasLoggedKeyDownTapCreationFailure = false
    @ObservationIgnored var lastObservedPhysicalModifiers: NSEvent.ModifierFlags = []

    // Uses a CGEvent tap instead of an NSEvent monitor, which is more reliable.
    // A low-frequency flagsChanged tap stays resident; a keyDown tap is attached only when a Deck shortcut might match,
    // so ordinary typing does not wake Deck on every keyDown.
    var eventTap: CFMachPort?
    var runLoopSource: CFRunLoopSource?
    var keyDownEventTap: CFMachPort?
    var keyDownRunLoopSource: CFRunLoopSource?
    var keyDownTapAutoRemoveWorkItem: DispatchWorkItem?
    var fallbackMonitor: Any?
    @ObservationIgnored var inputMonitoringPermissionPolicy = InputMonitoringPermissionPolicy()
    @ObservationIgnored var keyDownTapRecoveryObserver: NSObjectProtocol?
    @ObservationIgnored var keyDownTapRecoveryWorkItem: DispatchWorkItem?
    @ObservationIgnored var cachedVKeyCode: UInt16 = KeyCode.v
    @ObservationIgnored var cachedControlVKeyCode: UInt16 = KeyCode.v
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
        refreshCachedHotkeySettings(reconcileEventTap: false)
        observeUserDefaultsChanges()
        observeKeyDownTapPermissionRecovery()
        setupGlobalHotkey()
    }

    private func observeUserDefaultsChanges() {
        // Keep cache in sync without doing reads on every keyDown.
        userDefaultsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: DeckUserDefaults.storage,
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
        cachedVKeyCode = KeyCode.virtualKeyCode(
            forASCIILetter: "v",
            modifierKeyState: KeyCode.commandModifierKeyState,
            fallback: KeyCode.v
        )
        cachedControlVKeyCode = KeyCode.virtualKeyCode(forASCIILetter: "v", fallback: KeyCode.v)
        cachedCKeyCode = KeyCode.virtualKeyCode(
            forASCIILetter: "c",
            modifierKeyState: KeyCode.commandModifierKeyState,
            fallback: KeyCode.c
        )
    }

    private func refreshCachedHotkeySettings(reconcileEventTap: Bool = true) {
        let defaults = DeckUserDefaults.storage
        let newTypingEnabled = readTypingPasteEnabledFromUserDefaults()
        let newTypingData = defaults.data(forKey: PrefKey.typingPasteShortcut.rawValue)
        let newQueueData = defaults.data(forKey: PrefKey.queuePasteShortcut.rawValue)
        let newInterceptsCommandV = readPasteStackInterceptsCommandVFromUserDefaults()

        // Skip JSON decoding and event-tap reconciliation when unrelated UserDefaults keys change.
        if hasSyncedHotkeyDefaults,
           newTypingEnabled == cachedTypingPasteEnabled,
           newTypingData == lastTypingPasteShortcutData,
           newQueueData == lastQueuePasteShortcutData,
           newInterceptsCommandV == cachedPasteStackInterceptsCommandV {
            return
        }

        let isUserShortcutChange = hasSyncedHotkeyDefaults
            && (newTypingEnabled != cachedTypingPasteEnabled
                || newTypingData != lastTypingPasteShortcutData
                || newQueueData != lastQueuePasteShortcutData)
        let queueShortcutChanged = newQueueData != lastQueuePasteShortcutData
        let interceptsChanged = cachedPasteStackInterceptsCommandV != newInterceptsCommandV
        hasSyncedHotkeyDefaults = true
        lastTypingPasteShortcutData = newTypingData
        lastQueuePasteShortcutData = newQueueData

        cachedTypingPasteEnabled = newTypingEnabled
        cachedTypingPasteShortcut = decodeTypingPasteShortcut(from: newTypingData)
        cachedQueuePasteShortcut = DeckUserDefaults.queuePasteShortcut
        cachedPasteStackInterceptsCommandV = newInterceptsCommandV
        if reconcileEventTap {
            reconcileGlobalEventTap(
                allowPermissionPrompt: isUserShortcutChange && requiresPersistentKeyDownTapForTypingPaste
            )
        }
        if (interceptsChanged || queueShortcutChanged) && shouldShowHUD {
            PasteQueueHUDController.existing?.syncShortcutDisplay(from: self)
        }
    }

    private func readTypingPasteEnabledFromUserDefaults() -> Bool {
        let defaults = DeckUserDefaults.storage
        let key = PrefKey.typingPasteEnabled.rawValue
        if defaults.object(forKey: key) == nil {
            return true
        }
        return defaults.bool(forKey: key)
    }

    private func readPasteStackInterceptsCommandVFromUserDefaults() -> Bool {
        let defaults = DeckUserDefaults.storage
        let key = PrefKey.pasteStackInterceptsCommandV.rawValue
        if defaults.object(forKey: key) == nil {
            return true
        }
        return defaults.bool(forKey: key)
    }

    private func decodeTypingPasteShortcut(from data: Data?) -> KeyboardShortcut {
        guard let data,
              let shortcut = try? JSONDecoder().decode(KeyboardShortcut.self, from: data),
              !shortcut.isEmpty else {
            return .defaultTypingPaste
        }
        return shortcut
    }

    func reconcileGlobalEventTap(allowPermissionPrompt: Bool = false) {
        if needsGlobalEventTap {
            setupGlobalHotkey(allowPermissionPrompt: allowPermissionPrompt)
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
        cancelInFlightPasteWorkItem()
        pasteDeliveryGeneration &+= 1
        isPasteDeliveryInFlight = false
        pendingPasteRequests.removeAll()
        isQueueMode = true
        isCollectingCopies = false
        forcePlainText = false
        footerToast = nil
        lastRemovedViaDiscard = false
        stackState.clear()
        // Ordinary Panel Queue Mode always starts in FIFO mark order without overwriting Paste Stack's saved preference.
        stackState.setOrder(.oldestFirst)
        reconcilePasteStackLifecycleObservers()
        reconcileGlobalEventTap(allowPermissionPrompt: true)
        notifyPasteStackStateChanged()
        log.info("Paste queue mode: ON")
    }

    /// Immediately closes Paste Stack / Queue Mode, disarms taps, purges ephemeral RAM, and dismisses the HUD.
    func closeQueue(style: PasteQueueHUDDismissalStyle = .earlyManual) {
        let wasCollecting = isCollectingCopies
        let hadEphemeralContent = hasEphemeralContent
        cancelDoneConfirmationIfNeeded()
        cancelFooterToastTimer()
        cancelIdleReminder()
        removePasteStackLifecycleObservers()
        cancelCopySelectionTask()
        cancelInFlightPasteWorkItem()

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
        // Purge ephemeral HUD ViewModel payloads synchronously on manual close so zero secrets linger during dismiss animations.
        let effectiveStyle: PasteQueueHUDDismissalStyle = (hadEphemeralContent && style == .earlyManual)
            ? .immediate
            : style
        PasteQueueHUDController.shared.hide(style: effectiveStyle)
        notifyPasteStackStateChanged()
        log.info("Paste queue/stack closed (style: \(effectiveStyle))")
    }

    @discardableResult
    func addToQueue(_ item: ClipboardItem) -> Bool {
        addToQueueWithOutcome(item) != .full
    }

    @discardableResult
    func addToQueueWithOutcome(_ item: ClipboardItem) -> QueueAdditionOutcome {
        guard isQueueMode else { return .full }
        cancelDoneConfirmationIfNeeded()
        guard !stackState.entries.contains(where: { $0.payload.uniqueId == item.uniqueId }) else { return .alreadyPresent }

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
            reconcileGlobalEventTap(allowPermissionPrompt: true)
            log.debug("Added item to paste queue (total: \(stackState.count))")
            PasteQueueHUDController.shared.show()
            notifyPasteStackStateChanged()
            return .inserted
        case .coalesced(let existingID):
            coalescePulseEntryID = existingID
            coalescePulseEpoch &+= 1
            PasteQueueHUDController.shared.update()
            return .alreadyPresent
        case .full(let limit):
            showFooterToast(.stackFull(limit))
            if DeckUserDefaults.soundEnabled {
                NSSound.beep()
            }
            return .full
        }
    }

    func removeFromQueue(_ item: ClipboardItem) {
        // Remove the same matching entry that queuePosition shows in the history panel.
        guard let removed = stackState.removeFirstEntry(where: { $0.payload.uniqueId == item.uniqueId }) else { return }
        let cancelledInFlight = cancelInFlightPasteIfReferencing(entryID: removed.id)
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
                let dismissStyle: PasteQueueHUDDismissalStyle = removed.isEphemeral ? .immediate : .earlyManual
                PasteQueueHUDController.shared.hide(style: dismissStyle)
            }
        } else {
            PasteQueueHUDController.shared.update()
        }
        notifyPasteStackStateChanged()
        if cancelledInFlight {
            drainNextPendingPasteRequest()
        }
    }

    func removeEntry(id: UUID) {
        lastListPinAlignment = .bottom
        lastRemovedViaDiscard = true
        guard let removed = stackState.removeEntry(id: id) else { return }
        let cancelledInFlight = cancelInFlightPasteIfReferencing(entryID: removed.id)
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
                let dismissStyle: PasteQueueHUDDismissalStyle = removed.isEphemeral ? .immediate : .earlyManual
                PasteQueueHUDController.shared.hide(style: dismissStyle)
            }
        } else {
            PasteQueueHUDController.shared.update()
        }
        notifyPasteStackStateChanged()
        if cancelledInFlight {
            drainNextPendingPasteRequest()
        }
    }

    func clearQueue(keepCollectingOpen: Bool = false) {
        let hadEphemeralContent = hasEphemeralContent
        cancelDoneConfirmationIfNeeded()
        cancelFooterToastTimer()
        cancelCopySelectionTask()
        cancelInFlightPasteWorkItem()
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
            let dismissStyle: PasteQueueHUDDismissalStyle = hadEphemeralContent ? .immediate : .earlyManual
            PasteQueueHUDController.shared.hide(style: dismissStyle)
        }
        notifyPasteStackStateChanged()
    }

    func undoLastPaste() {
        guard !isPasteDeliveryInFlight, stackState.canUndoLastPop else { return }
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
        if isCollectingCopies {
            DeckUserDefaults.pasteStackOrder = stackState.order
        }
        resetIdleReminderIfCollecting()
        PasteQueueHUDController.shared.update()
    }

    func setOrder(_ newOrder: PasteStackOrder) {
        guard newOrder != stackState.order else { return }
        clearIdleReminderToastIfNeeded()
        stackState.setOrder(newOrder)
        if isCollectingCopies {
            DeckUserDefaults.pasteStackOrder = stackState.order
        }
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
    func notePasteClaimStateChanged() {
        pasteClaimEpoch &+= 1
        PasteQueueHUDController.existing?.syncPasteClaimEligibility()
    }

    func dispatchNextPasteFromEventTap(
        asPlainTextOverride: Bool? = nil,
        triggeredByChordedShortcut: Bool,
        expectedTargetPID: pid_t? = nil
    ) {
        let sessionGen = pasteSessionGeneration
        dispatchedNextPasteCount += 1
        notePasteClaimStateChanged()
        DispatchQueue.main.async { [weak self] in
            guard let self, self.pasteSessionGeneration == sessionGen else { return }
            self.dispatchedNextPasteCount = max(0, self.dispatchedNextPasteCount - 1)
            self.notePasteClaimStateChanged()
            self.pasteNext(
                asPlainTextOverride: asPlainTextOverride,
                triggeredByChordedShortcut: triggeredByChordedShortcut,
                expectedTargetPID: expectedTargetPID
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
        let remainingForPasteAll = entriesRemainingBeforePasteAll
        if remainingForPasteAll.count < 2
            || !remainingForPasteAll.allSatisfy({ Self.isTextCompatibleForPasteAll($0.payload) }) {
            pendingPasteRequests.removeAll { request in
                if case .pasteAll = request.target { return true }
                return false
            }
        }
        let availableForPendingNext = max(0, stackState.count - (inFlightPasteCommit?.claimedCount ?? 0))
        var excessNext = pendingNextRequestCount - availableForPendingNext
        if excessNext > 0 {
            for index in pendingPasteRequests.indices.reversed() where excessNext > 0 {
                if case .next = pendingPasteRequests[index].target {
                    pendingPasteRequests.remove(at: index)
                    excessNext -= 1
                }
            }
        }
        notePasteClaimStateChanged()
    }
}
