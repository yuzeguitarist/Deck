// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// DeckClip chat session coordinator for the Rust TUI.

import Foundation

nonisolated struct DeckClipChatAttachmentPayload: Codable, Sendable {
    var type: AIAttachmentType
    var displayText: String
    var fullContent: String
    var ocrText: String?
    var sourceItemId: String?

    init(_ attachment: AIMessageAttachment) {
        type = attachment.type
        displayText = attachment.displayText
        fullContent = attachment.fullContent
        ocrText = attachment.ocrText
        sourceItemId = attachment.sourceItemId
    }

    init?(_ dictionary: [String: Any]) {
        guard let rawType = dictionary["type"] as? String,
              let type = AIAttachmentType(rawValue: rawType),
              let displayText = dictionary["displayText"] as? String,
              let fullContent = dictionary["fullContent"] as? String else {
            return nil
        }

        self.type = type
        self.displayText = displayText
        self.fullContent = fullContent
        ocrText = dictionary["ocrText"] as? String
        sourceItemId = dictionary["sourceItemId"] as? String
    }

    var attachment: AIMessageAttachment {
        AIMessageAttachment(
            type: type,
            displayText: displayText,
            fullContent: fullContent,
            ocrText: ocrText,
            sourceItemId: sourceItemId
        )
    }

    var dictionary: [String: Any] {
        var payload: [String: Any] = [
            "type": type.rawValue,
            "displayText": displayText,
            "fullContent": fullContent
        ]

        if let ocrText {
            payload["ocrText"] = ocrText
        }
        if let sourceItemId {
            payload["sourceItemId"] = sourceItemId
        }

        return payload
    }
}

enum DeckClipChatSessionError: LocalizedError {
    case loginRequired
    case sessionBusy
    case invalidSession
    case invalidConversationID
    case invalidPrompt
    case requestInFlight
    case invalidApprovalRequest
    case nothingToCompact

    var errorDescription: String? {
        switch self {
        case .loginRequired:
            return NSLocalizedString("当前 AI Provider 尚未配置，请先完成登录。", comment: "DeckClip chat error: login required")
        case .sessionBusy:
            return NSLocalizedString("当前已有一个活动的 DeckClip AI 会话，请先关闭它。", comment: "DeckClip chat error: session busy")
        case .invalidSession:
            return NSLocalizedString("无效的 DeckClip AI 会话。", comment: "DeckClip chat error: invalid session")
        case .invalidConversationID:
            return NSLocalizedString("无效的会话历史 ID。", comment: "DeckClip chat error: invalid conversation id")
        case .invalidPrompt:
            return NSLocalizedString("消息内容不能为空。", comment: "DeckClip chat error: invalid prompt")
        case .requestInFlight:
            return NSLocalizedString("当前会话仍在处理中，请先等待完成或停止。", comment: "DeckClip chat error: request in flight")
        case .invalidApprovalRequest:
            return NSLocalizedString("当前没有匹配的审批请求。", comment: "DeckClip chat error: invalid approval request")
        case .nothingToCompact:
            return NSLocalizedString("当前会话还没有可压缩的历史上下文。", comment: "DeckClip chat error: nothing to compact")
        }
    }
}

@MainActor
final class DeckClipChatSessionService {
    typealias EventSink = @Sendable (_ requestID: String, _ event: String, _ data: [String: Any]) -> Void

    private struct PendingApproval {
        let token: UUID
        let call: AIToolCall
        let continuation: CheckedContinuation<Bool, Never>
    }

    private struct Session {
        let id: UUID
        var conversation: AIConversation
        var activeRequestID: String?
        var activeRequestToken: UUID?
        var pendingApproval: PendingApproval?
        var eventSink: EventSink?
        var contextUsage: AIService.ContextUsageSnapshot?
        var lastAssistantText: String?
    }

    static let shared = DeckClipChatSessionService()

    private let aiService = AIService.shared
    private var activeSession: Session?
    private var messageTask: Task<Void, Never>?
    private var compactionTask: Task<Void, Error>?
    private var sessionTransitionID: UUID?

    private init() {}

    func bootstrapPayload() -> [String: Any] {
        var payload = DeckClipAIConfigurationService.shared.currentProviderBootstrapPayload()
        payload["busy"] = activeSession != nil || aiService.hasActiveRequest

        if let activeSession {
            payload["sessionId"] = activeSession.id.uuidString
            payload["conversationId"] = activeSession.conversation.id.uuidString
            if let contextUsage = activeSession.contextUsage {
                payload["contextUsage"] = contextUsagePayload(contextUsage)
            }
        }

        return payload
    }

