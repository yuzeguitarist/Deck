// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// A command-line agent kept running between turns: its output read line by line, lines written to
// its input in order, the end of its error output kept for messages, and the agent stopped together
// with the processes it started (its MCP servers among them).

import Foundation

nonisolated final class AgentProcess: @unchecked Sendable {
    struct Exit: Sendable {
        var status: Int32
        /// The end of what the agent wrote to its error output.
        var errorOutput: String
    }

    /// Output lines in order; finishes when the agent closes its output.
    let lines: AsyncStream<Data>
    /// The key of the session whose Deck tools this agent reaches, if any.
    let toolKey: String?

    private static let errorTailLimit = 8 * 1024
    private static let live = LiveProcesses()

    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private let errors = Pipe()
    private let writes = DispatchQueue(label: "Deck.AgentProcess.input")
    private let linesContinuation: AsyncStream<Data>.Continuation
    private let lock = NSLock()
    private var lineBuffer = AgentLineBuffer()
    private var errorTail = Data()
    private var launchIdentity: ProcessTree.ProcessIdentity?
    private var ownedProcessGroup: pid_t?
    private var hasExited = false
    private var exit: Exit?
    private var exitWaiters: [CheckedContinuation<Exit, Never>] = []

    init(executable: URL, arguments: [String], environment: [String: String], directory: URL, toolKey: String? = nil) {
        // Bound buffered output lines so a noisy/misbehaving agent cannot exhaust memory (CLI-11).
        (lines, linesContinuation) = AsyncStream.makeStream(of: Data.self, bufferingPolicy: .bufferingOldest(2048))
        self.toolKey = toolKey
        process.executableURL = executable
        process.arguments = arguments
        process.environment = environment
        process.currentDirectoryURL = directory
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors
    }

    var processIdentifier: pid_t { process.processIdentifier }
    var isRunning: Bool { process.isRunning }

    func start() throws {
        // A write after the agent has gone fails instead of raising SIGPIPE in Deck.
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            self?.read(handle.availableData)
        }
        errors.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            guard let self else { return }
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                return
            }
            self.lock.withLock {
                self.errorTail.append(chunk)
                if self.errorTail.count > Self.errorTailLimit {
                    self.errorTail = Data(self.errorTail.suffix(Self.errorTailLimit))
                }
            }
        }
        process.terminationHandler = { [weak self] process in
            self?.exited(status: process.terminationStatus)
        }
        do {
            try process.run()
        } catch {
            output.fileHandleForReading.readabilityHandler = nil
            errors.fileHandleForReading.readabilityHandler = nil
            linesContinuation.finish()
            throw error
        }
        let root = process.processIdentifier
        let ownGroup = getpgrp()
        let isolatedGroup: pid_t? = (root > 0 && setpgid(root, root) == 0 && getpgid(root) == root && root != ownGroup) ? root : nil
        let identity = ProcessTree.identity(of: root)
        // Register atomically under `lock` so a fast-exiting process can never be inserted after `exited(...)` ran.
        lock.withLock {
            launchIdentity = identity
            ownedProcessGroup = isolatedGroup
            if !hasExited {
                Self.live.insert(self)
            }
        }
    }

    /// Queues `data` for the agent's input. Writes keep their order and never block the caller.
    func write(_ data: Data) {
        let handle = input.fileHandleForWriting
        writes.async {
            try? handle.write(contentsOf: data)
        }
    }

    /// Closes the agent's input once queued writes are done; agents that read turns from it then end.
    func closeInput() {
        let handle = input.fileHandleForWriting
        writes.async {
            try? handle.close()
        }
    }

    /// Asks the agent and every process it started to end, and forces them after `grace` seconds.
    func stop(grace: TimeInterval = 3) {
        let (rootIdentity, ownedGroup) = lock.withLock { (launchIdentity, ownedProcessGroup) }
        guard let rootIdentity else { return }
        let rootMatches = ProcessTree.identity(of: rootIdentity.pid) == rootIdentity
        var snapshotDescendants: [ProcessTree.ProcessIdentity] = rootMatches
            ? ProcessTree.descendantIdentities(of: rootIdentity.pid)
            : []
        if let ownedGroup {
            for member in ProcessTree.processGroupMembers(pgid: ownedGroup, notStartedBefore: rootIdentity)
            where member != rootIdentity && !snapshotDescendants.contains(member) {
                snapshotDescendants.append(member)
            }
        }
        guard rootMatches || !snapshotDescendants.isEmpty else { return }
        for target in snapshotDescendants.reversed() {
            ProcessTree.signalIfSameProcess(target, SIGTERM)
        }
        if rootMatches {
            ProcessTree.signalIfSameProcess(rootIdentity, SIGTERM)
        }
        // Always enforce SIGKILL on surviving descendants (including helpers spawned during shutdown)
        // using launch-time/process-group identities so PID reuse can never kill an unrelated process (CLI-15).
        let capturedDescendants = snapshotDescendants
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + grace) {
            var targets = capturedDescendants
            if ProcessTree.identity(of: rootIdentity.pid) == rootIdentity {
                for child in ProcessTree.descendantIdentities(of: rootIdentity.pid) where !targets.contains(child) {
                    targets.append(child)
                }
            }
            if let ownedGroup {
                for member in ProcessTree.processGroupMembers(pgid: ownedGroup, notStartedBefore: rootIdentity)
                where member != rootIdentity && !targets.contains(member) {
                    targets.append(member)
                }
            }
            for target in targets.reversed() {
                ProcessTree.signalIfSameProcess(target, SIGKILL)
            }
            ProcessTree.signalIfSameProcess(rootIdentity, SIGKILL)
        }
    }

    /// Closes the agent's input so it can end on its own, stops it if it is still running after
    /// `grace` seconds, and returns once it has exited.
    func finish(grace: TimeInterval) async -> Exit {
        closeInput()
        let deadline = Date().addingTimeInterval(grace)
        while process.isRunning, Date() < deadline {
            try? await Task.sleep(for: .milliseconds(50))
        }
        stop(grace: 2)
        return await waitForExit()
    }

    /// Waits until the agent has exited.
    func waitForExit() async -> Exit {
        await withCheckedContinuation { continuation in
            let known: Exit? = lock.withLock {
                if let exit { return exit }
                exitWaiters.append(continuation)
                return nil
            }
            if let known { continuation.resume(returning: known) }
        }
    }

    var recentErrorOutput: String {
        lock.withLock { String(decoding: errorTail, as: UTF8.self) }
    }

    /// Whether the process `pid` runs under a live agent started with Deck's tools for `key`: only
    /// the MCP server that agent started may use them. Validates launch-time process identities so
    /// PID reuse after an agent exits cannot inherit tool access.
    static func serves(key: String, pid: pid_t) -> Bool {
        let liveIdentities: Set<ProcessTree.ProcessIdentity> = Set(
            live.all().compactMap { agent -> ProcessTree.ProcessIdentity? in
                guard agent.toolKey == key else { return nil }
                return agent.lock.withLock { agent.hasExited ? nil : agent.launchIdentity }
            }
        )
        guard !liveIdentities.isEmpty else { return false }
        return ProcessTree.ancestorIdentities(of: pid).contains { liveIdentities.contains($0) }
    }

    /// Stops every agent still running, for when Deck quits.
    static func stopAll() {
        for agent in live.all() {
            agent.stop(grace: 1)
        }
    }

    // MARK: - Private

    private func read(_ chunk: Data) {
        if chunk.isEmpty {
            output.fileHandleForReading.readabilityHandler = nil
            let last = lock.withLock { lineBuffer.finish() }
            if let last { _ = linesContinuation.yield(last) }
            linesContinuation.finish()
            return
        }
        let lines = lock.withLock { lineBuffer.append(chunk) }
        for line in lines {
            if case .dropped = linesContinuation.yield(line) {
                output.fileHandleForReading.readabilityHandler = nil
                let note = Data("\n[Deck] Agent stdout line buffer overflowed; stopping agent.\n".utf8)
                lock.withLock {
                    errorTail.append(note)
                    if errorTail.count > Self.errorTailLimit {
                        errorTail = Data(errorTail.suffix(Self.errorTailLimit))
                    }
                }
                linesContinuation.finish()
                stop(grace: 0.5)
                return
            }
        }
    }

    private func exited(status: Int32) {
        lock.withLock {
            hasExited = true
            Self.live.remove(self)
        }
        // Give the readers a moment to drain what the agent wrote last.
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.2) { [self] in
            let (exit, waiters) = lock.withLock { () -> (Exit, [CheckedContinuation<Exit, Never>]) in
                let exit = Exit(status: status, errorOutput: String(decoding: errorTail, as: UTF8.self))
                self.exit = exit
                let waiters = exitWaiters
                exitWaiters.removeAll()
                return (exit, waiters)
            }
            waiters.forEach { $0.resume(returning: exit) }
            // A helper the agent left running can hold its output open; stop reading after a while.
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2) { [weak self] in
                guard let self else { return }
                self.output.fileHandleForReading.readabilityHandler = nil
                self.linesContinuation.finish()
            }
        }
    }
}

