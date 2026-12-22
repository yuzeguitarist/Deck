// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#if DEBUG
import DeckSync
import Foundation

extension RemoteAICheck {
    static func delivery() async throws {
        settings()
        modelRefresh()
        compatibleEndpoint()
        await webTrust()
        try await savedProvider()
        try await lateAttachments()
    }

    private static func settings() {
        let phone = Phone()
        let store = AIAccountStore.shared
        let mode = DeckUserDefaults.aiPermissionMode
        let choice = store.selection
        defer {
            DeckUserDefaults.aiPermissionMode = mode
            store.select(choice)
        }
        let other = RelayModel(provider: "claude", model: "sonnet", name: "", providerName: "")
        let change = RelayMessage.Body.settings(RelaySettings(mode: .ask, model: other, effort: ""))
        phone.service.receive(phone.message(change, sent: Date().addingTimeInterval(-RelayLedger.patience - 1)))
        expect(DeckUserDefaults.aiPermissionMode == mode && store.selection == choice, "expired settings took effect")
        phone.service.receive(phone.message(change, sent: Date().addingTimeInterval(RelayLedger.patience + 1)))
        expect(DeckUserDefaults.aiPermissionMode == mode && store.selection == choice, "future settings took precedence over local changes")
        MemOptIsolation.isProtected = true
        phone.post(change)
        MemOptIsolation.isProtected = false
        expect(DeckUserDefaults.aiPermissionMode == mode && store.selection == choice, "a locked Mac accepted settings")
        let older = phone.message(.settings(RelaySettings(mode: .auto)))
        phone.post(change)
        expect(DeckUserDefaults.aiPermissionMode == .ask && store.selection.model == "sonnet", "current settings were refused")
        phone.service.receive(older)
        expect(DeckUserDefaults.aiPermissionMode == .ask, "a delayed permission replaced a newer one")
        let pending = phone.message(change)
        DeckUserDefaults.aiPermissionMode = mode
        store.select(choice)
        Phone().service.receive(pending)
        expect(DeckUserDefaults.aiPermissionMode == mode && store.selection == choice, "a local change was lost on restart")
        let beforeDisable = phone.message(change)
        phone.service.isOn = false
        phone.service.isOn = true
        phone.service.receive(beforeDisable)
        expect(DeckUserDefaults.aiPermissionMode == mode && store.selection == choice, "old settings survived disabling remote AI")
    }

    private static func modelRefresh() {
        let phone = Phone()
        let store = AIAccountStore.shared
        let choice = store.selection
        let catalog = store.models(for: .claude)
        defer {
            store.record(catalog, for: .claude)
            store.select(choice)
        }

        let selected = Date().addingTimeInterval(-2)
        store.select(AIModelChoice(provider: .claude, model: ""), at: selected)
        let model = RelayModel(provider: "claude", model: "sonnet", name: "", providerName: "")
        let pending = phone.message(.settings(RelaySettings(model: model, effort: "")), sent: selected.addingTimeInterval(1))
        store.record([AIModelInfo(id: "latest", name: "Latest")] + catalog, for: .claude)
        expect(store.selection.model == "latest", "the default did not follow the catalog")
        expect(DeckUserDefaults.aiModelChangedAt == selected.timeIntervalSince1970, "a catalog refresh counted as a choice")
        phone.service.receive(pending)
        expect(store.selection.model == "sonnet", "a catalog refresh discarded the phone's choice")

        store.select(store.selection)
        expect(DeckUserDefaults.aiModelChangedAt > pending.sent.timeIntervalSince1970, "choosing the same model was ignored")
        store.select(AIModelChoice(provider: .gemini, model: ""), at: selected)
        store.remove(.gemini)
        expect(store.selection.provider == .claude && DeckUserDefaults.aiModelChangedAt > selected.timeIntervalSince1970, "changing providers did not count as a choice")
    }

    private static func compatibleEndpoint() {
        guard MemOptIsolation.isActive else { return expect(false, "an isolated keychain is required") }
        let phone = Phone()
        let store = AIAccountStore.shared
        let original = AIProviderConfiguration.fromUserDefaults()
        defer {
            // Cancel the scheduled refresh before yielding the main actor.
            store.remove(.compatible)
            original.persistToUserDefaults()
            store.select(original.selectedChoice)
        }

        let first = "https://first.invalid/v1"
        let initial = DeckUserDefaults.aiModelChangedAt
        expect(store.saveKey("test", baseURL: first, for: .compatible), "could not add the first service")
        expect(DeckUserDefaults.aiModelChangedAt == initial, "adding another service counted as a choice")
        let shared = AIModelInfo(id: "shared", name: "Shared")
        store.record([shared], for: .compatible)
        let selected = Date().addingTimeInterval(-2)
        store.select(AIModelChoice(provider: .compatible, model: shared.id), at: selected)
        store.saveKey("test", baseURL: first, for: .compatible)
        expect(DeckUserDefaults.aiModelChangedAt == selected.timeIntervalSince1970, "saving the same endpoint reset the choice")

        let model = RelayModel(provider: AIProviderType.compatible.rawValue, model: shared.id, name: "", providerName: "")
        let pending = phone.message(.settings(RelaySettings(model: model, effort: "")), sent: selected.addingTimeInterval(1))
        store.saveKey("test", baseURL: "https://second.invalid/v1", for: .compatible)
        store.record([AIModelInfo(id: "new", name: "New"), shared], for: .compatible)
        expect(store.selection.model == "new", "the new service did not supply the default")
        expect(DeckUserDefaults.aiModelChangedAt > pending.sent.timeIntervalSince1970, "changing the active endpoint did not count as a choice")
        phone.service.receive(pending)
        expect(store.selection.model == "new" && DeckUserDefaults.aiCompatibleModel.isEmpty, "a delayed setting restored the old service's choice")
    }

