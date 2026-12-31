import Foundation

extension AIProviderRegressionTests {
    @MainActor
    static func checkConversationPersistence() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = AIConversationStore(baseDirectory: directory)

        func reopened() async -> [AIConversationSummary] {
            let fresh = AIConversationStore(baseDirectory: directory)
            return await fresh.listSummaries(query: "", cursor: nil, limit: 10).items
        }

        let first = AIConversation(provider: .ollama, model: "test", messages: [.user(text: "first")])
        let second = AIConversation(provider: .ollama, model: "test", messages: [.user(text: "second")])
        try await store.saveConversation(first)
        try await store.saveConversation(second)
        let created = await reopened()
        try expect(Set(created.map(\.id)) == [first.id, second.id], "Reopening immediately lists every saved chat")

        let (draft, revision) = try await store.loadConversationForCompaction(id: first.id)
        try await store.rename(id: first.id, newTitle: "renamed")
        let renamed = await reopened()
        try expect(renamed.first { $0.id == first.id }?.title == "renamed", "Reopening keeps a title change")
        do {
            try await store.saveConversation(draft, replacing: revision)
            throw TestFailure.failed("A stale compaction overwrote a newer chat")
        } catch AIConversationStoreError.conversationChangedDuringCompaction {}

        var answer = draft
        answer.append(.assistant(text: "reply"))
        try await store.saveConversation(answer)
        let saved = try await store.loadConversation(id: first.id)
        try expect(saved.title == "renamed" && saved.messages.last?.content.text == "reply", "Renaming and answering both persist")
        try await store.delete(id: second.id)
        let kept = await reopened()
        try expect(kept.map(\.id) == [first.id] && kept.first?.lastSnippet == "reply", "Reopening drops deleted chats and shows the latest answer")

        var untitled = try await store.createConversation(provider: .ollama, model: "test")
        untitled.append(.assistant(text: "The picture"))
        try await store.saveConversation(untitled)
        let named = try await store.loadConversation(id: untitled.id)
        try expect(named.title == "The picture", "The first words still name an untitled chat")

        let placeholder = AIConversation(provider: .ollama, model: "test").title
        let picture = AIMessageAttachment(type: .picture, displayText: "Bill.png", fullContent: "", ocrText: nil, sourceItemId: nil)
        for title in ["旅費 — Reçu de Zürich", placeholder] {
            let question = AIMessage.user(text: "", attachments: [picture])
            var reply = try await store.saveConversation(AIConversation(provider: .ollama, model: "test", messages: [question]))
            try await store.rename(id: reply.id, newTitle: title)
            reply.append(.assistant(text: "A train ticket."))
            let resumed = AIConversationStore(baseDirectory: directory)
            let committed = try await resumed.saveConversation(reply)
            let restored = try await resumed.loadConversation(id: reply.id)
            let listed = await reopened().first { $0.id == reply.id }
            try expect(committed.title == title && restored.title == title && listed?.title == title,
                       "A chosen title survives a picture's first answer even when it spells the placeholder: \(title)")
            try expect(restored.messages.map(\.id) == reply.messages.map(\.id), "Both picture and answer survive the rename")
        }

        let left = AIConversation(id: UUID(uuidString: "ABCDEF01-1234-4400-8000-000000000001")!, provider: .ollama, model: "test")
        let right = AIConversation(id: UUID(uuidString: "ABCDEF01-5678-4400-8000-000000000002")!, provider: .ollama, model: "test")
        try await store.saveConversation(left)
        try await store.saveConversation(right)
        let ambiguous = try await store.uniqueID(withPrefix: "abcdef01")
        let unique = try await store.uniqueID(withPrefix: "abcdef01-5")
        try expect(ambiguous == nil && unique == right.id, "An ambiguous prefix cannot select the wrong chat")
        try await store.delete(id: right.id)
        let remaining = try await store.uniqueID(withPrefix: "ABCDEF01")
        try expect(remaining == left.id, "A prefix can become unique after deletion")
    }
}
