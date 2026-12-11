// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

/// Hands Deck over to a fresh process of itself once it holds much more memory than a fresh start does and
/// nobody needs it.
///
/// Windows, SwiftUI and Core Animation keep a good part of what they once used, and the system takes it back
/// only from a process that ends. The new process is launched by LaunchServices and waits. This one goes on
/// recording until the new one has finished launching and nothing is under way here (`reasonToStay`); then,
/// with no wait in between, it stops recording, leaves the count of the last copy it recorded for the new
/// process, and ends. The new process starts its work only after this one has exited and looks first at
/// what was copied since that count. If the new process does not come up in time, this one simply goes on
/// and leaves a mark, so that the new one, should it still come up, ends without recording.
@MainActor
final class ProcessRenewal {
    static let shared = ProcessRenewal()

    /// The process that is handed over to passes these to the new one.
    static let previousProcessArgument = "--renews"
    static let changeCountArgument = "--change-count"
    static let screensAsleepArgument = "--screens-asleep"
    static let universalUnrecordedArgument = "--universal-unrecorded"
    /// Names the hand-over, for the count it leaves and for the mark of a hand-over that did not happen.
    nonisolated static let tokenArgument = "--renewal"

    /// A renewal is worth it above the memory of a fresh start by this much.
    private static let headroom: UInt64 = 24 << 20
    /// How long nobody may have touched the Mac, unless its displays sleep.
    private static let idleTime: TimeInterval = 5 * 60
    /// How long after its launch a process is measured as fresh.
    private static let settleTime: TimeInterval = 20
    /// How long the new process may take to finish launching.
    private static let launchTime: TimeInterval = 15
    /// How long this process may then wait for its work to end; well before the new one gives up waiting.
    private static let finishTime: TimeInterval = 6
    /// How long the new process waits for this one to exit before it ends it.
    private nonisolated static let exitTime = 10

    private var freshFootprint: UInt64?
    private var check: Task<Void, Never>?
    private var isHandingOver = false
    private var areScreensAsleep = false
    /// The hand-over under way, and the new process once LaunchServices reports it.
    private var token: String?
    private var successor: NSRunningApplication?
    #if DEBUG
    /// The PID of the last successor launched by this process, for take-back verification.
    private(set) var lastSuccessorPID: pid_t?
    #endif

