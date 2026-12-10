// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Claude Code holding one chat: started once with Deck's MCP server as its only tools, then given
// each turn on its input, so a follow-up starts answering at once. A model change goes to the
// running process; an effort change restarts it on the same session.

import Foundation

actor ClaudeCodeSession: AgentSession {
    nonisolated let tool: AgentCLITool = .claudeCode

    private struct Turn {
        var onEvent: @Sendable (AgentEvent) -> Void
        var finish: CheckedContinuation<AgentTurnEnd, Error>
        var cancelRequested = false
        var heardFrom = false
    }

    private let launch: AgentLaunch
    private let turns = AgentTurnQueue()
    private var process: AgentProcess?
    private var tempFiles: [ObjectIdentifier: [URL]] = [:]
    private var reader = ClaudeCodeOutputReader()
    private var claudeSessionID: String
    /// Whether Claude Code has saved the session, so a new process continues it.
    private var sessionSaved: Bool
    /// Whether the running process has begun a turn on the session.
    private var processReady = false
    private var runningModel = ""
    private var runningEffort = ""
    private var turn: Turn?
    private var controls: [String: CheckedContinuation<String?, Never>] = [:]

    init(launch: AgentLaunch) {
        self.launch = launch
        claudeSessionID = launch.resume ?? Self.newSessionID()
        sessionSaved = launch.resume != nil
    }

    func sessionID() -> String? { claudeSessionID }

    var isRunning: Bool { process?.isRunning == true }

    nonisolated func run(_ request: AgentTurnRequest, onEvent: @escaping @Sendable (AgentEvent) -> Void) async throws -> AgentTurnEnd {
        try await turns.run { try await self.runTurn(request, onEvent: onEvent) }
    }

    private func runTurn(_ request: AgentTurnRequest, onEvent: @escaping @Sendable (AgentEvent) -> Void) async throws -> AgentTurnEnd {
        try await prepare(model: request.model, effort: request.effort)
        guard let process else { throw AgentSessionError.couldNotStart(tool, "") }
        let resuming = sessionSaved && !processReady
        let end = try await withCheckedThrowingContinuation { (finish: CheckedContinuation<AgentTurnEnd, Error>) in
            turn = Turn(onEvent: onEvent, finish: finish)
            process.write(ClaudeCodeInput.user(request.text, pictures: request.pictures))
            watchFirstResponse()
        }
        if resuming, !processReady, case .failed(let message) = end, message.contains("No conversation found") {
            throw AgentSessionError.cannotResume
        }
        return end
    }

    nonisolated func warmUp(model: String, effort: String) async throws {
        try await turns.run { try await self.prepare(model: model, effort: effort) }
    }

    func cancelTurn() {
        guard turn != nil, let process else { return }
        turn?.cancelRequested = true
        process.write(ClaudeCodeInput.interrupt(requestID: "deck-interrupt-\(UUID().uuidString)"))
        Task {
            try? await Task.sleep(for: AgentTimeouts.cancel)
            self.stopIfStillCancelling()
        }
    }

    func close() async {
        guard let process else { return }
        _ = await process.finish(grace: 3)
    }

    // MARK: - Process

    /// Starts Claude Code, or brings the running one to `model` and `effort`.
    private func prepare(model: String, effort: String) async throws {
        if let process, process.isRunning {
            if effort == runningEffort, model == runningModel { return }
            if effort == runningEffort {
                let request = ClaudeCodeInput.setModel(model.isEmpty ? "default" : model, requestID: "deck-model-\(UUID().uuidString)")
                if await control(request, process: process) == nil {
                    runningModel = model
                    return
                }
            }
            // Claude Code fixes the effort at launch: continue the session in a new process.
            _ = await process.finish(grace: 3)
        }
        try start(model: model, effort: effort)
    }

    private func start(model: String, effort: String) throws {
        let promptFile = FileManager.default.temporaryDirectory.appendingPathComponent("deck-agent-\(UUID().uuidString).md")
        let mcpConfigFile = FileManager.default.temporaryDirectory.appendingPathComponent("deck-mcp-\(UUID().uuidString).json")
        do {
            try Self.writePrivateFile(Data(launch.instructions.utf8), to: promptFile)
            // Keep MCP server session credentials out of process argv (`ps`) by passing a 0600 file (CLI-08).
            try Self.writePrivateFile(Data(Self.mcpConfig(launch.tools?.server).utf8), to: mcpConfigFile)
        } catch {
            try? FileManager.default.removeItem(at: promptFile)
            try? FileManager.default.removeItem(at: mcpConfigFile)
            throw AgentSessionError.couldNotStart(tool, error.localizedDescription)
        }

        var arguments = [
            "-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
            "--include-partial-messages", "--tools", "", "--strict-mcp-config",
            "--mcp-config", mcpConfigFile.path,
            "--setting-sources", "", "--disable-slash-commands",
            "--system-prompt-file", promptFile.path
        ]
        if let server = launch.tools?.server { arguments += ["--allowedTools", "mcp__\(server.name)"] }
        if !model.isEmpty { arguments += ["--model", model] }
        if !effort.isEmpty { arguments += ["--effort", effort] }
        arguments += sessionSaved ? ["--resume", claudeSessionID] : ["--session-id", claudeSessionID]
        if !launch.persistent { arguments.append("--no-session-persistence") }

        var environment = launch.environment
        // Without this the first turn can begin before Deck's tools are loaded.
        environment["MCP_CONNECTION_NONBLOCKING"] = "false"
        // A tool waiting for the user's approval must not time out.
        environment["MCP_TOOL_TIMEOUT"] = "1800000"

        let process = AgentProcess(
            executable: launch.executable, arguments: arguments, environment: environment,
            directory: launch.workspace, toolKey: launch.tools?.key
        )
        do {
            try process.start()
        } catch {
            try? FileManager.default.removeItem(at: promptFile)
            try? FileManager.default.removeItem(at: mcpConfigFile)
            throw AgentSessionError.couldNotStart(tool, error.localizedDescription)
        }
        self.process = process
        tempFiles[ObjectIdentifier(process)] = [promptFile, mcpConfigFile]
        processReady = false
        runningModel = model
        runningEffort = effort
        reader = ClaudeCodeOutputReader()
        Task { await self.readLines(of: process) }
    }

    nonisolated private static func writePrivateFile(_ data: Data, to file: URL) throws {
        let fd = Darwin.open(file.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        defer { Darwin.close(fd) }
        try data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var written = 0
            while written < raw.count {
                let n = Darwin.write(fd, base.advanced(by: written), raw.count - written)
                if n < 0 {
                    if errno == EINTR { continue }
                    throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
                }
                written += n
            }
        }
    }

    nonisolated private static func mcpConfig(_ server: ACPServer?) -> String {
        var servers: [String: Any] = [:]
        if let server {
            servers[server.name] = ["command": server.command, "args": server.arguments, "env": server.environment]
        }
        let data = (try? JSONSerialization.data(withJSONObject: ["mcpServers": servers], options: [.withoutEscapingSlashes])) ?? Data()
        return String(data: data, encoding: .utf8) ?? #"{"mcpServers":{}}"#
    }

    nonisolated private static func newSessionID() -> String {
        UUID().uuidString.lowercased()
    }

    private func readLines(of process: AgentProcess) async {
        for await line in process.lines where process === self.process {
            handle(line)
        }
        let exit = await process.waitForExit()
        ended(process, exit: exit)
    }

    private func handle(_ line: Data) {
        turn?.heardFrom = true
        for output in reader.read(line) {
            switch output {
            case .ready(let session, _, _):
                claudeSessionID = session
                processReady = true
                sessionSaved = launch.persistent
            case .controlResponse(let requestID, let error):
                controls.removeValue(forKey: requestID)?.resume(returning: error)
            case .event(.turnEnded(let end)):
                guard let current = turn else { continue }
                turn = nil
                current.finish.resume(returning: current.cancelRequested ? .cancelled : end)
            case .event(let event):
                turn?.onEvent(event)
            }
        }
    }

    private func ended(_ ended: AgentProcess, exit: AgentProcess.Exit) {
        if let files = tempFiles.removeValue(forKey: ObjectIdentifier(ended)) {
            files.forEach { try? FileManager.default.removeItem(at: $0) }
        }
        guard ended === process else { return }
        process = nil
        // A session Claude Code never began is not saved; the next start must not claim its id.
        if !sessionSaved { claudeSessionID = Self.newSessionID() }
        for waiter in controls.values { waiter.resume(returning: "exited") }
        controls.removeAll()
        guard let current = turn else { return }
        turn = nil
        if current.cancelRequested {
            current.finish.resume(returning: .cancelled)
        } else {
            current.finish.resume(throwing: AgentSessionError.exited(tool, AgentSessionError.detail(exit.errorOutput)))
        }
    }

    /// Sends a control request and waits for its answer: nil when it succeeded.
    private func control(_ line: Data, process: AgentProcess) async -> String? {
        guard let object = AgentJSONLine.decode(line), let requestID = object["request_id"] as? String else { return "invalid" }
        return await withCheckedContinuation { (waiter: CheckedContinuation<String?, Never>) in
            controls[requestID] = waiter
            process.write(line)
            Task {
                try? await Task.sleep(for: AgentTimeouts.control)
                self.controls.removeValue(forKey: requestID)?.resume(returning: "timeout")
            }
        }
    }

    private func watchFirstResponse() {
        Task {
            try? await Task.sleep(for: AgentTimeouts.firstResponse)
            await self.failIfSilent()
        }
    }

    private func failIfSilent() async {
        guard let current = turn, !current.heardFrom, !current.cancelRequested else { return }
        turn = nil
        current.finish.resume(throwing: AgentSessionError.notResponding(tool))
        if let process { _ = await process.finish(grace: 1) }
    }

    private func stopIfStillCancelling() {
        guard turn?.cancelRequested == true else { return }
        process?.stop(grace: 1)
    }
}
