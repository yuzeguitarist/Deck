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
        Self.live.insert(self)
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
        let root = process.processIdentifier
        guard root > 0 else { return }
        let rootIdentity = ProcessTree.identity(of: root)
        let snapshotDescendants = ProcessTree.descendantIdentities(of: root)
        guard process.isRunning || !snapshotDescendants.isEmpty else { return }
        for target in snapshotDescendants.reversed() {
            ProcessTree.signalIfSameProcess(target, SIGTERM)
        }
        if let rootIdentity {
            ProcessTree.signalIfSameProcess(rootIdentity, SIGTERM)
        }
        // Always enforce SIGKILL on surviving descendants even if the root exited before `grace` (CLI-15),
        // verifying start timestamps to prevent PID-reuse kills.
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + grace) { [weak self] in
            if self?.process.isRunning == true, let rootIdentity {
                ProcessTree.signal(root: root, SIGKILL)
                ProcessTree.signalIfSameProcess(rootIdentity, SIGKILL)
            }
            for target in snapshotDescendants.reversed() {
                ProcessTree.signalIfSameProcess(target, SIGKILL)
            }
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
    /// the MCP server that agent started may use them.
    static func serves(key: String, pid: pid_t) -> Bool {
        let agents = Set(live.all().filter { $0.toolKey == key }.map(\.processIdentifier))
        guard !agents.isEmpty else { return false }
        return ProcessTree.ancestors(of: pid).contains { agents.contains($0) }
    }

    /// Stops every agent still running, for when Deck quits.
    static func stopAll() {
        for agent in live.all() {
            ProcessTree.signal(root: agent.processIdentifier, SIGTERM)
        }
    }

    // MARK: - Private

    private func read(_ chunk: Data) {
        if chunk.isEmpty {
            output.fileHandleForReading.readabilityHandler = nil
            let last = lock.withLock { lineBuffer.finish() }
            if let last { linesContinuation.yield(last) }
            linesContinuation.finish()
            return
        }
        let lines = lock.withLock { lineBuffer.append(chunk) }
        for line in lines {
            linesContinuation.yield(line)
        }
    }

    private func exited(status: Int32) {
        Self.live.remove(self)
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
    struct ProcessIdentity: Sendable, Equatable {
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

    /// The parent of `pid`, its parent and so on, nearest first.
    static func ancestors(of pid: pid_t) -> [pid_t] {
        var chain: [pid_t] = []
        var current = pid
        while chain.count < 32 {
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.size)
            guard current > 1, proc_pidinfo(current, PROC_PIDTBSDINFO, 0, &info, size) == size else { break }
            current = pid_t(info.pbi_ppid)
            chain.append(current)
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
