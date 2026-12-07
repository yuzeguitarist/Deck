// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Testing

@Suite("How a chat shares a model's context")
struct AIContextBudgetTests {
    @Test("Every window leaves room for an answer", arguments: [2_048, 4_096, 8_192, 32_768, 128_000, 200_000, 1_000_000])
    func rooms(window: Int) {
        let budget = AIContextBudget(window: window)
        #expect(window - budget.limit >= min(1_500, window / 2))
        #expect(budget.limit >= min(window / 2, 160_000))
        #expect(budget.limit <= 160_000)
        #expect(budget.limitWithinAnswer < window && budget.limitWithinAnswer >= budget.limit)
        #expect(budget.recentRoom < budget.limit && budget.summaryRoom < budget.limit)
    }

    @Test("Whole turns stay word for word, the last one always")
    func recentTurns() {
        // Three turns: a question, a tool call with its result, an answer.
        let sizes = [10, 5, 300, 20, 10, 40, 10, 5, 200, 30]
        func start(room: Int, after done: Int = 0) -> Int? {
            AIContextBudget.recentStart(sizes: sizes, turns: [0, 4, 6], after: done, room: room)
        }
        #expect(start(room: 250) == 6)
        #expect(start(room: 300) == 4)
        #expect(start(room: 10) == 6)
        #expect(start(room: 10, after: 6) == nil)
        #expect(start(room: 10_000) == nil)
        #expect(AIContextBudget.recentStart(sizes: [], turns: [], after: 0, room: 100) == nil)
    }
}
