// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import UserNotifications

/// A message sent from the terminal, and telling deckclip about its answer as it is written.
@MainActor
struct DeckClipChatTurn {
    /// Tool calls that wait for the person at the terminal, by a name of Deck's own: the ids of calls come from models,
    /// and two chats can have the same.
    private static var waiting: [String: (call: String, conversationID: UUID?, continuation: CheckedContinuation<AIToolApproval, Never>)] = [:]

    private let request: DeckClipRequest

    init(_ request: DeckClipRequest) {
        self.request = request
    }

    /// Passes on the person's answer; false when the approval no longer waits for one.
    static func answer(_ approval: String, with answer: AIToolApproval, reason: String? = nil) -> Bool {
        guard let (call, conversationID, continuation) = waiting.removeValue(forKey: approval) else { return false }
        if answer == .deny, let reason {
            AIToolService.shared.recordRefusal(reason, for: call, conversationID: conversationID)
        }
        continuation.resume(returning: answer)
        return true
    }

    func run() async throws -> [String: Any] {
        let requestedPermissions = request.string("permissions").flatMap(AIPermissionMode.init(rawValue:))
        // The model can read the history, so a protected one has to be opened for it as well.
        // Effective full autonomy (whether requested explicitly or inherited from settings) requires fresh biometric auth.
        try await DeckClipCommands.requireHistoryAccess(allowCached: (requestedPermissions ?? DeckUserDefaults.aiPermissionMode) != .full)
        var chat = request.string("chat") == nil ? nil : try await DeckClipCommands.load(request)
        if let chat, AIService.shared.isAnswering(chat.id) {
            throw DeckClipRefusal(code: "BUSY", message: NSLocalizedString("正在生成回复。请等待完成，然后重试。", comment: "DeckClip: the chat is being answered"))
        }
        // A message that is written again takes the place of that one and of everything after it.
        if let replaced = request.string("instead").flatMap(UUID.init(uuidString:)), let messages = chat?.messages {
            guard let index = messages.firstIndex(where: { $0.id == replaced }) else {
                throw DeckClipRefusal.notFound(NSLocalizedString("找不到此消息。", comment: "DeckClip: no such message in the chat"))
            }
            chat?.replaceMessages(Array(messages[..<index]))
        }
        let attachments = DeckClipCommands.attachments(request)
        let text = request.text("text") ?? ""
        guard request.string("text") != nil || !attachments.isEmpty else {
            throw DeckClipRefusal.badRequest(NSLocalizedString("请输入消息。", comment: "DeckClip chat error: invalid prompt"))
        }
        let choice = try DeckClipCommands.choice(request) ?? AIAccountStore.shared.selection
        let options = AITurnOptions(
            choice: choice,
            permissions: requestedPermissions,
            tools: request.strings("tools").map(Set.init),
            instructions: request.text("instructions")
        )
        guard AIAccountStore.shared.isUsable(choice.provider) else {
            throw DeckClipRefusal(
                code: "NO_ACCOUNT", message: NSLocalizedString("未连接 AI 账户。请在 AI 设置中添加账户。", comment: "DeckClip chat error: login required"))
        }
        let inBackground = request.flag("background")
        let request = request
        let askAtTerminal: AIToolApprovalHandler = { call, _ in await Self.ask(call, request) }
        let (conversation, answer) = try await AIService.shared.sendUserMessage(
            text: text, attachments: attachments, in: chat, options: options, approvalHandler: inBackground ? nil : askAtTerminal)
        var about: [String: Any] = ["id": conversation.id.uuidString, "title": conversation.title, "model": DeckClipCommands.describe(choice)]
        about["message"] = conversation.messages.last?.id.uuidString
        if inBackground {
            finishInBackground(answer, conversation.title)
            return ["chat": about]
        }
        request.event("chat", about)
        return try await finish(answer, about: about, started: conversation)
    }

    /// Deck goes on without deckclip. The answer is saved in the chat; `notify` tells the person.
    private func finishInBackground(_ answer: AsyncThrowingStream<AIStreamEvent, Error>, _ title: String) {
        let notifies = request.flag("notify")
        UnfinishedWork.begin()
        Task {
            defer { UnfinishedWork.end() }
            var result = ""
            do {
                for try await event in answer {
                    if case .done(let message) = event { result = message.content.text }
                }
                try keep(result)
            } catch {
                result = error.localizedDescription
            }
            guard notifies else { return }
            let center = UNUserNotificationCenter.current()
            guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = String(result.prefix(200))
            content.sound = .default
            try? await center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        }
    }

    /// Puts the answer on the clipboard with `copy`, and in the history with `save`.
    private func keep(_ answer: String) throws {
        guard !answer.isEmpty, request.flag("copy") || request.flag("save") else { return }
        let item = ClipboardItem.makeFromCLI(text: answer, tagId: DeckClipCommands.tag(request) ?? -1, appName: "DeckClip AI")
        if request.flag("copy") { ClipboardService.shared.paste(item, asPlainText: true) }
        if request.flag("save") { DeckDataStore.shared.insertItem(item) }
    }

    private func finish(_ answer: AsyncThrowingStream<AIStreamEvent, Error>, about: [String: Any], started: AIConversation) async throws -> [String: Any] {
        var latest = started
        var final = ""
        for try await event in answer {
            switch event {
            case .textDelta(let text): request.event("text", ["text": text])
            case .toolCall(let call), .toolProgress(let call): request.event("tool", DeckClipCommands.describe(call))
            case .compacting(let attempt): request.event("compacting", ["active": attempt > 0])
            case .compactCompleted(let boundary): request.event("compacting", ["active": false, "count": boundary.compressedCount])
            case .conversationUpdated(let conversation): latest = conversation
            case .done(let message): final = message.content.text
            case .toolRound: continue
            case .error: continue // It also ends the stream.
            }
        }
        try Task.checkCancellation()
        try keep(final)
        let usage = await AIService.shared.estimateContextUsageSnapshot(for: latest)
        return ["chat": about, "text": final, "context": DeckClipCommands.describe(usage)]
    }

    /// Asks at the terminal. The request ending, or the answer being stopped, counts as no.
    private static func ask(_ call: AIToolCall, _ request: DeckClipRequest) async -> AIToolApproval {
        let approval = UUID().uuidString
        let conversationID = AIToolExecutionContextScope.current?.conversationID
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else { return continuation.resume(returning: .deny) }
                waiting[approval] = (call.id, conversationID, continuation)
                var fields = DeckClipCommands.describe(call)
                fields["approval"] = approval
                fields["preview"] = AIToolApprovalPreview(call).lines.map(DeckClipCommands.describe)
                // What an approval for the chat covers, if it is narrower than the tool.
                if call.tool == "web_fetch" { fields["scope"] = call.parameters["url"]?.stringValue.flatMap { URL(string: $0)?.host } }
                if call.tool == "run_script_transform" { fields["scope"] = call.parameters["plugin_name"]?.stringValue }
                request.event("approval", fields)
            }
        } onCancel: {
            Task { @MainActor in _ = answer(approval, with: .deny) }
        }
    }
}
