import Foundation
import Testing

/// The output of Claude Code, the Cursor CLI and the Antigravity CLI is read into text and an end,
/// and tool calls written into an answer are found and kept out of sight.
@Suite("Agent command-line output")
struct AgentCLIStreamTests {
    private func lines(_ objects: [String]) -> Data {
        Data(objects.map { $0 + "\n" }.joined().utf8)
    }

    private func events(_ flavor: AgentCLIFlavor, _ objects: [String]) -> [AgentCLIEvent] {
        var parser = AgentCLIStreamParser(flavor: flavor)
        return parser.feed(lines(objects)) + parser.finish()
    }

    // MARK: Claude Code

    @Test("Claude Code's partial messages arrive as text deltas, then the result")
    func claudeStream() {
        let result = events(.claudeCode, [
            #"{"type":"system","subtype":"init"}"#,
            #"{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"text_delta","text":"Hel"}}}"#,
            #"{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"text_delta","text":"lo"}}}"#,
            #"{"type":"assistant","message":{"content":[{"type":"text","text":"Hello"}]}}"#,
            #"{"type":"result","subtype":"success","is_error":false,"result":"Hello"}"#
        ])
        #expect(result == [.textDelta("Hel"), .textDelta("lo"), .finished(text: "Hello")])
    }

    @Test("Without partial messages the whole message is the text")
    func claudeWholeMessage() {
        let result = events(.claudeCode, [
            #"{"type":"assistant","message":{"content":[{"type":"text","text":"Hi "},{"type":"tool_use"},{"type":"text","text":"there"}]}}"#,
            #"{"type":"result","subtype":"success","result":"Hi there"}"#
        ])
        #expect(result == [.textDelta("Hi there"), .finished(text: "Hi there")])
    }

