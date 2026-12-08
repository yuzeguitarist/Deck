// Agent sessions against stand-in agents: turns on a running process, model and effort changes,
// stopping a turn, an agent that exits, a session that cannot be continued, and an ACP agent's
// sign-in and permission requests. No real agent, account or network is used.

import Foundation

enum TestFailure: Error, CustomStringConvertible {
    case failed(String)
    var description: String {
        switch self { case .failed(let message): return message }
    }
}

@main
struct AgentSessionTests {
    static var checks = 0

    static func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        guard condition() else { throw TestFailure.failed(message) }
        checks += 1
    }

    static func main() async {
        StandInAgent.runIfRequested()
        do {
            try await claudeTurns()
            try await pictures()
            try await claudeStopsAndRestarts()
            try await acpTurns()
            try await acpSignInAndPermissions()
            print("Passed \(checks) agent session checks")
        } catch {
            print("FAILED: \(error)")
            exit(1)
        }
    }

    // MARK: - Fixtures

    final class Events: @unchecked Sendable {
        private let lock = NSLock()
        private var events: [AgentEvent] = []
        func append(_ event: AgentEvent) { lock.withLock { events.append(event) } }
        var text: String {
            lock.withLock {
                events.compactMap { if case .text(let text) = $0 { return text } else { return nil } }.joined()
            }
        }
        var all: [AgentEvent] { lock.withLock { events } }
    }

    static func folder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("deck-agent-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    static func launch(_ tool: AgentCLITool, kind: String, folder: URL, resume: String? = nil, extra: [String: String] = [:]) -> AgentLaunch {
        var environment = ProcessInfo.processInfo.environment
        environment[StandInAgent.kindVariable] = kind
        environment[StandInAgent.folderVariable] = folder.path
        environment.merge(extra) { $1 }
        return AgentLaunch(
            tool: tool,
            executable: Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0]),
            environment: environment,
            workspace: folder,
            tools: AgentToolAccess(
                server: ACPServer(name: "deck", command: "/usr/bin/true", arguments: [], environment: [:]),
                key: "test-key",
                names: ["lookup"]
            ),
            instructions: "Standing instructions",
            model: "",
            effort: "",
            resume: resume,
            persistent: true
        )
    }

    static func log(_ folder: URL) -> [String] {
        ((try? String(contentsOf: folder.appendingPathComponent("log.txt"), encoding: .utf8)) ?? "")
            .split(separator: "\n").map(String.init)
    }

    static func turn(_ session: AgentSession, _ text: String, model: String = "", effort: String = "") async throws -> (AgentTurnEnd, Events) {
        let events = Events()
        let end = try await session.run(AgentTurnRequest(text: text, model: model, effort: effort)) { events.append($0) }
        return (end, events)
    }

    static let standIn = ACPAgent(
        arguments: { _ in [] },
        authMethod: "stand_in_login",
        takesSystemPrompt: true,
        choosesModelInSession: true,
        prepare: { launch in (launch.workspace, launch.environment) }
    )

    // MARK: - Pictures

    static func pictures() async throws {
        let picture = AgentPicture(type: "image/png", base64: "cGljdHVyZQ==")
        func look(_ session: AgentSession) async throws -> AgentTurnEnd {
            try await session.run(AgentTurnRequest(text: "look", pictures: [picture], model: "", effort: "")) { _ in }
        }
        let claude = try folder()
        let claudeSession = ClaudeCodeSession(launch: launch(.claudeCode, kind: "claude", folder: claude))
        _ = try await look(claudeSession)
        try expect(log(claude).contains("claude picture image/png cGljdHVyZQ=="), "Claude Code gets the picture: \(log(claude))")
        await claudeSession.close()

        let seeing = try folder()
        let seeingSession = ACPSession(launch: launch(.antigravity, kind: "acp", folder: seeing, extra: ["DECK_STAND_IN_PICTURES": "1"]), agent: standIn)
        _ = try await look(seeingSession)
        try expect(log(seeing).contains("acp picture image/png cGljdHVyZQ=="), "an ACP agent gets the picture: \(log(seeing))")
        await seeingSession.close()

        let blind = try folder()
        let blindSession = ACPSession(launch: launch(.antigravity, kind: "acp", folder: blind), agent: standIn)
        do {
            _ = try await look(blindSession)
            throw TestFailure.failed("an agent that takes no pictures was sent one")
        } catch let error as AgentSessionError {
            try expect(error == .cannotSee(.antigravity), "an agent that takes no pictures: \(error)")
        }
        let (_, events) = try await turn(blindSession, "words")
        try expect(events.text.contains("words"), "and it goes on with words: \(events.text)")
        await blindSession.close()
    }

    // MARK: - Claude Code

    static func claudeTurns() async throws {
        let folder = try folder()
        let session = ClaudeCodeSession(launch: launch(.claudeCode, kind: "claude", folder: folder))

        var (end, events) = try await turn(session, "hello", model: "haiku")
        try expect(end == .completed, "first turn completes")
        try expect(events.text == "echo: hello (model haiku, turn 1)", "first turn text: \(events.text)")
        try expect(events.all.contains { if case .planUsage = $0 { return true } else { return false } }, "usage reported while answering")

        (end, events) = try await turn(session, "again", model: "haiku")
        try expect(events.text == "echo: again (model haiku, turn 2)", "second turn on the same process: \(events.text)")

        (_, events) = try await turn(session, "switch", model: "sonnet")
        try expect(events.text == "echo: switch (model sonnet, turn 3)", "model changed without a restart: \(events.text)")
        try expect(log(folder).filter { $0.hasPrefix("claude start") }.count == 1, "one process for three turns")

        (_, events) = try await turn(session, "deeper", model: "sonnet", effort: "high")
        let starts = log(folder).filter { $0.hasPrefix("claude start") }
        try expect(starts.count == 2 && starts[1].contains("resume=true") && starts[1].contains("effort=high"),
                   "an effort change continues the session in a new process: \(starts)")
        try expect(events.text == "echo: deeper (model sonnet, turn 1)", "turn after restart: \(events.text)")
        await session.close()
    }

    static func claudeStopsAndRestarts() async throws {
        let folder = try folder()
        let session = ClaudeCodeSession(launch: launch(.claudeCode, kind: "claude", folder: folder))
        _ = try await turn(session, "hello")

        let slow = Task { try await turn(session, "slow") }
        try await Task.sleep(for: .milliseconds(300))
        await session.cancelTurn()
        let (cancelled, partial) = try await slow.value
        try expect(cancelled == .cancelled, "a stopped turn ends as cancelled")
        try expect(partial.text.hasPrefix("1 2 "), "what came before the stop was shown")
        var (end, events) = try await turn(session, "after")
        try expect(end == .completed && events.text.contains("turn 3"), "the same process answers after a stop: \(events.text)")

        do {
            _ = try await turn(session, "die")
            try expect(false, "an agent that exits mid-answer fails the turn")
        } catch let error as AgentSessionError {
            guard case .exited = error else { throw TestFailure.failed("unexpected \(error)") }
            checks += 1
        }
        (end, events) = try await turn(session, "back")
        let starts = log(folder).filter { $0.hasPrefix("claude start") }
        try expect(end == .completed && starts.last?.contains("resume=true") == true, "the next turn continues the saved session: \(starts)")
        await session.close()

        let lost = ClaudeCodeSession(launch: launch(.claudeCode, kind: "claude", folder: try Self.folder(), resume: UUID().uuidString.lowercased()))
        do {
            _ = try await turn(lost, "hello")
            try expect(false, "a missing session cannot be continued")
        } catch AgentSessionError.cannotResume {
            checks += 1
        }
        await lost.close()
    }

    // MARK: - ACP

    static func acpTurns() async throws {
        let folder = try folder()
        let session = ACPSession(launch: launch(.antigravity, kind: "acp", folder: folder), agent: standIn)
        var (end, events) = try await turn(session, "hello", model: "m-low")
        try expect(end == .completed && events.text == "echo: hello (model m-low, turn 1)", "first ACP turn: \(events.text)")
        try expect(events.all.contains(.contextUsage(used: 100, size: 1000)), "context usage reported")
        try expect(log(folder).contains("acp new servers=1 system=Standing instructions"), "Deck's server and instructions given: \(log(folder))")

        (_, events) = try await turn(session, "again", model: "m-high")
        try expect(events.text == "echo: again (model m-high, turn 2)", "model chosen in the session: \(events.text)")

        let slow = Task { try await turn(session, "slow", model: "m-high") }
        try await Task.sleep(for: .milliseconds(300))
        await session.cancelTurn()
        let stopped = try await slow.value.0
        try expect(stopped == .cancelled, "a stopped ACP turn ends as cancelled")

        await session.close()
        (end, events) = try await turn(session, "resumed", model: "m-high")
        try expect(log(folder).contains("acp load"), "a new process loads the session")
        try expect(events.text == "echo: resumed (model m-high, turn 1)", "replayed history is not shown again: \(events.text)")

        do {
            _ = try await turn(session, "die", model: "m-high")
            try expect(false, "an ACP agent that exits mid-answer fails the turn")
        } catch let error as AgentSessionError {
            guard case .exited = error else { throw TestFailure.failed("unexpected \(error)") }
            checks += 1
        }
        await session.close()

        let lost = ACPSession(launch: launch(.antigravity, kind: "acp", folder: try Self.folder(), resume: "gone"), agent: standIn)
        do {
            _ = try await turn(lost, "hello")
            try expect(false, "a missing ACP session cannot be continued")
        } catch AgentSessionError.cannotResume {
            checks += 1
        }
        await lost.close()
    }

    static func acpSignInAndPermissions() async throws {
        let folder = try folder()
        let session = ACPSession(
            launch: launch(.cursor, kind: "acp", folder: folder, extra: ["DECK_STAND_IN_SIGN_IN": "1"]),
            agent: standIn
        )
        let (end, events) = try await turn(session, "permission")
        try expect(log(folder).contains("acp authenticate stand_in_login"), "the agent's sign-in method is called when it asks")
        try expect(end == .completed && events.text == "mcp_deck_lookup=yes read_file=no mcp_deck_lookup=no",
                   "Deck's tool allowed in its own session only, the agent's own refused: \(events.text)")
        await session.close()
    }
}