    /// Measures the fresh process and starts to listen for the moments that may allow a renewal.
    func start() {
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.settleTime))
            self?.freshFootprint = Self.footprint()
            self?.schedule(after: Self.idleTime)
        }
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.areScreensAsleep = true
                self?.schedule(after: 5)
            }
        }
        center.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.areScreensAsleep = false }
        }
        // Only evaluate renewal when Deck itself resigns active (not on every unrelated OS app switch),
        // and when displays go to sleep. Avoids proc_pid_rusage + Task.sleep churn on every app switch.
        NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.schedule(after: Self.idleTime) }
        }
    }

    private func schedule(after delay: TimeInterval) {
        guard !isHandingOver, let fresh = freshFootprint, Self.footprint() > fresh + Self.headroom else { return }
        check?.cancel()
        check = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            await self?.evaluate()
        }
    }

    private func evaluate() async {
        guard !isHandingOver, let fresh = freshFootprint, Self.footprint() > fresh + Self.headroom else { return }
        let idle = Self.secondsSinceInput()
        guard areScreensAsleep || idle >= Self.idleTime else {
            schedule(after: Self.idleTime - idle)
            return
        }
        let workBegun = UnfinishedWork.begun
        var reason = reasonToStay(whileSomeoneIsHere: true)
        if reason == nil { reason = await Self.reasonToStayAfterAsking() }
        // Again after the wait: work may have begun and ended, or a hand-over may have started meanwhile.
        if reason == nil, UnfinishedWork.begun != workBegun { reason = "something started while checking" }
        if reason == nil, isHandingOver { reason = "a hand-over is under way" }
        if reason == nil { reason = reasonToStay(whileSomeoneIsHere: true) }
        if let reason {
            await log.info("ProcessRenewal: staying, \(reason)")
            schedule(after: Self.idleTime)
            return
        }
        handOver()
    }

    /// Whatever would be lost or interrupted with this process, as far as it can be known without waiting.
    /// - Parameter whileSomeoneIsHere: Whether to stay while someone uses the Mac. The end of a hand-over
    ///   needs no idle Mac, only no work under way here.
    private func reasonToStay(whileSomeoneIsHere: Bool) -> String? {
        if whileSomeoneIsHere, !areScreensAsleep, Self.secondsSinceInput() < Self.idleTime { return "someone uses the Mac" }
        if NSApp.windows.contains(where: { $0.isVisible && !NSStringFromClass(type(of: $0)).contains("StatusBar") }) {
            return "a window is open"
        }
        if AIChatWindowController.existing?.isInUse == true { return "the chat is in use" }
        if let pasteQueue = PasteQueueService.existing,
           pasteQueue.isQueueMode || !pasteQueue.queue.isEmpty || pasteQueue.isTypingPasteActive {
            return "the paste queue is in use"
        }
        // A new process would compare the clipboard with a count from before the pause and record what was
        // copied during it.
        if ClipboardService.shared.isPaused { return "recording is paused" }
        if ClipboardService.shared.isCheckingForChanges { return "a copy is being recorded" }
        if !UnfinishedWork.isEmpty { return "something is still being saved" }
        if StorageMaintenanceService.shared.isWorkingSync { return "storage maintenance runs" }
        if SmartRuleService.shared.hasPendingAutoDeletesSync { return "items wait to be deleted" }
        if OCRService.shared.isBusy || OCRBacklog.shared.isRunning { return "text is being recognized" }
        if DeckSQLManager.shared.encryptionMigrationInProgress { return "the history is being encrypted or decrypted" }
        if ClipboardMigration.shared.isImporting { return "another clipboard app's history is being imported" }
        if UpdateService.existing?.isBusy == true { return "an update is under way" }
        if DeckUserDefaults.lanSharingEnabled, MultipeerService.shared.isExchanging { return "something is being shared with another Mac" }
        if DirectConnectService.existing?.streamStore.hasActiveStreams == true { return "something is being received from another Mac" }
        if CloudSyncService.existing?.isBusy == true { return "sync is under way" }
        if RemoteAIService.shared.hasActiveTurns { return "answering a question from another device" }
        if DeckUserDefaults.cliBridgeEnabled, DeckClipSocketService.shared.hasConnections { return "deckclip is connected" }
        // A new process would ask for Touch ID or the password again, and may read a locked keychain.
        if DeckUserDefaults.securityModeEnabled { return "security mode is on" }
        if !LaunchedExecutable.isUnchanged { return "another version of Deck was put in its place" }
        return nil
    }

    /// What can only be asked with a wait.
    private static func reasonToStayAfterAsking() async -> String? {
        if await StorageMaintenanceService.shared.isWorking { return "storage maintenance runs" }
        if !(await AgentSessionPool.shared.isIdle) { return "an AI agent runs" }
        if await SmartRuleService.shared.hasPendingAutoDeletes() { return "items wait to be deleted" }
        return nil
    }

    /// - Parameter environment: Replaces the environment of the new process; checks keep it isolated so.
    func handOver(environment: [String: String]? = nil) {
        isHandingOver = true
        let token = UUID().uuidString
        self.token = token
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        configuration.activates = false
        configuration.addsToRecentItems = false
        let isUniversalUnrecorded = ClipboardService.shared.universalClipboardUnrecorded == ClipboardService.shared.changeCount
        configuration.arguments = [
            Self.previousProcessArgument, String(ProcessInfo.processInfo.processIdentifier),
            Self.changeCountArgument, String(ClipboardService.shared.changeCount),
            Self.tokenArgument, token,
        ] + (areScreensAsleep ? [Self.screensAsleepArgument] : [])
          + (isUniversalUnrecorded ? [Self.universalUnrecordedArgument] : [])
        if let environment { configuration.environment = environment }
        log.info("ProcessRenewal: handing over at \(Self.footprint() >> 20) MB")
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration) { app, error in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    #if DEBUG
                    if let app { self.lastSuccessorPID = app.processIdentifier }
                    #endif
                    guard self.token == token, error == nil, let app else {
                        // Too late, or started despite the error: it must not record.
                        if self.token == token {
                            log.warn("ProcessRenewal: the new process did not start: \(String(describing: error))")
                            self.successor = app
                            self.takeBack()
                        } else if let app {
                            Self.end(app, removing: Self.takenBackMark(token))
                        }
                        return
                    }
                    self.successor = app
                }
            }
        }
        Task { [weak self] in
            await self?.finishHandOver(token)
        }
    }

    /// Ends this process once the new one has finished launching and nothing is under way here, or goes on
    /// if that does not happen in time.
    private func finishHandOver(_ token: String) async {
        let launchDeadline = ContinuousClock.now + .seconds(Self.launchTime)
        var finishDeadline: ContinuousClock.Instant?
        while self.token == token {
            let now = ContinuousClock.now
            if let app = successor {
                if app.isTerminated { break }
                if app.isFinishedLaunching {
                    if finishDeadline == nil { finishDeadline = now + .seconds(Self.finishTime) }
                    if reasonToStay(whileSomeoneIsHere: false) == nil {
                        end(leaving: token)
                        return
                    }
                }
            }
            if let finishDeadline, now >= finishDeadline { break }
            if finishDeadline == nil, now >= launchDeadline { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        guard self.token == token else { return }
        await log.warn("ProcessRenewal: the new process did not take over in time")
        takeBack()
    }

    /// Stops recording, leaves the count of the last copy recorded, and ends, with no wait in between, so that
    /// nothing can start after the last look.
    private func end(leaving token: String) {
        let service = ClipboardService.shared
        service.stopListening()
        service.isHandedOver = true
        let isUniversalUnrecorded = service.universalClipboardUnrecorded == service.changeCount
        let payload = isUniversalUnrecorded ? "\(service.changeCount)\n1" : "\(service.changeCount)"
        try? payload.write(to: Self.countFile(token), atomically: true, encoding: .utf8)
        NSApp.terminate(nil)
    }

    /// Goes on after a hand-over that did not happen. The mark comes first: a new process that still comes up
    /// finds it and ends before it records.
    private func takeBack() {
        let mark = token.map(Self.takenBackMark)
        if let mark { FileManager.default.createFile(atPath: mark.path, contents: nil) }
        if let successor { Self.end(successor, removing: mark) }
        successor = nil
        token = nil
        isHandingOver = false
    }

    /// Ends `app`, a new process that must not record, and then removes the mark that would tell it so: once
    /// it is gone, nobody is left to read it.
    private static func end(_ app: NSRunningApplication, removing mark: URL?) {
        app.forceTerminate()
        Task {
            for _ in 0..<50 where !app.isTerminated { try? await Task.sleep(for: .milliseconds(100)) }
            if app.isTerminated, let mark { try? FileManager.default.removeItem(at: mark) }
        }
    }

    private nonisolated static func takenBackMark(_ token: String) -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("deck-renewal-\(token)-taken-back")
    }

    private nonisolated static func countFile(_ token: String) -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("deck-renewal-\(token)-count")
    }

    // MARK: - The new process

    /// The process this one takes over from, if any.
    static var previousProcess: pid_t? {
        let arguments = CommandLine.arguments
        guard let index = arguments.firstIndex(of: previousProcessArgument), index + 1 < arguments.count else { return nil }
        return pid_t(arguments[index + 1])
    }

    private nonisolated static var token: String? {
        let arguments = CommandLine.arguments
        guard let index = arguments.firstIndex(of: tokenArgument), index + 1 < arguments.count else { return nil }
        return arguments[index + 1]
    }

    /// The count of the last copy the previous process recorded and whether it was a deferred Universal Clipboard
    /// generation whose fetch was not yet asked for.
    static func takePreviousClipboardState() -> (changeCount: Int, isUniversalClipboardUnrecorded: Bool)? {
        if let token = Self.token, let text = try? String(contentsOf: countFile(token), encoding: .utf8) {
            let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
            if let first = lines.first, let count = Int(first) {
                try? FileManager.default.removeItem(at: countFile(token))
                let unrecorded = lines.count > 1 && lines[1] == "1"
                return (count, unrecorded)
            }
        }
        let arguments = CommandLine.arguments
        guard let index = arguments.firstIndex(of: changeCountArgument), index + 1 < arguments.count,
              let count = Int(arguments[index + 1]) else { return nil }
        return (count, arguments.contains(universalUnrecordedArgument))
    }

    /// The count of the last copy the previous process recorded: the one it left when it ended, or, if it was
    /// ended before it could, the one it had when the hand-over began.
    static func takePreviousChangeCount() -> Int? {
        takePreviousClipboardState()?.changeCount
    }

    /// Whether the displays slept when the previous process handed over.
    static var screensWereAsleep: Bool {
        CommandLine.arguments.contains(screensAsleepArgument)
    }

    /// Calls `body` once `process` has exited. If it is still Deck after `exitTime`, it is ended, so that two
    /// never record at once. A process that took the hand-over back is left alone, and this one ends.
    nonisolated static func whenExited(_ process: pid_t, _ body: @escaping @Sendable () -> Void) {
        let token = Self.token
        DispatchQueue.global(qos: .userInitiated).async {
            var exited = waitForExit(process, seconds: exitTime)
            endIfTakenBack(token)
            if !exited, isDeck(process) {
                kill(process, SIGKILL)
                exited = waitForExit(process, seconds: 5)
            }
            endIfTakenBack(token)
            // Never start recording concurrently if exit of the previous Deck process could not be confirmed.
            if !exited, isDeck(process) {
                exit(EXIT_SUCCESS)
            }
            body()
        }
    }

    private nonisolated static func endIfTakenBack(_ token: String?) {
        guard let token else { return }
        let mark = takenBackMark(token)
        guard FileManager.default.fileExists(atPath: mark.path) else { return }
        try? FileManager.default.removeItem(at: mark)
        exit(EXIT_SUCCESS)
    }

    /// Whether `process` is confirmed to have exited within `seconds`.
    private nonisolated static func waitForExit(_ process: pid_t, seconds: Int) -> Bool {
        let queue = kqueue()
        if queue < 0 {
            return pollForExit(process, seconds: seconds)
        }
        defer { close(queue) }
        var change = kevent(
            ident: UInt(process), filter: Int16(EVFILT_PROC), flags: UInt16(EV_ADD | EV_ONESHOT),
            fflags: NOTE_EXIT, data: 0, udata: nil
        )
        if kevent(queue, &change, 1, nil, 0, nil) != 0 {
            // Only ESRCH confirms the process is already gone; any other error falls back to polling.
            if errno == ESRCH { return true }
            return pollForExit(process, seconds: seconds)
        }
        var event = kevent()
        var timeout = timespec(tv_sec: seconds, tv_nsec: 0)
        return kevent(queue, nil, 0, &event, 1, &timeout) > 0
    }

    /// Fallback exit check when `kqueue`/`kevent` registration fails without `ESRCH`.
    private nonisolated static func pollForExit(_ process: pid_t, seconds: Int) -> Bool {
        let deadline = Date().addingTimeInterval(TimeInterval(seconds))
        while true {
            if kill(process, 0) != 0, errno == ESRCH { return true }
            if Date() >= deadline { return false }
            usleep(50_000)
        }
    }

    private nonisolated static func isDeck(_ process: pid_t) -> Bool {
        NSRunningApplication(processIdentifier: process)?.bundleIdentifier == Bundle.main.bundleIdentifier
    }

    // MARK: - Measuring

    static func footprint() -> UInt64 {
        var usage = rusage_info_v6()
        let result = withUnsafeMutablePointer(to: &usage) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V6, $0) }
        }
        return result == 0 ? usage.ri_phys_footprint : 0
    }

    private static func secondsSinceInput() -> TimeInterval {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
    }
}