    private static func webTrust() async {
        let tools = AIToolService.shared
        let chat = UUID()
        defer { tools.forgetChat(chat) }
        let own = "https://example.com/question"
        let other = "https://example.com/other"
        let call = AIToolCall(tool: "read_clipboard", parameters: [:])
        var context = AIToolExecutionContext.chatContext(conversationID: chat)
        context.history = [.user(text: own, attachments: [.text(other)])]
        await tools.withExecutionContext(context) {
            expect(await tools.asks(beforeOpening: other), "a private attachment authorized its own link")
            expect(await !tools.asks(beforeOpening: own), "the person's link was refused")
        }
        context.history = [.user(text: own), .assistant(text: "", toolCalls: [call]), .tool(toolCallId: call.id, text: other)]
        await tools.withExecutionContext(context) {
            expect(await tools.asks(beforeOpening: other), "a saved private tool result authorized its own link")
        }
        context.history = [.user(text: own)]
        await tools.withExecutionContext(context) {
            tools.note(tools.succeeded(call, ["text": .string(other)]))
            expect(await tools.asks(beforeOpening: other), "a live private tool result authorized its own link")
            let search = AIToolCall(tool: "web_search", parameters: [:])
            let found = "https://example.com/result"
            tools.note(tools.succeeded(search, ["results": .array([.object(["url": .string(found)])])]))
            expect(await tools.asks(beforeOpening: found), "a search result authorized a link after private content")
        }
    }

    private static func savedProvider() async throws {
        var chat = AIConversation(provider: .chatgpt, model: "unavailable")
        chat.append(.user(text: "Keep this context."))
        try await AIConversationStore.shared.saveConversation(chat)
        let phone = Phone()
        let before = model.requests
        let missing = phone.ask("Continue", in: chat.id.uuidString, .text("Not requested."))
        expect(try await phone.end(of: missing).state == .failed && model.requests == before, "the default provider received a saved chat")
        let explicit = RelayModel(provider: "claude", model: "haiku", name: "", providerName: "")
        let changed = phone.ask("Continue", in: chat.id.uuidString, model: explicit, .text("Yes."))
        expect(try await phone.end(of: changed).state == .done, "an explicit provider switch failed")
        expect(model.received.contains { $0.content.text == "Keep this context." }, "an explicit provider switch dropped the context")
    }

    private static func lateAttachments() async throws {
        let phone = Phone()
        let first = try await addClip("Already here")
        let later = "Still in transit"
        let id = AIChatPasteboard.clip(later).uniqueId
        let before = model.requests
        let request = phone.ask("Compare", clips: [first.uniqueId, id], .text("Both."))
        try await wait("the first report") { phone.state(request) != nil }
        expect(phone.state(request) == .running && model.requests == before, "the Mac did not wait for all the attachments")
        _ = try await addClip(later)
        expect(try await phone.end(of: request).state == .done, "a late attachment failed the question")
        let question = model.received.last { $0.role == .user }
        expect(question?.content.attachments.map(\.fullContent) == ["Already here", later], "the model did not receive both clips in order")

        let asked = model.requests
        let final = "Cancelled in transit"
        let stopped = phone.ask("Stop", clips: [AIChatPasteboard.clip(final).uniqueId], .text("Not requested."))
        try await wait("the attachment wait") { phone.state(stopped) != nil }
        phone.post(.stop(request: stopped))
        _ = try await addClip(final)
        expect(try await phone.end(of: stopped).state == .stopped && model.requests == asked, "a stopped wait ran")

        let missing = RelayQuestion(text: "Late", clips: [AIChatPasteboard.clip("Never delivered").uniqueId])
        let nearExpiry = phone.message(.ask(missing), sent: Date().addingTimeInterval(-RelayLedger.patience + 0.5))
        phone.service.receive(nearExpiry)
        expect(try await phone.end(of: nearExpiry.id).state == .failed && model.requests == asked, "a missing clip restarted the question lifetime")
    }
}
#endif