/// The agents running now, for stopping them when Deck quits.
nonisolated private final class LiveProcesses: @unchecked Sendable {
    private let lock = NSLock()
    private var processes: [ObjectIdentifier: AgentProcess] = [:]

    func insert(_ process: AgentProcess) {
        lock.withLock { processes[ObjectIdentifier(process)] = process }
    }

    func remove(_ process: AgentProcess) {
        lock.withLock { processes[ObjectIdentifier(process)] = nil }
    }

    func all() -> [AgentProcess] {
        lock.withLock { Array(processes.values) }
    }
}

/// A process and the processes it started, signalled deepest first.
nonisolated enum ProcessTree {
    struct ProcessIdentity: Sendable, Equatable, Hashable {
        let pid: pid_t
        let startSeconds: UInt64
        let startMicroseconds: UInt64
    }

    static func identity(of pid: pid_t) -> ProcessIdentity? {
        guard pid > 0 else { return nil }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return ProcessIdentity(
            pid: pid,
            startSeconds: info.pbi_start_tvsec,
            startMicroseconds: info.pbi_start_tvusec
        )
    }

    static func signalIfSameProcess(_ expected: ProcessIdentity, _ signal: Int32) {
        guard let current = identity(of: expected.pid), current == expected else { return }
        kill(expected.pid, signal)
    }

    static func signal(root: pid_t, _ signal: Int32) {
        guard root > 0 else { return }
        for pid in descendants(of: root).reversed() {
            kill(pid, signal)
        }
        kill(root, signal)
    }

    static func isAlive(_ pid: pid_t) -> Bool {
        guard pid > 0 else { return false }
        return kill(pid, 0) == 0 || errno == EPERM
    }

    static func descendantIdentities(of root: pid_t) -> [ProcessIdentity] {
        descendants(of: root).compactMap(identity(of:))
    }

    /// Returns identities of live processes belonging to `pgid` that started at or after `root`.
    static func processGroupMembers(pgid: pid_t, notStartedBefore root: ProcessIdentity) -> [ProcessIdentity] {
        guard pgid > 0 else { return [] }
        let capacity = Int(proc_listallpids(nil, 0)) + 64
        guard capacity > 64 else { return [] }
        var pids = [pid_t](repeating: 0, count: capacity)
        let count = Int(proc_listallpids(&pids, Int32(capacity * MemoryLayout<pid_t>.size)))
        guard count > 0 else { return [] }
        var members: [ProcessIdentity] = []
        for pid in pids.prefix(count) where pid > 0 {
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size,
                  pid_t(info.pbi_pgid) == pgid else { continue }
            let startedAtOrAfter = info.pbi_start_tvsec > root.startSeconds
                || (info.pbi_start_tvsec == root.startSeconds && info.pbi_start_tvusec >= root.startMicroseconds)
            guard startedAtOrAfter else { continue }
            members.append(ProcessIdentity(
                pid: pid,
                startSeconds: info.pbi_start_tvsec,
                startMicroseconds: info.pbi_start_tvusec
            ))
        }
        return members
    }

    /// The parent of `pid`, its parent and so on, nearest first.
    static func ancestors(of pid: pid_t) -> [pid_t] {
        ancestorIdentities(of: pid).map(\.pid)
    }

    /// Launch-time identities of `pid`'s ancestors, nearest first.
    static func ancestorIdentities(of pid: pid_t) -> [ProcessIdentity] {
        var chain: [ProcessIdentity] = []
        var current = pid
        while chain.count < 32 {
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.size)
            guard current > 1, proc_pidinfo(current, PROC_PIDTBSDINFO, 0, &info, size) == size else { break }
            let parent = pid_t(info.pbi_ppid)
            guard parent > 1, let parentIdentity = identity(of: parent) else { break }
            chain.append(parentIdentity)
            current = parent
        }
        return chain
    }

    /// Every process below `root`, parents before their children.
    static func descendants(of root: pid_t) -> [pid_t] {
        let capacity = Int(proc_listallpids(nil, 0)) + 64
        guard capacity > 64 else { return [] }
        var pids = [pid_t](repeating: 0, count: capacity)
        let count = Int(proc_listallpids(&pids, Int32(capacity * MemoryLayout<pid_t>.size)))
        guard count > 0 else { return [] }
        var children: [pid_t: [pid_t]] = [:]
        for pid in pids.prefix(count) where pid > 0 {
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { continue }
            children[pid_t(info.pbi_ppid), default: []].append(pid)
        }
        var ordered: [pid_t] = []
        var queue = children[root] ?? []
        while !queue.isEmpty {
            let pid = queue.removeFirst()
            ordered.append(pid)
            queue += children[pid] ?? []
        }
        return ordered
    }
}
