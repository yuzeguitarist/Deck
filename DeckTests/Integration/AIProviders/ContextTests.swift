// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Long chats: what of them a model is sent, and how they are shortened. The model is a stand-in.

import Foundation

enum ContextTests {
    private actor Model {
        private(set) var requests: [String] = []
        private let answer: String?

        init(_ answer: String?) { self.answer = answer }

        func ask(_ request: String) throws -> String {
            requests.append(request)
            guard let answer else { throw AIProviderError.incomplete }
            return "\(answer) \(requests.count)"
        }
    }

    private static func compactor(window: Int, _ model: Model) -> AICompactService {
        AICompactService(budget: AIContextBudget(window: window), overhead: 500) { _, request in try await model.ask(request) }
    }

    /// A chat of turns that each use a tool.
    private static func chat(turns: Int, result: Int, explanation: Int = 0) -> AIConversation {
        var messages: [AIMessage] = []
        for number in 1...turns {
            let call = AIToolCall(id: "call \(number)", tool: "search_clipboard", parameters: ["query": .string("topic \(number)")])
            messages += [
                .user(text: "Question \(number) about the invoice"),
                .assistant(text: "", toolCalls: [call]),
                .tool(toolCallId: call.id, text: String(repeating: "found words ", count: result)),
                .assistant(text: "Answer \(number)" + String(repeating: " and a long explanation", count: explanation))
            ]
        }
        return AIConversation(provider: .ollama, model: "test", messages: messages)
    }

    static func run(_ expect: (Bool, String) throws -> Void) async throws {
        try await checkWhatIsSent(expect)
        try await checkClearing(expect)
        try await checkSummaries(expect)
        try checkErrors(expect)
    }

