// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// AI chats from the terminal. They are the chats of the chat window: saved in the same history,
// answered by the same service.

import AppKit

extension DeckClipCommands {
    static let chats: [String: Command] = [
        "chat.send": { request in try await DeckClipChatTurn(request).run() },
        "chat.prepare": { request in
            try await requireHistoryAccess()
            AIService.shared.prepareAnswer(in: request.string("chat") == nil ? nil : try await load(request))
            return [:]
        },
        "chat.approve": { request in
            guard let answer = AIToolApproval(rawValue: try request.requiredString("answer")) else {
                throw DeckClipRefusal.badRequest("answer must be allow, allow_for_chat or deny")
            }
            guard DeckClipChatTurn.answer(try request.requiredString("approval"), with: answer, reason: request.string("reason")) else {
                throw DeckClipRefusal.notFound(NSLocalizedString("此操作不再需要确认。", comment: "DeckClip: the tool call no longer waits for approval"))
            }
            return [:]
        },
        "chat.stop": { request in
            // Stopping an in-flight answer discloses no conversation or clipboard content,
            // so it stays available even while Security Mode is active.
            let id = try await load(request).id
            let wasAnswering = AIService.shared.isAnswering(id)
            await AIService.shared.stopAnswer(in: id)
            return ["stopped": wasAnswering]
        },
        "chat.list": list,
        "chat.get": { request in
            try await requireHistoryAccess()
            let chat = try await load(request)
            if request.flag("wait") { await AIService.shared.answerEnd(in: chat.id) }
            return await describe(request.flag("wait") ? try await load(request) : chat)
        },
        "chat.rename": { request in
            try await requireHistoryAccess()
            try await AIService.shared.renameConversation(id: try await load(request).id, newTitle: try request.requiredString("title"))
            return [:]
        },
        "chat.delete": { request in
            try await requireHistoryAccess()
            try await AIService.shared.deleteConversation(id: try await load(request).id)
            return [:]
        },
        "chat.compact": { request in
            try await requireHistoryAccess()
            let id = try await load(request).id
            guard !AIService.shared.isAnswering(id) else {
                throw DeckClipRefusal(code: "BUSY", message: NSLocalizedString("正在生成回复。请等待完成，然后重试。", comment: "DeckClip: the chat is being answered"))
            }
            guard let compacted = try await AIService.shared.compactConversation(id: id, focus: request.string("focus")) else {
                throw DeckClipRefusal(code: "NOTHING", message: NSLocalizedString("此对话中没有可生成摘要的消息。", comment: "DeckClip chat error: nothing to compact"))
            }
            return await describe(compacted)
        },
        "chat.prompts": prompts,
        "chat.newest": { _ in
            // The newest item, for suggestions. Skipped when reading the history requires authentication.
            guard !DeckUserDefaults.securityModeEnabled, let clip = await DeckDataStore.shared.fetchRecentItems(limit: 1, types: []).first else { return [:] }
            return ["clip": payload(clip, textLimit: 600)]
        },
        "chat.attachment": attachment
    ]

    // MARK: - History

    private static func list(_ request: DeckClipRequest) async throws -> [String: Any] {
        try await requireHistoryAccess()
        let cursor = request.string("cursor").flatMap { Data(base64Encoded: $0) }.flatMap { try? JSONDecoder().decode(AIConversationCursor.self, from: $0) }
        let page = await AIService.shared.listConversations(
            query: request.string("query") ?? "", cursor: cursor, limit: request.integer("limit", default: 24, in: 1...100))
        var reply: [String: Any] = ["chats": page.items.map(summary)]
        if page.hasMore, let next = page.nextCursor, let data = try? JSONEncoder().encode(next) {
            reply["next"] = data.base64EncodedString()
        }
        return reply
    }

    /// What the person wrote in their newest chats, the latest last, for the arrow keys. A protected
    /// history is not opened just for that.
    private static func prompts(_: DeckClipRequest) async throws -> [String: Any] {
        guard !DeckUserDefaults.securityModeEnabled else { return ["prompts": [String]()] }
        var prompts: [String] = []
        for chat in await AIService.shared.listConversations(query: "", cursor: nil, limit: 20).items where prompts.count < 100 {
            guard let messages = try? await AIConversationStore.shared.loadConversation(id: chat.id).messages else { continue }
            for message in messages.reversed() where message.role == .user && message.isVisibleToUser {
                let text = message.content.text
                if !text.isEmpty, !prompts.contains(text) { prompts.append(text) }
            }
        }
        return ["prompts": Array(prompts.reversed())]
    }

