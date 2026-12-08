// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

/// How a chat shares a model's context window, in tokens.
nonisolated struct AIContextBudget: Equatable, Sendable {
    /// What the model can read and write at once.
    let window: Int

    /// Kept free for the answer, its tool calls and what they return.
    var answerRoom: Int {
        min(max(window / 5, 1_500), 40_000, window / 2)
    }

    /// A longer chat is shortened before it is sent. Beyond a certain length a chat only gets slower,
    /// dearer and less accurate, however much the model could still take.
    var limit: Int {
        min(window - answerRoom, 160_000)
    }

    /// How much a request may grow to while one answer calls tools.
    var limitWithinAnswer: Int {
        window - answerRoom / 2
    }

    /// How much of the end of a chat stays word for word when the rest is summarized.
    var recentRoom: Int {
        min(limit / 4, 24_000)
    }

    /// How much of a chat goes into one request for a summary.
    var summaryRoom: Int {
        min(limit * 3 / 4, 60_000)
    }

    /// Where the part that stays word for word begins: as many whole turns as fit into `room`, and at
    /// least the last one. `sizes` are the messages' tokens, `turns` the places turns begin at. Nil
    /// when nothing after `done` would be left to summarize.
    static func recentStart(sizes: [Int], turns: [Int], after done: Int, room: Int) -> Int? {
        guard var start = turns.last else { return nil }
        for turn in turns.reversed() {
            guard sizes[turn...].reduce(0, +) <= room else { break }
            start = turn
        }
        return start > done ? start : nil
    }
}
