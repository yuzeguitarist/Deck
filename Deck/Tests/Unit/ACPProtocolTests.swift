import Foundation
import Testing

/// The Agent Client Protocol as Deck speaks it to the Cursor and Antigravity CLIs.
@Suite("Agent Client Protocol")
struct ACPProtocolTests {
    private func object(_ line: Data) throws -> [String: Any] {
        #expect(line.last == 0x0A)
        return try #require(AgentJSONLine.decode(line.dropLast()))
    }

    private func update(_ json: String) -> AgentEvent? {
        let params = AgentJSONLine.decode(Data(json.utf8)) ?? [:]
        return ACP.event(fromUpdate: params)
    }

    // MARK: Writing

    @Test("Requests, notifications and replies are JSON-RPC 2.0 lines")
    func envelopes() throws {
        let request = try object(ACP.request(id: 7, method: "session/prompt", params: ["sessionId": "s"]))
        #expect(request["jsonrpc"] as? String == "2.0")
        #expect(request["id"] as? Int == 7)
        #expect(request["method"] as? String == "session/prompt")

        let notification = try object(ACP.notification(method: "session/cancel", params: ACP.sessionParams(sessionID: "s")))
        #expect(notification["id"] == nil)
        #expect((notification["params"] as? [String: Any])?["sessionId"] as? String == "s")

        let reply = try object(ACP.reply(to: .string("r-1"), result: ["ok": true]))
        #expect(reply["id"] as? String == "r-1")
        let refusal = try object(ACP.reply(to: .number(3), errorCode: -32601, message: "no"))
        #expect(refusal["id"] as? Int == 3)
        #expect((refusal["error"] as? [String: Any])?["code"] as? Int == -32601)
    }

    @Test("A new session names Deck's MCP server and, where taken, the system prompt")
    func newSession() throws {
        let server = ACPServer(name: "deck", command: "/bin/deckclip", arguments: ["mcp", "agent"], environment: ["B": "2", "A": "1"])
        let params = ACP.newSessionParams(cwd: "/w", servers: [server], systemPrompt: "Be brief.")
        #expect(params["cwd"] as? String == "/w")
        let servers = try #require(params["mcpServers"] as? [[String: Any]])
        #expect(servers.first?["name"] as? String == "deck")
        #expect(servers.first?["args"] as? [String] == ["mcp", "agent"])
        let environment = try #require(servers.first?["env"] as? [[String: String]])
        #expect(environment == [["name": "A", "value": "1"], ["name": "B", "value": "2"]])
        let meta = try #require(params["_meta"] as? [String: Any])
        let antigravity = try #require(meta["antigravity"] as? [String: Any])
        #expect((antigravity["systemPrompt"] as? [String: Any])?["append"] as? String == "Be brief.")

        #expect(ACP.newSessionParams(cwd: "/w", servers: [], systemPrompt: nil)["_meta"] == nil)
    }

    @Test("Deck offers no files or terminals to the agent")
    func initialize() throws {
        let params = ACP.initializeParams(clientVersion: "3.0")
        #expect(params["protocolVersion"] as? Int == 1)
        let capabilities = try #require(params["clientCapabilities"] as? [String: Any])
        #expect(capabilities["terminal"] as? Bool == false)
        #expect((capabilities["fs"] as? [String: Bool]) == ["readTextFile": false, "writeTextFile": false])
    }

    // MARK: Reading

    @Test("Responses, requests and notifications are told apart")
    func parsing() throws {
        guard case .response(let id, let result, let error) = try #require(ACP.parse(Data(#"{"jsonrpc":"2.0","id":2,"result":{"sessionId":"s"}}"#.utf8))) else {
            Issue.record("expected a response")
            return
        }
        #expect(id == 2)
        #expect(result["sessionId"] as? String == "s")
        #expect(error == nil)