    func openSession(
        sessionID: String?,
        conversationID: String?,
        createNew: Bool
    ) async throws -> [String: Any] {
        guard DeckClipAIConfigurationService.shared.isCurrentProviderConfigured() else {
            throw DeckClipChatSessionError.loginRequired
        }

        if let sessionID {
            var session = try requireSession(sessionID)
            guard session.activeRequestID == nil else {
                throw DeckClipChatSessionError.requestInFlight
            }
            let transition = beginSessionTransition()

            if createNew {
                session.conversation = try await aiService.createConversation()
            } else if let conversationID {
                session.conversation = try await aiService.loadConversation(id: try parseUUID(conversationID))
            }

            session.contextUsage = await aiService.estimateContextUsageSnapshot(for: session.conversation)
            try validateSessionTransition(transition, sessionID: session.id)
            session.lastAssistantText = lastAssistantText(from: session.conversation)
            activeSession = session
            return sessionPayload(session)
        }

        guard activeSession == nil, !aiService.hasActiveRequest else {
            throw DeckClipChatSessionError.sessionBusy
        }
        let transition = beginSessionTransition()

        let conversation: AIConversation
        if let conversationID, !createNew {
            conversation = try await aiService.loadConversation(id: try parseUUID(conversationID))
        } else {
            conversation = try await aiService.createConversation()
        }

        var session = Session(
            id: UUID(),
            conversation: conversation,
            activeRequestID: nil,
            activeRequestToken: nil,
            pendingApproval: nil,
            eventSink: nil,
            contextUsage: nil,
            lastAssistantText: lastAssistantText(from: conversation)
        )
        session.contextUsage = await aiService.estimateContextUsageSnapshot(for: conversation)
        try validateSessionTransition(transition, sessionID: nil)
        guard !aiService.hasActiveRequest else { throw DeckClipChatSessionError.sessionBusy }
        activeSession = session
        return sessionPayload(session)
    }

    func startMessage(
        sessionID: String,
        requestID: String,
        text: String,
        attachments: [AIMessageAttachment] = [],
        eventSink: @escaping EventSink
    ) async throws -> [String: Any] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || !attachments.isEmpty else {
            throw DeckClipChatSessionError.invalidPrompt
        }

        var session = try requireSession(sessionID)
        guard session.activeRequestID == nil else {
            throw DeckClipChatSessionError.requestInFlight
        }

        cancelSessionTransition()
        session.activeRequestID = requestID
        session.activeRequestToken = UUID()
        session.pendingApproval = nil
        session.eventSink = eventSink
        activeSession = session

