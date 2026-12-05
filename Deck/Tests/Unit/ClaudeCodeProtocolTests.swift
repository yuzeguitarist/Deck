import Foundation
import Testing

/// Lines written to a running Claude Code and lines read back from it.
@Suite("Claude Code protocol")
struct ClaudeCodeProtocolTests {
    private func object(_ line: Data) throws -> [String: Any] {
        #expect(line.last == 0x0A)
        return try #require(AgentJSONLine.decode(line.dropLast()))
    }

    private func read(_ lines: [String]) -> [ClaudeCodeOutput] {
        var reader = ClaudeCodeOutputReader()
        return lines.flatMap { reader.read(Data($0.utf8), at: Date(timeIntervalSince1970: 100)) }
    }

    // MARK: Input

    @Test("A user turn is one line with the text as a content block")
    func userTurn() throws {
        let message = try object(ClaudeCodeInput.user("Hi / there"))
        #expect(message["type"] as? String == "user")
        #expect(message["parent_tool_use_id"] is NSNull)
        let content = try #require((message["message"] as? [String: Any])?["content"] as? [[String: Any]])
        #expect(content.count == 1)
        #expect(content[0]["type"] as? String == "text")
        #expect(content[0]["text"] as? String == "Hi / there")
    }

    @Test("Control requests carry their id and subtype")
    func controls() throws {
        let interrupt = try object(ClaudeCodeInput.interrupt(requestID: "i-1"))
        #expect(interrupt["type"] as? String == "control_request")
        #expect(interrupt["request_id"] as? String == "i-1")
        #expect((interrupt["request"] as? [String: Any])?["subtype"] as? String == "interrupt")

        let model = try object(ClaudeCodeInput.setModel("sonnet", requestID: "m-1"))
        let request = try #require(model["request"] as? [String: Any])
        #expect(request["subtype"] as? String == "set_model")
        #expect(request["model"] as? String == "sonnet")
    }

    // MARK: Output

    @Test("The start of a turn names the session and the servers that did not connect")
    func ready() {
        let output = read([
            #"{"type":"system","subtype":"init","session_id":"s-1","model":"claude-haiku","mcp_servers":[{"name":"deck","status":"connected"},{"name":"other","status":"failed"}]}"#,
            #"{"type":"system","subtype":"status","status":"requesting"}"#
        ])
        #expect(output == [.ready(sessionID: "s-1", model: "claude-haiku", failedServers: ["other"])])
    }

    @Test("Streamed text is not repeated by the whole message that follows it")
    func streamedText() {
        let output = read([
            #"{"type":"stream_event","event":{"type":"message_start","message":{"id":"m1"}}}"#,
            #"{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"text_delta","text":"Hel"}}}"#,
            #"{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"text_delta","text":"lo"}}}"#,
            #"{"type":"assistant","message":{"id":"m1","content":[{"type":"text","text":"Hello"}]}}"#,
            #"{"type":"result","subtype":"success","is_error":false,"result":"Hello"}"#
        ])
        #expect(output == [.event(.text("Hel")), .event(.text("lo")), .event(.turnEnded(.completed))])
    }

    @Test("A message that did not stream is read whole")
    func wholeMessage() {
        let output = read([
            #"{"type":"assistant","message":{"id":"m2","content":[{"type":"text","text":"Hi "},{"type":"text","text":"there"}]}}"#
        ])
        #expect(output == [.event(.text("Hi ")), .event(.text("there"))])
    }

    @Test("A tool use is reported once, when it starts")
    func toolUse() {
        let output = read([
            #"{"type":"stream_event","event":{"type":"message_start","message":{"id":"m3"}}}"#,
            #"{"type":"stream_event","event":{"type":"content_block_start","content_block":{"type":"tool_use","id":"t1","name":"mcp__deck__search_clipboard"}}}"#,
            #"{"type":"assistant","message":{"id":"m3","content":[{"type":"tool_use","id":"t1","name":"mcp__deck__search_clipboard","input":{}}]}}"#
        ])
        #expect(output == [.event(.toolStarted(id: "t1", name: "mcp__deck__search_clipboard"))])
    }

    @Test("A failed turn reports the clearest reason given")
    func failures() {
        #expect(read([#"{"type":"result","subtype":"success","is_error":true,"result":"Credit balance is too low"}"#])
            == [.event(.turnEnded(.failed("Credit balance is too low")))])
        #expect(read([#"{"type":"result","subtype":"error_during_execution","is_error":true,"errors":["No conversation found with session ID: x"]}"#])
            == [.event(.turnEnded(.failed("No conversation found with session ID: x")))])
        #expect(read([#"{"type":"result","subtype":"error_max_turns","is_error":true}"#])
            == [.event(.turnEnded(.failed("error_max_turns")))])
    }

    @Test("Answers to control requests are matched by id")
    func controlResponses() {
        let output = read([
            #"{"type":"control_response","response":{"subtype":"success","request_id":"m-1","response":{"model":"sonnet"}}}"#,
            #"{"type":"control_response","response":{"subtype":"error","request_id":"m-2","error":"Unknown model"}}"#
        ])
        #expect(output == [.controlResponse(requestID: "m-1", error: nil), .controlResponse(requestID: "m-2", error: "Unknown model")])
    }

    @Test("The limits reported while answering become the plan's usage")
    func rateLimits() throws {
        let output = read([
            #"{"type":"rate_limit_event","rate_limit_info":{"status":"allowed","unifiedWindows":{"five_hour":{"utilization":0.13,"resetsAt":1796494200},"seven_day":{"utilization":0.3,"resetsAt":1797033600}}}}"#
        ])
        guard case .event(.planUsage(let usage)) = try #require(output.first) else {
            Issue.record("expected plan usage")
            return
        }
        #expect(usage.windows.map(\.span) == [.fiveHours, .weekly])
        #expect(usage.windows.map(\.used) == [0.13, 0.3])
        #expect(usage.windows[0].resetsAt == Date(timeIntervalSince1970: 1_796_494_200))
        #expect(usage.readAt == Date(timeIntervalSince1970: 100))
    }

    @Test("Lines Deck does not use are skipped")
    func otherLines() {
        #expect(read([
            "not json",
            #"{"type":"tool_progress","heartbeat":true}"#,
            #"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"t1"}]}}"#
        ]).isEmpty)
    }
}

/// Byte streams split into lines.
@Suite("Agent line buffer")
struct AgentLineBufferTests {
    @Test("Lines split across reads, even inside a character, come out whole")
    func splitReads() {
        let whole = Data("中文 👩‍💻\r\nsecond\n\nthird".utf8)
        var buffer = AgentLineBuffer()
        var lines: [Data] = []
        var index = whole.startIndex
        while index < whole.endIndex {
            let end = whole.index(index, offsetBy: 3, limitedBy: whole.endIndex) ?? whole.endIndex
            lines += buffer.append(whole[index..<end])
            index = end
        }
        #expect(lines.map { String(decoding: $0, as: UTF8.self) } == ["中文 👩‍💻", "second"])
        #expect(buffer.finish().map { String(decoding: $0, as: UTF8.self) } == "third")
        #expect(buffer.finish() == nil)
    }
}
