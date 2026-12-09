import Foundation
import Testing

@Suite("What another device sees of an answer")
struct RemoteAnswerTests {
    private func entry(_ id: String, _ text: String, _ role: RemoteAnswer.Entry.Role = .assistant) -> RemoteAnswer.Entry {
        RemoteAnswer.Entry(id: id, role: role, text: text)
    }

    @Test("A text goes on until a tool is used, and what follows is a new entry")
    func order() {
        var answer = RemoteAnswer()
        answer.ask("Find the invoice")
        #expect(!answer.hasText)
        answer.write("\n")
        #expect(answer.entries.count == 1)
        answer.write("I look")
        answer.write(" for it.\n\n")
        answer.use("search_clipboard", call: "a", title: "Search", detail: "invoice", outcome: .running)
        answer.write("\n\nHere it")
        answer.use("search_clipboard", call: "a", title: "Search", detail: "invoice", outcome: .done)
        #expect(answer.entries.map(\.text) == ["Find the invoice", "I look for it.", "Search", "Here it"])
        #expect(answer.entries.map(\.role) == [.person, .assistant, .tool, .assistant])
        #expect(answer.entries[2].outcome == .done)
        #expect(answer.entries[2].tool == "search_clipboard")
        answer.write(" is.")
        #expect(answer.entries.last?.text == "Here it is.")
        #expect(Set(answer.entries.map(\.id)).count == 4)
    }

    @Test("Entries keep their ids while they grow")
    func ids() {
        var answer = RemoteAnswer()
        answer.ask("?")
        answer.write("a")
        let ids = answer.entries.map(\.id)
        answer.write("b")
        answer.use("t", call: "1", title: "T", detail: nil, outcome: .running)
        #expect(Array(answer.entries.map(\.id).prefix(2)) == ids)
        let tool = answer.entries[2].id
        answer.use("t", call: "1", title: "T", detail: "more", outcome: .failed)
        #expect(answer.entries[2].id == tool)
        #expect(answer.entries[2].detail == "more")
    }

    @Test("An id that a model uses again is another call")
    func repeatedCalls() {
        var answer = RemoteAnswer()
        answer.use("t", call: "call_0", title: "T", detail: "first", outcome: .running)
        answer.use("t", call: "call_0", title: "T", detail: "first", outcome: .done)
        answer.use("t", call: "call_0", title: "T", detail: "second", outcome: .running)
        answer.use("t", call: "call_0", title: "T", detail: "second", outcome: .denied)
        #expect(answer.entries.map(\.detail) == ["first", "second"])
        #expect(answer.entries.map(\.outcome) == [.done, .denied])
    }

    @Test("The end leaves out tools that did not finish")
    func end() {
        var answer = RemoteAnswer()
        answer.ask("?")
        answer.write("Text ")
        answer.use("t", call: "1", title: "T", detail: nil, outcome: .running)
        answer.end()
        #expect(answer.entries.map(\.text) == ["?", "Text"])
    }

    @Test("What fits stays as it is")
    func short() {
        let entries = [entry("a", "one"), entry("b", "two")]
        #expect(RemoteAnswer.newest(of: entries, limit: 10_000) == entries)
        #expect(RemoteAnswer.newest(of: [], limit: 10_000).isEmpty)
    }

    @Test("The oldest is cut, the end stays, and a mark says so")
    func cut() {
        let long = String(repeating: "old ", count: 1_000) + "end"
        let entries = [entry("a", "first", .person), entry("b", long), entry("c", "last")]
        let cut = RemoteAnswer.newest(of: entries, limit: 2_000)
        #expect(cut.map(\.id) == ["cut", "b", "c"])
        #expect(cut[0].text == "…")
        #expect(cut[1].text.hasSuffix("old end"))
        #expect(long.hasSuffix(cut[1].text))
        #expect(cut[1].text.count > 1_000)
        #expect(cut[2].text == "last")
    }

    @Test("Only so many entries, and a mark for the others")
    func most() {
        let entries = (0..<250).map { entry("\($0)", "text \($0)") }
        let newest = RemoteAnswer.newest(of: entries, limit: .max / 2, most: 200)
        #expect(newest.count == 201)
        #expect(newest[0].id == "cut")
        #expect(newest[1].id == "50")
        #expect(newest.last?.id == "249")
    }

    private struct Line: Encodable {
        var id: String
        var role: String
        var text: String
        var detail: String?
        var tool: String?
        var outcome: String?
    }

    /// The limit is about JSON, where a line break or a quote takes more than it does in memory.
    @Test("The JSON of what is kept is within the limit", arguments: ["plain ", "\n\"/\\", "\u{1}", "中文内容", "👩‍👩‍👧‍👦"])
    func limit(piece: String) throws {
        let entries = (0..<40).map { number in
            let isTool = number % 3 == 0
            return RemoteAnswer.Entry(
                id: "entry \(number)", role: isTool ? .tool : .assistant, text: String(repeating: piece, count: isTool ? 2 : 50 * number), detail: piece,
                tool: isTool ? "search_clipboard" : nil, outcome: isTool ? .running : nil)
        }
        for limit in [1_000, 20_000, 100_000] {
            let kept = RemoteAnswer.newest(of: entries, limit: limit)
            let lines = kept.map { Line(id: $0.id, role: "assistant", text: $0.text, detail: $0.detail, tool: $0.tool, outcome: $0.outcome.map { _ in "running" }) }
            let size = try JSONEncoder().encode(lines).count
            #expect(size <= limit)
            #expect(size > limit / 2)
        }
    }
}