        return [
            "status": "accepted",
            "sessionId": session.id.uuidString,
            "conversationId": session.conversation.id.uuidString
        ]
    }

    /// Starts the actual AI stream only after the socket layer has already sent the
    /// synchronous `ok` response for `ai.chat.send`, so DeckClip CLI never mistakes an
    /// early chat event frame for the initial response envelope.
    func beginMessageStream(
        sessionID: String,
        requestID: String,
        text: String,
        attachments: [AIMessageAttachment] = []
    ) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || !attachments.isEmpty else {
            return
        }
        guard messageTask == nil, let session = activeSession,
              session.id.uuidString == sessionID,
              session.activeRequestID == requestID,
              let requestToken = session.activeRequestToken else {
            return
        }

        let sessionUUID = session.id
        messageTask = Task { [weak self] in
            await self?.runMessageStream(
                sessionID: sessionUUID,
                requestID: requestID,
                requestToken: requestToken,
                text: trimmed,
                attachments: attachments
            )
        }
    }

    func respondToApproval(sessionID: String, callID: String, approved: Bool) throws -> [String: Any] {
        var session = try requireSession(sessionID)
        guard let pending = session.pendingApproval, pending.call.id == callID else {
            throw DeckClipChatSessionError.invalidApprovalRequest
        }

        session.pendingApproval = nil
        activeSession = session

        if approved, let requestID = session.activeRequestID {
            emit(
                session: session,
                requestID: requestID,
                event: "tool.started",
                data: toolPayload(for: pending.call)
            )
        }

        pending.continuation.resume(returning: approved)

        return [
            "status": "ok",
            "approved": approved,
            "callId": callID,
            "sessionId": session.id.uuidString
        ]
    }

    func cancel(sessionID: String) throws -> [String: Any] {
        var session = try requireSession(sessionID)
        let pendingApproval = session.pendingApproval
        cancelSessionTransition()

        if let requestID = session.activeRequestID {
            emit(
                session: session,
                requestID: requestID,
                event: "cancelled",
                data: [
                    "sessionId": session.id.uuidString,
                    "conversationId": session.conversation.id.uuidString,
                ]
            )
        }

        session.activeRequestID = nil
        session.activeRequestToken = nil
        session.pendingApproval = nil
        session.eventSink = nil
        activeSession = session
        messageTask?.cancel()
        messageTask = nil
        pendingApproval?.continuation.resume(returning: false)
        return [
            "status": "ok",
            "sessionId": session.id.uuidString,
            "cancelled": true
        ]
    }

    func listHistory(query: String?, cursor: String?, limit: Int) async -> [String: Any] {
        let page = await aiService.listConversations(
            query: query?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
            cursor: decodeConversationCursor(cursor),
            limit: max(1, min(limit, 100))
        )

        var payload: [String: Any] = [
            "items": page.items.map(historyItemPayload),
            "hasMore": page.hasMore
        ]

        if let nextCursor = encodeConversationCursor(page.nextCursor) {
            payload["nextCursor"] = nextCursor
        }

        return payload
    }

    func loadHistory(sessionID: String, conversationID: String) async throws -> [String: Any] {
        try await openSession(
            sessionID: sessionID,
            conversationID: conversationID,
            createNew: false
        )
    }

    func compact(sessionID: String) async throws -> [String: Any] {
        let session = try requireSession(sessionID)
        guard session.activeRequestID == nil else {
            throw DeckClipChatSessionError.requestInFlight
        }
        let transition = beginSessionTransition()

        let task = Task {
            guard let updatedConversation = try await aiService.compactConversationForDeckClip(
                id: session.conversation.id,
                validateBeforeSave: { try validateSessionTransition(transition, sessionID: session.id) }
            ) else {
                throw DeckClipChatSessionError.nothingToCompact
            }

            try validateSessionTransition(transition, sessionID: session.id)
            var currentSession = try requireSession(sessionID)
            currentSession.conversation = updatedConversation
            currentSession.lastAssistantText = lastAssistantText(from: updatedConversation)
            activeSession = currentSession

            let contextUsage = await aiService.estimateContextUsageSnapshot(for: updatedConversation)
            try validateSessionTransition(transition, sessionID: session.id)
            currentSession.contextUsage = contextUsage
            activeSession = currentSession
        }
        compactionTask = task
        defer {
            if sessionTransitionID == transition {
                compactionTask = nil
                sessionTransitionID = nil
            }
        }
        try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
        try validateSessionTransition(transition, sessionID: session.id)

        return sessionPayload(try requireSession(sessionID))
    }

    func closeSession(sessionID: String) {
        guard let activeSession, activeSession.id.uuidString == sessionID else {
            return
        }
        cancelSessionTransition()
        self.activeSession = nil
        messageTask?.cancel()
        messageTask = nil
        activeSession.pendingApproval?.continuation.resume(returning: false)
    }

    private func beginSessionTransition() -> UUID {
        cancelSessionTransition()
        let transition = UUID()
        sessionTransitionID = transition
        return transition
    }

    private func cancelSessionTransition() {
        sessionTransitionID = nil
        compactionTask?.cancel()
        compactionTask = nil
    }

    private func validateSessionTransition(_ transition: UUID, sessionID: UUID?) throws {
        try Task.checkCancellation()
        guard activeSession?.id == sessionID else {
            throw sessionID == nil ? DeckClipChatSessionError.sessionBusy : DeckClipChatSessionError.invalidSession
        }
        guard sessionTransitionID == transition, activeSession?.activeRequestID == nil else {
            throw DeckClipChatSessionError.requestInFlight
        }
    }

    private func runMessageStream(
        sessionID: UUID,
        requestID: String,
        requestToken: UUID,
        text: String,
        attachments: [AIMessageAttachment]
    ) async {
        defer { finishStreaming(sessionID: sessionID, requestToken: requestToken) }

        do {
            guard !Task.isCancelled, let session = activeSession,
                  session.id == sessionID,
                  session.activeRequestToken == requestToken else {
                return
            }

            let (updatedConversation, stream) = try await aiService.sendUserMessage(
                text: text,
                attachments: attachments,
                in: session.conversation,
                approvalHandler: { [weak self] toolCall in
                    await self?.awaitApproval(sessionID: sessionID, requestToken: requestToken, toolCall: toolCall) ?? false
                }
            )

            guard await publishConversation(updatedConversation, sessionID: sessionID, requestToken: requestToken) else {
                return
            }

            for try await event in stream {
                guard !Task.isCancelled, var currentSession = activeSession,
                      currentSession.id == sessionID,
                      currentSession.activeRequestToken == requestToken else {
                    break
                }

                switch event {
                case .textDelta(let delta):
                    emit(
                        session: currentSession,
                        requestID: requestID,
                        event: "assistant.delta",
                        data: ["text": delta]
                    )

                case .toolCall(let call):
                    if call.result != nil || call.approved != nil {
                        emit(
                            session: currentSession,
                            requestID: requestID,
                            event: "tool.finished",
                            data: toolPayload(for: call)
                        )
                    } else {
                        emit(
                            session: currentSession,
                            requestID: requestID,
                            event: "tool.started",
                            data: toolPayload(for: call)
                        )
                    }

                case .conversationUpdated(let updatedConversation):
                    guard await publishConversation(updatedConversation, sessionID: sessionID, requestToken: requestToken) else {
                        return
                    }

                case .compacting(let attempt):
                    emit(
                        session: currentSession,
                        requestID: requestID,
                        event: "compacting",
                        data: ["attempt": attempt]
                    )

                case .compactCompleted(let boundary):
                    emit(
                        session: currentSession,
                        requestID: requestID,
                        event: "compacting",
                        data: [
                            "attempt": 0,
                            "completed": true,
                            "summary": boundary.summary,
                            "compressedCount": boundary.compressedCount
                        ]
                    )

                case .done(let message):
                    currentSession.lastAssistantText = message.content.text
                    activeSession = currentSession
                    emit(
                        session: currentSession,
                        requestID: requestID,
                        event: "done",
                        data: [
                            "text": message.content.text,
                            "sessionId": currentSession.id.uuidString,
                            "conversationId": currentSession.conversation.id.uuidString
                        ]
                    )

                case .error(let error):
                    emit(
                        session: currentSession,
                        requestID: requestID,
                        event: "error",
                        data: ["message": error.localizedDescription]
                    )
                }
            }
        } catch {
            if !Task.isCancelled, let session = activeSession,
               session.id == sessionID,
               session.activeRequestToken == requestToken {
                emit(
                    session: session,
                    requestID: requestID,
                    event: "error",
                    data: ["message": error.localizedDescription]
                )
            }
        }
    }

    private func publishConversation(_ conversation: AIConversation, sessionID: UUID, requestToken: UUID) async -> Bool {
        guard !Task.isCancelled, var currentSession = activeSession,
              currentSession.id == sessionID, currentSession.activeRequestToken == requestToken else { return false }
        // Keep the persisted history available to the next request even if this estimate is cancelled.
        currentSession.conversation = conversation
        currentSession.lastAssistantText = lastAssistantText(from: conversation)
        activeSession = currentSession

        let contextUsage = await aiService.estimateContextUsageSnapshot(for: conversation)
        guard !Task.isCancelled, var session = activeSession,
              session.id == sessionID, session.activeRequestToken == requestToken,
              let requestID = session.activeRequestID else { return false }

        session.contextUsage = contextUsage
        activeSession = session
        emit(
            session: session,
            requestID: requestID,
            event: "conversation.updated",
            data: sessionPayload(session)
        )
        return true
    }

    private func awaitApproval(sessionID: UUID, requestToken: UUID, toolCall: AIToolCall) async -> Bool {
        let approvalToken = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled, var session = activeSession,
                      session.id == sessionID, session.activeRequestToken == requestToken,
                      let requestID = session.activeRequestID, session.pendingApproval == nil else {
                    continuation.resume(returning: false)
                    return
                }

                session.pendingApproval = PendingApproval(token: approvalToken, call: toolCall, continuation: continuation)
                activeSession = session
                emit(session: session, requestID: requestID, event: "approval.request", data: toolPayload(for: toolCall))
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                guard let self, var session = self.activeSession,
                      session.id == sessionID, session.activeRequestToken == requestToken,
                      let pending = session.pendingApproval, pending.token == approvalToken else { return }
                session.pendingApproval = nil
                self.activeSession = session
                pending.continuation.resume(returning: false)
            }
        }
    }

    private func finishStreaming(sessionID: UUID, requestToken: UUID) {
        guard var session = activeSession,
              session.id == sessionID,
              session.activeRequestToken == requestToken else {
            return
        }

        let pendingApproval = session.pendingApproval
        session.pendingApproval = nil
        session.activeRequestID = nil
        session.activeRequestToken = nil
        session.eventSink = nil
        activeSession = session
        messageTask = nil
        pendingApproval?.continuation.resume(returning: false)
    }

    private func emit(session: Session, requestID: String, event: String, data: [String: Any]) {
        session.eventSink?(requestID, event, data)
    }

    private func requireSession(_ sessionID: String) throws -> Session {
        guard let activeSession, activeSession.id.uuidString == sessionID else {
            throw DeckClipChatSessionError.invalidSession
        }
        return activeSession
    }

    private func parseUUID(_ raw: String) throws -> UUID {
        guard let value = UUID(uuidString: raw) else {
            throw DeckClipChatSessionError.invalidConversationID
        }
        return value
    }

    private func decodeConversationCursor(_ raw: String?) -> AIConversationCursor? {
        guard let raw,
              let data = Data(base64Encoded: raw) else {
            return nil
        }
        return try? JSONDecoder().decode(AIConversationCursor.self, from: data)
    }

    private func encodeConversationCursor(_ cursor: AIConversationCursor?) -> String? {
        guard let cursor,
              let data = try? JSONEncoder().encode(cursor) else {
            return nil
        }
        return data.base64EncodedString()
    }

    private func sessionPayload(_ session: Session) -> [String: Any] {
        var payload: [String: Any] = [
            "sessionId": session.id.uuidString,
            "conversation": conversationPayload(session.conversation)
        ]

        if let contextUsage = session.contextUsage {
            payload["contextUsage"] = contextUsagePayload(contextUsage)
        }
        if let lastAssistantText = session.lastAssistantText,
           !lastAssistantText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            payload["lastAssistantText"] = lastAssistantText
        }

        return payload
    }

    private func conversationPayload(_ conversation: AIConversation) -> [String: Any] {
        [
            "id": conversation.id.uuidString,
            "title": conversation.title,
            "provider": conversation.provider.rawValue,
            "model": conversation.model,
            "messages": conversation.messages
                .filter(\ .isVisibleToUser)
                .map(messagePayload)
        ]
    }

    private func messagePayload(_ message: AIMessage) -> [String: Any] {
        var payload: [String: Any] = [
            "id": message.id.uuidString,
            "role": message.role.rawValue,
            "text": message.content.text,
            "timestamp": Int64(message.timestamp.timeIntervalSince1970)
        ]

        let attachments = message.content.attachments.map { DeckClipChatAttachmentPayload($0).dictionary }
        if let firstAttachment = attachments.first {
            payload["attachment"] = firstAttachment
        }
        if !attachments.isEmpty {
            payload["attachments"] = attachments
        }

        return payload
    }

    private func historyItemPayload(_ summary: AIConversationSummary) -> [String: Any] {
        [
            "id": summary.id.uuidString,
            "title": summary.title,
            "provider": summary.provider.rawValue,
            "model": summary.model,
            "messageCount": summary.messageCount,
            "lastSnippet": summary.lastSnippet,
            "updatedAt": Int64(summary.updatedAt.timeIntervalSince1970)
        ]
    }

    private func contextUsagePayload(_ snapshot: AIService.ContextUsageSnapshot) -> [String: Any] {
        [
            "estimatedTokens": snapshot.estimatedTokens,
            "contextWindowSize": snapshot.contextWindowSize,
            "usagePercent": snapshot.usagePercent,
            "usagePercentText": snapshot.usagePercentText
        ]
    }

    private func toolPayload(for call: AIToolCall) -> [String: Any] {
        var payload: [String: Any] = [
            "callId": call.id,
            "tool": call.tool,
            "parameters": call.parameters.mapValues(\ .foundationObject)
        ]

        if let approved = call.approved {
            payload["approved"] = approved
        }
        if let result = call.result {
            payload["result"] = result.foundationObject
        }

        return payload
    }

    private func lastAssistantText(from conversation: AIConversation) -> String? {
        conversation.messages
            .last(where: { $0.role == .assistant && $0.isVisibleToUser })?
            .content.text
    }
}
