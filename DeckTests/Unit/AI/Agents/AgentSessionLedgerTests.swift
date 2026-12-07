import Foundation
import Testing

/// When a chat can go on with an agent's session.
@Suite("Agent session ledger")
struct AgentSessionLedgerTests {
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