    private static func checkWhatIsSent(_ expect: (Bool, String) throws -> Void) async throws {
        let short = chat(turns: 2, result: 400)
        let shortened = try await compactor(window: 200_000, Model("Summary")).shortened(short) {}
        try expect(shortened == nil, "A short chat stays as it is")
        var told = short
        told.messages[4].content.context = "Today is Monday."
        let sent = AICompactService.messages(for: told, instructions: "Help.")
        try expect(sent.count == short.messages.count + 1 && sent[0].content.text == "Help.", "All of it is sent")
        try expect(sent[5].content.text.contains("Today is Monday.") && sent[1].content.text == short.messages[0].content.text, "What Deck adds goes with its message")
        told.append(.assistant(text: "Done"))
        told.append(.user(text: "And now?"))
        let later = AICompactService.messages(for: told, instructions: "Help.")
        try expect(later.prefix(sent.count).map(\.content.text) == sent.map(\.content.text), "And stays with it, so that a service knows the chat again")

        // AI-02: Revoked memories/notes in historical <deck_context> snapshots are stripped while intact snapshots preserve caching.
        var withMemory = short
        withMemory.messages[0].content.context = "It is Monday.\n\nSaved:\n- Secret fact alpha\n- Keep fact beta"
        let stillActive = AICompactService.messages(
            for: withMemory,
            instructions: "Help.",
            activeSavedFacts: "- Secret fact alpha\n- Keep fact beta\n- Added fact gamma"
        )
        try expect(stillActive[1].content.text.contains("Secret fact alpha"), "Unrevoked saved facts remain intact for prompt caching")
        let afterDelete = AICompactService.messages(
            for: withMemory,
            instructions: "Help.",
            activeSavedFacts: "- Keep fact beta"
        )
        try expect(!afterDelete[1].content.text.contains("Secret fact alpha") && afterDelete[1].content.text.contains("It is Monday."), "Deleted saved facts are stripped from earlier turns")
        let afterDisable = AICompactService.messages(
            for: withMemory,
            instructions: "Help.",
            activeSavedFacts: ""
        )
        try expect(!afterDisable[1].content.text.contains("Secret fact alpha") && !afterDisable[1].content.text.contains("Keep fact beta"), "Disabled memory/notes never leak historical saved facts")

        // Said, called, returned: as in the answer it is from.
        let call = AIToolCall(id: "1", tool: "search_clipboard", parameters: ["query": .string("a")], arguments: #"{ "query": "a" }"#)
        let round: [AIMessage] = [.user(text: "Find a"), .assistant(text: "Let me look."), .assistant(text: "", toolCalls: [call, call]), .tool(toolCallId: "1", text: "x"), .tool(toolCallId: "1", text: "y")]
        let openAI = AIMessage.joined(round).map { $0.openAIMessagePayload() }
        let function = ((openAI[1]["tool_calls"] as? [[String: Any]])?.first?["function"] as? [String: Any])?["arguments"] as? String
        try expect(openAI.count == 4 && openAI[1]["content"] as? String == "Let me look." && function == #"{ "query": "a" }"#, "What was said before a call goes with it")
        let anthropic = AIMessage.anthropicPayloads(round)
        try expect(anthropic.count == 3 && (anthropic[2]["content"] as? [Any])?.count == 2, "The results of a round are one message")

        let log = AIMessageAttachment(
            type: .text, displayText: "Log", fullContent: String(repeating: "line of a log file\n", count: 4_000), ocrText: nil, sourceItemId: nil)
        let small = compactor(window: 8_192, Model("Summary"))
        let fitted = small.fitted([.system("Help."), .user(text: "What is this?", attachments: [log])])
        let text = fitted[1].serializedTextForProvider()
        try expect(text.hasPrefix("What is this?") && text.contains("characters left out"), "A message that is too long is cut where the model can see it")
        try expect(AITokenEstimator.estimateTokenCount(for: fitted) < small.budget.limit, "And fits")
    }

    private static func checkClearing(_ expect: (Bool, String) throws -> Void) async throws {
        let model = Model("Summary")
        // Nearly all of it is what tools returned.
        let long = chat(turns: 12, result: 900)
        let compactor = compactor(window: 32_768, model)
        try expect(compactor.size(of: long) > compactor.budget.limit, "The chat is too long")
        guard let cleared = try await compactor.shortened(long, summarizing: {}) else { throw TestFailure.failed("The chat was not shortened") }
        let asked = await model.requests
        try expect(asked.isEmpty, "Old tool results go without asking a model")
        try expect(compactor.size(of: cleared) < compactor.budget.limit && cleared.messages == long.messages, "The chat itself keeps everything")
        let sent = AICompactService.messages(for: cleared, instructions: "Help.")
        try expect(sent.contains { $0.content.text == AIToolHistoryTrimmer.note }, "The model sees what is missing")
        try expect(!sent.suffix(4).contains { $0.content.text == AIToolHistoryTrimmer.note }, "The newest results stay")
        let read = try JSONDecoder().decode(AIConversation.self, from: JSONEncoder().encode(cleared))
        try expect(read.toolResultsSentFrom == cleared.toolResultsSentFrom, "And that is kept with the chat")
    }

    private static func checkSummaries(_ expect: (Bool, String) throws -> Void) async throws {
        let model = Model("Summary")
        let long = chat(turns: 30, result: 10, explanation: 120)
        let compactor = compactor(window: 16_384, model)
        guard let shortened = try await compactor.shortened(long, summarizing: {}), let boundary = shortened.latestCompactBoundary else {
            throw TestFailure.failed("The chat was not summarized")
        }
        let asked = await model.requests
        try expect(asked.count > 1 && asked[1].contains("Summary 1"), "A long chat is summarized in pieces that go on from each other")
        try expect(asked.allSatisfy { AITokenEstimator.estimateTokenCount(for: $0) < compactor.budget.limit }, "Each of them fits")
        try expect(boundary.summary == "Summary \(asked.count)" && compactor.size(of: shortened) < compactor.budget.limit, "The summary takes the place of what it covers")
        let sent = AICompactService.messages(for: shortened, instructions: "Help.")
        try expect(sent[0].content.text.contains(boundary.summary) && sent[1].role == .user, "What stays begins with a turn")
        try expect(sent.last?.content.text == long.messages.last?.content.text, "And ends as the chat does")

        let silent = Model(nil)
        let noted = try await Self.compactor(window: 200_000, silent).summarized(chat(turns: 5, result: 5), focus: "the invoice")
        let kept = AICompactService.messages(forAgent: shortened, instructions: "Help.")
        try expect(
            kept[0].content.text == "Help." && kept[1].role == .user && kept[1].content.text.contains(boundary.summary)
                && kept.dropFirst(2).map(\.id) == shortened.messages.dropFirst(boundary.summarizedMessageCount).map(\.id),
            "An agent's session begins anew with the summary and the newest turns")
        let all = AICompactService.messages(forAgent: long, instructions: "Help.")
        try expect(all.dropFirst().map(\.id) == long.messages.map(\.id), "An agent's session keeps a chat that was not summarized")
        let notes = noted?.latestCompactBoundary?.summary ?? ""
        try expect(notes.contains("Question 1 about the invoice") && notes.contains("Answer 4"), "Without a summary the chat goes on from what was asked")
        try expect(!notes.contains("Question 5"), "The last turn stays as it is")
        let focused = await silent.requests
        try expect(focused.allSatisfy { $0.contains("the invoice") }, "The model is told what matters")
    }

    private static func checkErrors(_ expect: (Bool, String) throws -> Void) throws {
        let bodies = [
            #"{"error": {"message": "Invalid key", "type": "auth"}}"#,
            #"{"type": "error", "error": {"type": "overloaded_error", "message": "Invalid key"}}"#,
            #"{"error": "Invalid key"}"#, #"{"detail": [{"msg": "Invalid key"}]}"#, "Invalid key\n"
        ]
        for body in bodies {
            try expect(AIProviderError.message(in: body) == "Invalid key", "The server's own words in \(body)")
        }
        try expect(AIProviderError.message(in: "<html>502</html>") == nil && AIProviderError.message(in: " ") == nil, "Pages are not shown")
        let object = try JSONSerialization.jsonObject(with: Data(#"{"one": 1, "zero": 0, "yes": true}"#.utf8))
        let value = AIJSONValue.from(any: object).objectValue
        try expect(value?["one"] == .number(1) && value?["zero"] == .number(0) && value?["yes"] == .bool(true), "Numbers and booleans stay apart")
    }
}