    private static func summary(_ chat: AIConversationSummary) -> [String: Any] {
        [
            "id": chat.id.uuidString, "title": chat.title, "provider": chat.provider.rawValue, "model": chat.model,
            "messages": chat.messageCount, "snippet": chat.lastSnippet, "updated": Int(chat.updatedAt.timeIntervalSince1970),
            "answering": AIService.shared.isAnswering(chat.id)
        ]
    }

    /// The chat a request names: by id, by the beginning of one, or `last` for the newest.
    static func load(_ request: DeckClipRequest) async throws -> AIConversation {
        let name = try request.requiredString("chat").lowercased()
        if let id = UUID(uuidString: name) {
            if let chat = try? await AIService.shared.loadConversation(id: id) { return chat }
        } else {
            let newest = await AIService.shared.listConversations(query: "", cursor: nil, limit: 100).items.map(\.id)
            let matching = name == "last" ? Array(newest.prefix(1)) : newest.filter { $0.uuidString.lowercased().hasPrefix(name) }
            if matching.count == 1, let chat = try? await AIService.shared.loadConversation(id: matching[0]) { return chat }
        }
        throw DeckClipRefusal.notFound(NSLocalizedString("找不到此对话。", comment: "DeckClip: no such chat"))
    }

    static func describe(_ chat: AIConversation) async -> [String: Any] {
        let usage = await AIService.shared.estimateContextUsageSnapshot(for: chat)
        let dividers = Dictionary(grouping: chat.compactBoundaries, by: \.messageIndex)
        var messages: [[String: Any]] = []
        for (index, message) in chat.messages.enumerated() {
            messages += describe(message)
            for divider in dividers[index] ?? [] {
                messages.append(["role": "summary", "text": divider.summary, "count": divider.compressedCount])
            }
        }
        return [
            "id": chat.id.uuidString, "title": chat.title, "messages": messages, "answering": AIService.shared.isAnswering(chat.id),
            "model": describe(AIModelChoice(provider: chat.provider, model: chat.model)),
            "context": describe(usage), "text": chat.lastAnswer ?? ""
        ]
    }

    static func describe(_ usage: AIService.ContextUsageSnapshot) -> [String: Any] {
        ["tokens": usage.estimatedTokens, "window": usage.contextWindowSize]
    }

    private static func describe(_ message: AIMessage) -> [[String: Any]] {
        if let calls = message.content.toolCalls, message.role == .assistant {
            return calls.map { describe($0).merging(["role": "tool"]) { first, _ in first } }
        }
        guard message.isVisibleToUser else { return [] }
        var fields: [String: Any] = [
            "id": message.id.uuidString, "role": message.role.rawValue, "text": message.content.text, "time": Int(message.timestamp.timeIntervalSince1970)
        ]
        if message.content.interrupted == true { fields["interrupted"] = true }
        if !message.content.attachments.isEmpty { fields["attachments"] = message.content.attachments.map(describe) }
        return [fields]
    }

    static func describe(_ call: AIToolCall) -> [String: Any] {
        let shown = AIToolPresentation(call)
        var fields: [String: Any] = ["call": call.id, "tool": call.tool, "title": shown.title, "state": shown.state.rawValue]
        fields["reads"] = AIToolService.shared.runsConcurrently(call.tool)
        fields["detail"] = shown.detail
        fields["outcome"] = shown.outcome
        if shown.state != .running {
            fields["result"] = AIToolResultPreview(call).lines.map(describe)
        }
        return fields
    }

    static func describe(_ line: AIToolApprovalPreview.Line) -> [String: Any] {
        ["kind": line.kind.rawValue, "text": line.text]
    }

    // MARK: - Attachments

