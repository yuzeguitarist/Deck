import Foundation
import Testing

/// What a turn sends an agent, and when a chat can go on with the agent's session.
@Suite("Agent turns and sessions")
struct AgentSessionTests {
    // MARK: Turn text

    @Test("A turn on a session that has everything is just the message")
    func plainTurn() {
        #expect(AgentTurnText(message: "Hello").text == "Hello")
        #expect(AgentTurnText(context: "  \n", message: "Hello").text == "Hello")
    }

    @Test("A new session gets the instructions, the conversation so far and the context first")
    func openingTurn() {
        let text = AgentTurnText(
            instructions: "Be brief.",
            history: [AgentHistoryEntry(role: .user, text: "Hi"), AgentHistoryEntry(role: .assistant, text: "Hello!")],
            context: "Memory: likes tea",
            message: "And now?"
        ).text
        #expect(text == """
        <deck_instructions>
        Be brief.
        </deck_instructions>

        <deck_history>
        The earlier part of this conversation, oldest first. Answer the message after this block.
        <user>
        Hi
        </user>
        <assistant>
        Hello!
        </assistant>
        </deck_history>

        <deck_context>
        Memory: likes tea
        </deck_context>

        And now?
        """)
    }

    @Test("History beyond the budget loses its oldest messages, and says so")
    func historyBudget() throws {
        let entries = (1...5).map { AgentHistoryEntry(role: $0.isMultiple(of: 2) ? .assistant : .user, text: String(repeating: "\($0)", count: 10)) }
        let history = try #require(AgentTurnText.history(entries, budget: 70))
        #expect(history.contains("older messages were left out"))
        #expect(history.contains(String(repeating: "5", count: 10)))
        #expect(history.contains(String(repeating: "4", count: 10)))
        #expect(!history.contains(String(repeating: "1", count: 10)))
    }

    @Test("A newest message longer than the budget keeps its end, in whole characters")
    func longNewestMessage() throws {
        let text = "start" + String(repeating: "中", count: 100) + "end"
        let history = try #require(AgentTurnText.history([AgentHistoryEntry(role: .user, text: text)], budget: 100))
        #expect(history.contains("中end"))
        #expect(!history.contains("start"))
        #expect(AgentTurnText.history([AgentHistoryEntry(role: .user, text: " ")], budget: 100) == nil)
    }

    @Test("Within an agent's limit the history gives way, never the message")
    func messageLimit() {
        let history = (1...50).map { AgentHistoryEntry(role: .user, text: "old message \($0) " + String(repeating: "x", count: 200)) }
        let message = "What did I ask first?"
        let text = AgentTurnText(instructions: "Rules", history: history, message: message, limit: 2_000).text
        #expect(text.utf8.count <= 2_000)
        #expect(text.hasPrefix("<deck_instructions>\nRules"))
        #expect(text.hasSuffix(message))
        #expect(text.contains("old message 50"))
        #expect(!text.contains("old message 1 "))
        #expect(text.contains("older messages were left out"))
    }

    // MARK: Ledger

    private var ledger: AgentSessionLedger {
        AgentSessionLedger(tool: "claudeCode", sessionID: "s", userMessages: ["a", "b"], context: nil)
    }

    @Test("A session continues only a chat whose earlier messages it has seen exactly")
    func continuity() {
        #expect(ledger.canContinue(tool: "claudeCode", earlierUserMessages: ["a", "b"]))
        // Regenerating the last answer: the session saw a message the chat no longer has.
        #expect(!ledger.canContinue(tool: "claudeCode", earlierUserMessages: ["a"]))
        // Compacted history, or a message the session never got.
        #expect(!ledger.canContinue(tool: "claudeCode", earlierUserMessages: ["summary", "b"]))
        #expect(!ledger.canContinue(tool: "claudeCode", earlierUserMessages: ["a", "b", "c"]))
        // Another agent answered in between.
        #expect(!ledger.canContinue(tool: "cursor", earlierUserMessages: ["a", "b"]))
    }

    @Test("Context is sent again only when it changed")
    func context() {
        var ledger = ledger
        #expect(ledger.contextToSend(" memories ") == "memories")
        ledger.record(userMessage: "c", context: "memories")
        #expect(ledger.userMessages == ["a", "b", "c"])
        #expect(ledger.contextToSend("memories") == nil)
        #expect(ledger.contextToSend("memories, updated") == "memories, updated")
        #expect(ledger.contextToSend("   ") == nil)
    }

    @Test("Fingerprints are FNV-1a and stable across launches")
    func fingerprints() {
        #expect(AgentSessionLedger.fingerprint("") == "cbf29ce484222325")
        #expect(AgentSessionLedger.fingerprint("a") == "af63dc4c8601ec8c")
        #expect(AgentSessionLedger.fingerprint("中文") == AgentSessionLedger.fingerprint("中文"))
    }

    @Test("A ledger survives being written and read back")
    func codable() throws {
        let data = try JSONEncoder().encode(ledger)
        #expect(try JSONDecoder().decode(AgentSessionLedger.self, from: data) == ledger)
    }
}