    @Test("A failed Claude Code run reports why")
    func claudeFailure() {
        #expect(events(.claudeCode, [#"{"type":"result","subtype":"error_max_turns","is_error":true,"result":""}"#])
            == [.failed("error_max_turns")])
        #expect(events(.claudeCode, [#"{"type":"result","subtype":"error_during_execution","errors":["Not logged in"]}"#])
            == [.failed("Not logged in")])
    }

    @Test("Lines split across reads, even inside a character, are read whole")
    func splitReads() {
        let whole = lines([
            #"{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"text_delta","text":"中文 👩‍💻"}}}"#,
            #"{"type":"result","subtype":"success","result":"中文 👩‍💻"}"#
        ])
        var parser = AgentCLIStreamParser(flavor: .claudeCode)
        var result: [AgentCLIEvent] = []
        var index = whole.startIndex
        while index < whole.endIndex {
            let end = whole.index(index, offsetBy: 7, limitedBy: whole.endIndex) ?? whole.endIndex
            result += parser.feed(whole[index..<end])
            index = end
        }
        result += parser.finish()
        #expect(result == [.textDelta("中文 👩‍💻"), .finished(text: "中文 👩‍💻")])
    }

    @Test("A last line without a newline is read when the output ends")
    func lastLineWithoutNewline() {
        var parser = AgentCLIStreamParser(flavor: .claudeCode)
        #expect(parser.feed(Data(#"{"type":"result","subtype":"success","result":"ok"}"#.utf8)).isEmpty)
        #expect(parser.finish() == [.finished(text: "ok")])
    }

    @Test("Lines that are not JSON are skipped")
    func noise() {
        #expect(events(.claudeCode, ["warning: something", "", "{"]).isEmpty)
    }

    // MARK: Cursor

    @Test("Cursor messages that repeat the answer so far report only what is new")
    func cursorStream() {
        let result = events(.cursor, [
            #"{"type":"assistant","message":{"content":[{"type":"text","text":"Hel"}]}}"#,
            #"{"type":"assistant","message":{"content":[{"type":"text","text":"Hello"}]}}"#,
            #"{"type":"assistant","message":{"content":[{"type":"text","text":" world"}]}}"#,
            #"{"type":"result","subtype":"success","result":"Hello world"}"#
        ])
        #expect(result == [.textDelta("Hel"), .textDelta("lo"), .textDelta(" world"), .finished(text: "Hello world")])
    }

    @Test("A Cursor error ends the run")
    func cursorError() {
        #expect(events(.cursor, [#"{"type":"error","message":"Authentication required"}"#]) == [.failed("Authentication required")])
    }

    // MARK: Antigravity

    @Test("Antigravity's response steps arrive as text deltas, then the result")
    func antigravityStream() {
        let result = events(.antigravity, [
            #"{"event":"step_update","step_update":{"step_type":"planning","text_delta":"thinking"}}"#,
            #"{"event":"step_update","step_update":{"step_type":"agent_response","text_delta":"Hi"}}"#,
            #"{"event":"step_update","step_update":{"step_type":"agent_response","text_delta":"!"}}"#,
            #"{"event":"result","result":{"status":"SUCCESS","response":"Hi!"}}"#
        ])
        #expect(result == [.textDelta("Hi"), .textDelta("!"), .finished(text: "Hi!")])
    }

    @Test("An Antigravity run that did not succeed reports its error")
    func antigravityFailure() {
        #expect(events(.antigravity, [#"{"event":"result","result":{"status":"FAILED","error":"quota exceeded"}}"#])
            == [.failed("quota exceeded")])
    }

    // MARK: Tool calls in the answer

    @Test("Tool calls are taken out of the answer, with their arguments")
    func extractCalls() {
        let answer = """
        Let me look.
        <deck_tool_call>{"name":"search","arguments":{"query":"x","limit":3}}</deck_tool_call>
        <deck_tool_call>{"name":"recent"}</deck_tool_call>
        """
        let (visible, calls) = AgentToolRelay.extract(from: answer)
        #expect(visible == "Let me look.")
        #expect(calls == [
            AgentToolRelay.Call(name: "search", arguments: #"{"limit":3,"query":"x"}"#),
            AgentToolRelay.Call(name: "recent", arguments: "{}")
        ])
    }

    @Test("A malformed or unfinished call is dropped from the answer")
    func malformedCalls() {
        let (visible, calls) = AgentToolRelay.extract(from: "A<deck_tool_call>not json</deck_tool_call>B<deck_tool_call>{\"name\":")
        #expect(visible == "AB")
        #expect(calls.isEmpty)
    }

    @Test("The tool instructions name every tool and the call format")
    func instructions() {
        #expect(AgentToolRelay.instructions(for: []).isEmpty)
        let text = AgentToolRelay.instructions(for: [
            AgentToolRelay.Tool(name: "search", description: "Finds items", parameters: #"{"type":"object"}"#)
        ])
        #expect(text.contains("- search: Finds items"))
        #expect(text.contains(AgentToolRelay.openTag) && text.contains(AgentToolRelay.closeTag))
    }

    @Test("A call never shows while the answer streams, even when its tag is split")
    func filterSplitTag() {
        var filter = AgentToolCallTextFilter()
        var shown = ""
        for chunk in ["Hello <deck_to", "ol_call>{\"name\":\"search\"}</deck_", "tool_call> bye"] {
            shown += filter.consume(chunk)
            #expect(!shown.contains("deck_tool_call") && !shown.contains("search"))
        }
        shown += filter.finish()
        #expect(shown == "Hello  bye")
    }

    @Test("Text that only looks like the start of a tag is shown once it is clearly not one")
    func filterLookalike() {
        var filter = AgentToolCallTextFilter()
        #expect(filter.consume("x <de") == "x ")
        #expect(filter.consume("ar") == "<dear")
        #expect(filter.consume("a < b") == "a < b")
        #expect(filter.finish().isEmpty)
    }

    @Test("An unfinished call at the end is not shown")
    func filterUnfinishedCall() {
        var filter = AgentToolCallTextFilter()
        #expect(filter.consume("Done.<deck_tool_call>{\"name\"") == "Done.")
        #expect(filter.finish().isEmpty)
    }
}
