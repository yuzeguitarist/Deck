// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#if DEBUG
import AppKit

/// Stopping an answer.
extension AIChatStage {
    func stopping() async throws {
        try await stoppingAtOnce()
        try await stoppingWhileStarting()
        try await stoppingOnceSaved()
        try await stoppingQuestion()
    }

    /// Stopping right after sending ends the answer before the service has begun it, in a new chat and
    /// in one with messages.
    private func stoppingAtOnce() async throws {
        for hasMessages in [false, true] {
            startOver()
            if hasMessages { try await ask("先说一句", .text("好的。")) }
            standIn.script = [.text("停下后不该写出的回答")]
            write("马上停下")
            model.submit()
            model.thread.stop()
            try await answered()
            let chat = hasMessages ? "a chat with messages" : "a new chat"
            try expect(model.thread.lastAnswer == nil, "an answer stopped before it began goes on in \(chat): \(model.thread.lastAnswer?.text ?? "")")
            try expect(model.thread.failure == nil, "stopping in \(chat) is shown as an error: \(model.thread.failure?.text ?? "")")
        }
        startOver()
    }

    /// Stopping while the service starts the answer, which it counts as answering, ends it before it begins.
    private func stoppingWhileStarting() async throws {
        startOver()
        try await ask("先说一句", .text("好的。"))
        guard let chat = model.thread.conversation?.id else { throw AIChatWindowCheck.Failure(description: "the chat was not saved") }
        standIn.script = [.text("停下后不该写出的回答")]
        write("开始时停下")
        model.submit()
        for _ in 0..<1_000 where !AIService.shared.isAnswering(chat) { await Task.yield() }
        try expect(AIService.shared.isAnswering(chat), "the answer does not start")
        model.thread.stop()
        try await answered()
        try expect(model.thread.lastAnswer == nil, "an answer stopped while it started goes on: \(model.thread.lastAnswer?.text ?? "")")
        try expect(model.thread.failure == nil, "stopping while the answer starts is shown as an error: \(model.thread.failure?.text ?? "")")
        startOver()
    }

    /// Stopping once the message is saved, while the service still starts the answer, keeps the message in
    /// the chat, once, and ends the answer before it begins. Whoever sent it is told it was sent.
    private func stoppingOnceSaved() async throws {
        startOver()
        try await ask("先说一句", .text("好的。"))
        guard let chat = model.thread.conversation?.id else { throw AIChatWindowCheck.Failure(description: "the chat was not saved") }
        standIn.script = [.text("停下后不该写出的回答")]
        do {
            let thread = model.thread
            let stopsOnSaving = NotificationCenter.default.addObserver(forName: .aiConversationChanged, object: nil, queue: nil) { note in
                guard note.object as? UUID == chat else { return }
                MainActor.assumeIsolated { if AIService.shared.isAnswering(chat) { thread.stop() } }
            }
            defer { NotificationCenter.default.removeObserver(stopsOnSaving) }
            write("保存后停下")
            model.submit()
            try await answered()
        }
        try expect(model.thread.lastAnswer == nil, "an answer stopped once its message was saved goes on: \(model.thread.lastAnswer?.text ?? "")")
        try expect(model.thread.failure == nil, "stopping once the message is saved is shown as an error: \(model.thread.failure?.text ?? "")")
        let sent = model.thread.conversation?.messages.last
        try expect(sent?.role == .user && sent?.content.text == "保存后停下", "a message stopped once it was saved is not known as sent: \(sent?.content.text ?? "")")
        try await ask("再说一句", .text("好的。"))
        let asked = try await AIService.shared.loadConversation(id: chat).messages.filter { $0.role == .user }.map(\.content.text)
        try expect(asked == ["先说一句", "保存后停下", "再说一句"], "the chat does not keep a message stopped once it was saved, once: \(asked)")
        startOver()
    }

    /// Stopping says no to a change that waits for an answer. An agent runs Deck's tools in tasks of its
    /// own, which stopping does not cancel: only the answer keeps the change from happening.
    private func stoppingQuestion() async throws {
        startOver()
        let call = AIToolCall(tool: "write_clipboard", parameters: ["text": .string("停下时不该写下的一条")])
        standIn.script = [.run(call), .text("写好了。")]
        write("记下来")
        model.submit()
        for _ in 0..<300 where model.thread.approvals.isEmpty { try await settle(10) }
        try expect(!model.thread.approvals.isEmpty, "nothing was asked before \(call.tool)")
        let ran = standIn.ran.count
        model.thread.stop()
        try await answered()
        try expect(model.thread.approvals.isEmpty, "a question is still there after stopping")
        for _ in 0..<100 where standIn.ran.count == ran { try await settle(10) }
        try expect(standIn.ran.count > ran, "\(call.tool) is still waiting after stopping")
        try expect(standIn.ran.last?.approved == false, "stopping allowed \(call.tool): \(standIn.ran.last?.result as Any)")
        startOver()
    }
}
#endif
