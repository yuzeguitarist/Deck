// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import AudioToolbox
import Carbon
import CoreGraphics

final class ClipboardService: @unchecked Sendable {
    static let shared = ClipboardService()

    /// Writing very large clipboard content (e.g. a 100MB image) to NSPasteboard can trigger an extra copy and a transient memory spike.
    /// When a file URL is available and the content exceeds this threshold, write only the file URL to avoid OOM.
    static let maxInlineImagePasteBytes: Int = 25 * 1024 * 1024
    /// Claude Code supports image paste through a terminal-level Ctrl+V binding, while
    /// iTerm2 and editor-integrated terminals can still require the normal macOS Cmd+V path.
    /// Keep this allowlist exact so a window title containing "Claude Code" in VS Code,
    /// Cursor, iTerm2, etc. does not accidentally receive Ctrl+V.
    static let controlVClaudeImagePasteBundleIdentifiers: Set<String> = [
        "com.apple.terminal",
        "com.mitchellh.ghostty"
    ]
    /// Claude Code's terminal title is not guaranteed to contain the product name.
    /// Recent builds can show a custom/generated title such as
    /// "<folder> · <session-id-prefix>".  Match those prefixes back to
    /// ~/.claude/session-env/<session-id> instead of relying only on title text.
    static let claudeSessionIDPrefixRegex = try! NSRegularExpression(
        pattern: #"(?i)\b[0-9a-f]{8}-[0-9a-f]{4}(?:-[0-9a-f]{1,4})?(?:-[0-9a-f]{0,4})?(?:-[0-9a-f]{0,12})?\b"#
    )
    static let claudeSessionIDRegex = try! NSRegularExpression(
        pattern: #"(?i)^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$"#
    )

    let pasteboard: NSPasteboard = {
        #if DEBUG
        // An isolated run leaves the Mac's clipboard alone.
        if let name = ProcessInfo.processInfo.environment["DECK_MEMOPT_PASTEBOARD"] {
            return NSPasteboard(name: NSPasteboard.Name(name))
        }
        #endif
        return .general
    }()
    let deckPasteboardType = NSPasteboard.PasteboardType("com.deck.source")
    var changeCount: Int
    var lastPastedItem: ClipboardItem?
    /// Whether the last paste wrote the text of an image instead of the image.
    var lastPastedAsText = false
    var lastPastedChangeCount: Int?
    var copySoundID: SystemSoundID = 0
    var copySoundLoaded = false
    var lastSoundPlayUptime: TimeInterval = 0
    var pollTimer: DispatchSourceTimer?
    let pollQueue = DispatchQueue(label: "deck.clipboard.poll", qos: .utility)
    var pollInterval: TimeInterval = 0.5
    enum PrivatePasteboardEventMode {
        case disabled
        /// Private transport started successfully, but Deck has not yet observed a
        /// real event from the current GUI session. Keep normal polling in this mode.
        case probing
        /// A private event has arrived for the general pasteboard; polling becomes
        /// a sparse health check instead of the primary trigger.
        case eventDriven
    }

    var privatePasteboardEventMode: PrivatePasteboardEventMode = .disabled
    var isSystemOrScreenAsleep = false
    var privatePasteboardEventBridge: DeckPrivatePasteboardEventBridge?
    var privatePasteboardEventDebounceTask: Task<Void, Never>?
    var privatePasteboardEventDebounceWorkItem: DispatchWorkItem?
    var privatePasteboardRestartTask: Task<Void, Never>?
    var privatePasteboardLifecycleObservers: [NSObjectProtocol] = []
    var privatePasteboardLastEventUptime: TimeInterval?
    var privatePasteboardMissedHealthChecks = 0
    var privatePasteboardProbeFallbackChanges = 0
    var privatePasteboardValidatedAtUptime: TimeInterval?
    var privatePasteboardRestartAttempts = 0
    /// Once private events are validated, this timer is only a watchdog for missed
    /// daemon/pboard delivery, not the main capture mechanism.
    let privatePasteboardHealthInterval: TimeInterval = 30.0
    /// Keep a short post-validation watch window before going fully sparse. This
    /// catches "one event validated, then delivery silently stopped" without
    /// penalizing the stable steady state.
    let privatePasteboardValidationWarmupInterval: TimeInterval = 5.0
    let privatePasteboardValidationWarmupDuration: TimeInterval = 120.0
    let privatePasteboardRecentEventTolerance: TimeInterval = 2.0
    let privatePasteboardMaxMissedHealthChecks = 3
    let privatePasteboardMaxProbeFallbackChanges = 3
    let privatePasteboardMaxRestartAttempts = 4
    /// Universal Clipboard can expose a remote/promise generation before the
    /// actual payload is locally hydrated. Calling `string(forType:)`,
    /// `data(forType:)`, `pasteboardItems`, or AppKit's default paste path during
    /// that window can synchronously wait on Continuity transport on the main
    /// thread. Quarantine only that generation so Deck's recorder/shortcuts do
    /// not amplify a system-level Universal Clipboard stall into an app hang.
    let universalClipboardReadQuarantineDuration: TimeInterval = 30.0
    var universalClipboardReadQuarantine: (changeCount: Int, firstSeenUptime: TimeInterval, expiresAtUptime: TimeInterval, reset: UInt64)?
    enum UniversalClipboardFetch {
        /// Deck asks for nothing by itself at the moment.
        case notAsked
        /// A slow answer left other formats pending. Only check whether they have arrived.
        case partial
        case underWay, here, givenUp
    }