        guard case .response(_, _, let failure) = try #require(ACP.parse(Data(#"{"id":3,"error":{"code":-32000,"message":"Authentication required","data":{"message":"Run agent login first"}}}"#.utf8))) else {
            Issue.record("expected an error response")
            return
        }
        #expect(failure == ACPError(code: -32000, message: "Run agent login first"))
        #expect(failure?.needsSignIn == true)

        guard case .request(let requestID, let method, _) = try #require(ACP.parse(Data(#"{"id":"p-1","method":"session/request_permission","params":{}}"#.utf8))) else {
            Issue.record("expected a request")
            return
        }
        #expect(requestID == .string("p-1"))
        #expect(method == "session/request_permission")

        guard case .notification(let name, _) = try #require(ACP.parse(Data(#"{"method":"session/update","params":{"sessionId":"s"}}"#.utf8))) else {
            Issue.record("expected a notification")
            return
        }
        #expect(name == "session/update")
        #expect(ACP.parse(Data("not json".utf8)) == nil)
    }

    @Test("Session updates become text, tool starts and context usage")
    func updates() {
        #expect(update(#"{"update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"Hi"}}}"#) == .text("Hi"))
        #expect(update(#"{"update":{"sessionUpdate":"tool_call","toolCallId":"c1","name":"mcp_deck_search_clipboard","title":"Run"}}"#)
            == .toolStarted(id: "c1", name: "mcp_deck_search_clipboard"))
        #expect(update(#"{"update":{"sessionUpdate":"tool_call","toolCallId":"c2","title":"Read file"}}"#) == .toolStarted(id: "c2", name: "Read file"))
        #expect(update(#"{"update":{"sessionUpdate":"usage_update","used":15000,"size":1048576}}"#) == .contextUsage(used: 15000, size: 1_048_576))
        #expect(update(#"{"update":{"sessionUpdate":"agent_thought_chunk","content":{"type":"text","text":"…"}}}"#) == nil)
        #expect(update(#"{"update":{"sessionUpdate":"user_message_chunk","content":{"type":"text","text":"old"}}}"#) == nil)
    }

    @Test("A prompt's stop reason says how the turn ended")
    func stopReasons() {
        #expect(ACP.turnEnd(fromPromptResult: ["stopReason": "end_turn"]) == .completed)
        #expect(ACP.turnEnd(fromPromptResult: ["stopReason": "cancelled"]) == .cancelled)
        #expect(ACP.turnEnd(fromPromptResult: ["stopReason": "max_tokens"]) == .failed("max_tokens"))
        #expect(ACP.turnEnd(fromPromptResult: [:]) == .completed)
    }

    @Test("Permission is answered with the agent's own allow-once or reject-once option")
    func permissions() {
        let options: [String: Any] = ["options": [
            ["optionId": "always", "kind": "allow_always"],
            ["optionId": "once", "kind": "allow_once"],
            ["optionId": "no", "kind": "reject_once"]
        ]]
        #expect(ACP.permissionResult(options, allow: true)["outcome"] as? [String: String] == ["outcome": "selected", "optionId": "once"])
        #expect(ACP.permissionResult(options, allow: false)["outcome"] as? [String: String] == ["outcome": "selected", "optionId": "no"])
        let onlyAlways: [String: Any] = ["options": [["optionId": "always", "kind": "allow_always"]]]
        #expect(ACP.permissionResult(onlyAlways, allow: true)["outcome"] as? [String: String] == ["outcome": "selected", "optionId": "always"])
        #expect(ACP.permissionResult(onlyAlways, allow: false)["outcome"] as? [String: String] == ["outcome": "cancelled"])
    }

    @Test("Only a session's own Deck tools, named exactly, are allowed", arguments: [
        (#"{"toolCall":{"name":"mcp_deck_lookup"}}"#, true),
        (#"{"toolCall":{"name":"mcp__deck__search_clipboard"}}"#, true),
        (#"{"toolCall":{"name":"mcp_deck_delete_everything"}}"#, false),
        (#"{"toolCall":{"name":"mcp_decks_lookup"}}"#, false),
        (#"{"toolCall":{"title":"Run mcp_deck_lookup"}}"#, false),
        (#"{"toolCall":{"name":"read_file","title":"File /tmp/a mcp_deck_lookup"}}"#, false),
        (#"{"toolCall":{"name":"run_command","rawInput":{"serverName":"deck"}}}"#, false),
        (#"{"name":"mcp_deck_lookup"}"#, false)
    ])
    func deckTools(json: String, allowed: Bool) {
        let params = AgentJSONLine.decode(Data(json.utf8)) ?? [:]
        #expect(ACP.asksForTool(params, server: "deck", tools: ["lookup", "search_clipboard"]) == allowed)
    }
}