    static func describe(_ attachment: AIMessageAttachment) -> [String: Any] {
        var fields: [String: Any] = [
            "type": attachment.type.rawValue, "displayText": attachment.displayText, "fullContent": attachment.fullContent
        ]
        fields["ocrText"] = attachment.ocrText
        fields["sourceItemId"] = attachment.sourceItemId
        fields["path"] = attachment.path
        if let picture = attachment.picture {
            pictures.keep(picture)
            fields["picture"] = picture.id.uuidString
        }
        return fields
    }

    /// Pictures that were read and not sent yet. deckclip only holds their names.
    private static let pictures = PictureShelf()

    @MainActor
    private final class PictureShelf {
        private var kept: [AIPicture] = []

        func keep(_ picture: AIPicture) {
            guard picture.data != nil else { return }
            kept = kept.filter { $0 != picture }.suffix(39) + [picture]
        }

        func picture(_ name: String?) -> AIPicture? {
            kept.first { $0.id.uuidString == name }
        }
    }

    static func attachments(_ request: DeckClipRequest) -> [AIMessageAttachment] {
        guard case .array(let values)? = request["attachments"] else { return [] }
        return values.compactMap(\.objectValue).compactMap { fields in
            guard let type = fields["type"]?.stringValue.flatMap(AIAttachmentType.init(rawValue:)), let content = fields["fullContent"]?.stringValue else { return nil }
            return AIMessageAttachment(
                type: type, displayText: fields["displayText"]?.stringValue ?? content.aiAttachmentPreview(maxCharacters: 40), fullContent: content,
                ocrText: fields["ocrText"]?.stringValue, sourceItemId: fields["sourceItemId"]?.stringValue, picture: pictures.picture(fields["picture"]?.stringValue),
                path: fields["path"]?.stringValue)
        }
    }

    /// Something to attach to a message: the clip `id`, the file in `data`, or the clipboard.
    private static func attachment(_ request: DeckClipRequest) async throws -> [String: Any] {
        if let id = request.integer("id") {
            try await requireHistoryAccess()
            guard let item = await DeckDataStore.shared.fetchItems(ids: [Int64(id)]).first else {
                throw DeckClipRefusal.notFound(NSLocalizedString("找不到此剪贴板记录。", comment: "DeckClip: no such clip"))
            }
            return ["attachment": describe(try await attachment(from: item))]
        }
        if let path = request.string("folder") {
            return ["attachment": describe(try await readable { try await AIMessageAttachment.folder(at: URL(fileURLWithPath: path)) })]
        }
        if let data = request["data"]?.stringValue.flatMap({ Data(base64Encoded: $0) }) {
            return ["attachment": describe(try await readable { try await AIMessageAttachment.file(data, name: request.string("name") ?? "") })]
        }
        guard let item = ClipboardItem(with: NSPasteboard.general) else { throw nothingToAttach }
        if item.itemType != .image, !item.isFileURLImage {
            let text = item.searchText
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw nothingToAttach }
            return ["text": text]
        }
        return ["attachment": describe(try await attachment(from: item))]
    }

    private static var nothingToAttach: DeckClipRefusal {
        DeckClipRefusal(
            code: "NOTHING", message: NSLocalizedString("剪贴板中没有可附加的文本或图片。", comment: "DeckClip chat clipboard error: nothing usable"))
    }

    private static func attachment(from item: ClipboardItem) async throws -> AIMessageAttachment {
        guard AIChatAttachment.canAttach(item) else { throw nothingToAttach }
        return try await readable { try await AIMessageAttachment.clip(item) }
    }

    private static func readable(_ read: () async throws -> AIMessageAttachment) async throws -> AIMessageAttachment {
        do {
            return try await read()
        } catch let error as AIMessageAttachment.Unreadable {
            throw DeckClipRefusal(code: "NOTHING", message: error.localizedDescription)
        }
    }
}

extension AIConversation {
    /// The newest answer, with what was said between its tools.
    var lastAnswer: String? {
        let start = messages.lastIndex { $0.role == .user }.map { $0 + 1 } ?? 0
        let said = messages[start...].filter { $0.role == .assistant && $0.isVisibleToUser }.map { $0.content.text.trimmingCharacters(in: .whitespacesAndNewlines) }
        return said.isEmpty ? nil : said.joined(separator: "\n\n")
    }
}