    /// The generation from another device that Deck has asked for. Its content arrives when somebody asks, and while
    /// the other device does not answer, the pasteboard of the whole Mac waits: about half a minute for each request,
    /// during which other apps take no keys.
    var universalClipboardFetch: (changeCount: Int, state: UniversalClipboardFetch)?
    /// A clipboard of another device that Deck did not ask for by itself, and so counted as seen without recording it.
    private var pendingRemoteCopy: (changeCount: Int, reset: UInt64)?
    @MainActor var universalClipboardUnrecorded: Int? {
        get {
            guard let pendingRemoteCopy, pendingRemoteCopy.reset == DeckDataStore.shared.historyResetSerial else { return nil }
            return pendingRemoteCopy.changeCount
        }
        set { pendingRemoteCopy = newValue.map { ($0, DeckDataStore.shared.historyResetSerial) } }
    }
    /// An answer that takes longer says that the other device is hard to reach.
    let universalClipboardAnswerLimit: TimeInterval = 4
    /// After such an answer Deck asks for nothing by itself for this long, or until the person pastes from another
    /// device in Deck and that works.
    let universalClipboardPause: TimeInterval = 7 * 24 * 3600
    /// First metadata check for Handoff text. Time alone never makes a promise safe to read.
    let universalClipboardTextCaptureGrace: TimeInterval = 2.5
    /// Event-driven, finite settle window for pboard daemon pushes. The first
    /// sample matches Spotlight's ~10ms debounce; the extra samples handle
    /// sleep/wake or promised metadata lag without returning to steady polling.
    static let privatePasteboardEventDebounceDelaysNanoseconds: [UInt64] = [
        12_000_000,
        35_000_000,
        75_000_000
    ]
    /// Cache expensive poll-bound computations (CGEventSource queries, thermal state) for a short TTL.
    var cachedPollBounds: (min: TimeInterval, max: TimeInterval)?
    var cachedPollBoundsTimestamp: TimeInterval = 0
    let pollBoundsCacheTTL: TimeInterval = 1.0
    // Poll interval: mainly relies on the Cmd+C/X shortcut monitor; polling is the fallback.
    let minInterval: TimeInterval = 0.5
    let maxInterval: TimeInterval = 2.0
    /// When the user is clearly idle, the fallback poll may be stretched to avoid waking the CPU right after it rested.
    /// The Cmd+C/X monitor still triggers fast detection, so "recorded right after copy" is barely affected.
    let idleSecondsThreshold: TimeInterval = 8.0
    let idleMaxInterval: TimeInterval = 15.0
    /// Relax polling further under high thermal state to avoid pointless heating and fan noise.
    let thermalMaxInterval: TimeInterval = 10.0
    /// Short, finite pasteboard probes while the user is clearly entering a command chord.
    /// This preserves the low steady-state poll interval while covering very fast Cmd+C/X
    /// sequences where the temporary keyDown monitor may not be armed before C/X is pressed.
    static let commandModifierProbeIntervalsNanoseconds: [UInt64] = [
        120_000_000,
        180_000_000,
        280_000_000
    ]
    /// Tighter probes after we positively see Cmd+C/X. Total lifetime is short (< 350ms),
    /// so it improves perceived latency without adding a permanent keyDown monitor.
    static let copyShortcutProbeIntervalsNanoseconds: [UInt64] = [
        25_000_000,
        55_000_000,
        90_000_000,
        170_000_000
    ]
    var copyMonitor: Any?
    var copyKeyMonitor: Any?
    var copyIntentProbeTask: Task<Void, Never>?
    var copyKeyMonitorAutoDisarmTask: Task<Void, Never>?
    var localCopyFeedbackChangeCount: Int?
    var claudeSessionIDCache: (timestamp: TimeInterval, ids: [String])?
    /// Low Power Mode (macOS). Note: this is not the same as running on battery.
    var isLowPowerModeEnabled = false
    var powerStateObserver: NSObjectProtocol?
    var appActivationObserver: NSObjectProtocol?
    /// Most recent frontmost app that is neither Deck nor a screenshot tool; used to correct screenshot attribution (#189).
    var lastContentApplication: NSRunningApplication?
    var stegoDecodeTask: Task<String?, Never>?

    var sensitiveWindowTitleCache: (pid: pid_t, timestamp: TimeInterval, result: Bool)?

    @MainActor var isCheckingForChanges = false
    /// Set when this process hands over recording to a successor; checks then record nothing here.
    @MainActor var isHandedOver = false
    @MainActor var hasPendingCheckForChanges = false
    @MainActor var unpopulatedPasteboardChangeCount: Int?
    /// Optional hook wired by AppDelegate to durably advance the external `DeckAgent` WAL watermark.
    @MainActor var onGenerationAcknowledged: ((Int) -> Void)?

    // MARK: - Focus Mode / Pause State
    var pauseTimer: Timer?
    /// Invalidates an in-flight capture even if recording resumes before it commits.
    @MainActor private(set) var recordingPauseGeneration: UInt64 = 0

    var isPaused: Bool {
        get {
            DeckUserDefaults.isPaused
        }
        set {
            if newValue {
                recordingPauseGeneration &+= 1
                universalClipboardUnrecorded = nil
            }
            DeckUserDefaults.isPaused = newValue
            if !newValue {
                DeckUserDefaults.pauseEndTime = nil
                pauseTimer?.invalidate()
                pauseTimer = nil
            }
            NotificationCenter.default.post(name: .clipboardPauseStateChanged, object: nil)
        }
    }

    var pauseEndTime: Date? {
        DeckUserDefaults.pauseEndTime
    }

    private init() {
        changeCount = pasteboard.changeCount
        setupPauseTimer()
        setupPowerStateMonitoring()
        setupAppActivationTracking()
    }

    deinit {}
}
