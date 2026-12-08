// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#if DEBUG
import AppKit

/// Going from one chat to another.
extension AIChatStage {
    /// The other chat takes the place of the one before it in one step: never both, never neither, and at its end.
    func switching() async throws {
        startOver()
        AIChatMotion.isReducedInCheck = false
        defer { AIChatMotion.isReducedInCheck = true }
        // Little more than fits the window, which is what used to glide, and much more.
        let answers = ["甲": "甲的开头\n\n" + AIChatWindowCheck.answer, "乙": "乙的开头\n\n" + (1...9).map { "第 \($0) 段" }.joined(separator: "\n\n")]
        for (name, answer) in answers.sorted(by: { $0.key < $1.key }) {
            model.startNew()
            try await ask("\(name)的问题", .text(answer))
        }
        model.showHistory(true)
        try await settle(600)
        for (name, other) in [("甲", "乙"), ("乙", "甲"), ("甲", "乙")] {
            guard let chat = model.history.visibleChats.first(where: { $0.title == "\(name)的问题" }) else {
                throw AIChatWindowCheck.Failure(description: "a chat is missing")
            }
            model.open(chat)
            try expect(model.shownChat == chat.id, "the chat that was pressed is not marked at once")
            var isThere = false
            for step in 0..<80 {
                let (new, old) = (texts.contains { $0.string.contains("\(name)的问题") }, texts.contains { $0.string.contains("\(other)的问题") })
                try expect(new != old, new ? "both chats are shown in step \(step)" : "no chat is shown in step \(step)")
                try expect(!model.thread.isEmpty, "the window takes the chat for a new one in step \(step)")
                if new {
                    isThere = true
                    guard let scrollView = model.scroller?.scrollView, let content = scrollView.documentView else { continue }
                    let distance = content.frame.height - scrollView.contentView.bounds.maxY
                    try expect(distance < 1 || content.frame.height <= scrollView.contentView.bounds.height, "the chat is \(distance) from its end in step \(step)")
                }
                try await settle(5)
            }
            try expect(isThere, "the chat does not open")
        }
        // What is sent right after pressing a chat belongs to that one.
        guard let chat = model.history.visibleChats.first(where: { $0.title == "乙的问题" }) else { return }
        standIn.script = [.text("好的。")]
        write("接着说")
        model.open(chat)
        model.submit()
        for _ in 0..<200 where model.thread.lastMessage?.message.content.text != "接着说" { try await settle(5) }
        try expect(model.thread.conversation?.id == chat.id, "a message went to another chat than the one that was pressed")
        try await answered()
        model.showHistory(false)
        try await settle(400)
    }
}
#endif
