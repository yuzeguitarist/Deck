// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import UserNotifications

/// A message sent from the terminal, and telling deckclip about its answer as it is written.
@MainActor
struct DeckClipChatTurn {
    /// Tool calls that wait for the person at the terminal.
    private static var waiting: [String: CheckedContinuation<AIToolApproval, Never>] = [:]

    private let request: DeckClipRequest

    init(_ request: DeckClipRequest) {
        self.request = request
    }

    /// Passes on the person's answer; false when the call does not wait for one.
    static func answer(_ call: String, with answer: AIToolApproval) -> Bool {
        guard let continuation = waiting.removeValue(forKey: call) else { return false }
        continuation.resume(returning: answer)
        return true
    }

    func run() async throws -> [String: Any] {
        // The model can read the history, so a protected one has to be opened for it as well.
        try await DeckClipCommands.requireHistoryAccess()
        let chat = request.string("chat") == nil ? nil : try await DeckClipCommands.load(request)
        if let chat, AIService.shared.isAnswering(chat.id) {
            throw DeckClipRefusal(code: "BUSY", message: NSLocalizedString("这个对话正在回答，请先等它结束。", comment: "DeckClip: the chat is being answered"))
        }
        let attachments = DeckClipCommands.attachments(request)
        let text = request.text("text") ?? ""
        guard request.string("text") != nil || !attachments.isEmpty else {
            throw DeckClipRefusal.badRequest(NSLocalizedString("消息内容不能为空。", comment: "DeckClip chat error: invalid prompt"))
        }
        let choice = try DeckClipCommands.choice(request) ?? AIAccountStore.shared.selection
        let options = AITurnOptions(
            choice: choice,
            permissions: request.string("permissions").flatMap(AIPermissionMode.init(rawValue:)),
            tools: request.strings("tools").map(Set.init),
            instructions: request.text("instructions")
        )
        guard AIAccountStore.shared.isUsable(choice.provider) else {
            throw DeckClipRefusal(
                code: "NO_ACCOUNT", message: NSLocalizedString("当前 AI Provider 尚未配置，请先完成登录。", comment: "DeckClip chat error: login required"))
        }
        let inBackground = request.flag("background")
        let request = request
        let askAtTerminal: AIToolApprovalHandler = { call in await Self.ask(call, request) }
        let (conversation, answer) = try await AIService.shared.sendUserMessage(
            text: text, attachments: attachments, in: chat, options: options, approvalHandler: inBackground ? nil : askAtTerminal)
        let about: [String: Any] = ["id": conversation.id.uuidString, "title": conversation.title, "model": DeckClipCommands.describe(choice)]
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
        Task {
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
            case .toolCall(let call): request.event("tool", DeckClipCommands.describe(call))
            case .compacting(let attempt): request.event("compacting", ["active": attempt > 0])
            case .compactCompleted(let boundary): request.event("compacting", ["active": false, "count": boundary.compressedCount])
            case .conversationUpdated(let conversation): latest = conversation
            case .done(let message): final = message.content.text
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
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else { return continuation.resume(returning: .deny) }
                waiting[call.id] = continuation
                var fields = DeckClipCommands.describe(call)
                fields["preview"] = AIToolApprovalPreview(call).lines.map { ["kind": $0.kind.rawValue, "text": $0.text] }
                request.event("approval", fields)
            }
        } onCancel: {
            Task { @MainActor in _ = answer(call.id, with: .deny) }
        }
    }
}
