// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Unified AI provider protocol and shared helper types

import Foundation

/// OAuth `originator` query value and HTTP `originator` header for ChatGPT / Codex backend — keep a single source of truth.
enum DeckChatGPTWireConstants {
    static let originatorValue = "deck_macos"
}

/// Optional per-call metadata: the session id ChatGPT's backend groups requests by, and for a turn
/// of a chat, which chat it is and the system prompt in two parts, so providers that keep a session
/// per chat can send the part that stays once and the part that changes with each turn.
struct AIProviderCallContext: Sendable {
    var codexSessionID: UUID?
    /// The chat this call is a turn of; nil for requests outside a chat, such as summaries.
    var conversationID: UUID?
    /// The part of the system prompt that stays the same through the chat.
    var standingInstructions: String?
    /// The part that can change from turn to turn: skills, memories, saved notes.
    var turnContext: String?

    init(codexSessionID: UUID?, conversationID: UUID? = nil, standingInstructions: String? = nil, turnContext: String? = nil) {
        self.codexSessionID = codexSessionID
        self.conversationID = conversationID
        self.standingInstructions = standingInstructions
        self.turnContext = turnContext
    }
}

protocol AIProviderProtocol {
    var providerType: AIProviderType { get }
    var name: String { get }
    var currentModel: String { get }
    var contextWindowSize: Int { get }
    var isConfigured: Bool { get }

    func sendMessage(
        messages: [AIMessage],
        tools: [AIToolDefinition],
        stream: Bool,
        context: AIProviderCallContext?
    ) -> AsyncThrowingStream<AIStreamEvent, Error>

    func cancelCurrentRequest()

    /// Whether the provider keeps the conversation itself, so Deck sends no compacted history.
    var managesOwnContext: Bool { get }
}

extension AIProviderProtocol {
    var managesOwnContext: Bool { false }

    func sendMessage(
        messages: [AIMessage],
        tools: [AIToolDefinition],
        stream: Bool
    ) -> AsyncThrowingStream<AIStreamEvent, Error> {
        sendMessage(messages: messages, tools: tools, stream: stream, context: nil)
    }
}

final class AIProviderRequests: @unchecked Sendable {
    private typealias Request = (id: UUID, task: Task<Void, Never>)
    private let lock = NSLock()
    private var current: Request?

    func stream(
        _ produce: @escaping @Sendable (AsyncThrowingStream<AIStreamEvent, Error>.Continuation) async -> Void
    ) -> AsyncThrowingStream<AIStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            let id = UUID()
            // Register before the producer can clear the handle, even when it finishes synchronously.
            let task = lock.withLock {
                let task = Task {
                    await produce(continuation)
                    self.lock.withLock {
                        if self.current?.id == id { self.current = nil }
                    }
                }
                current = (id, task)
                return task
            }
            continuation.onTermination = { termination in
                if case .cancelled = termination { task.cancel() }
            }
        }
    }

    func cancelCurrent() {
        let request = lock.withLock {
            let request = current
            current = nil
            return request
        }
        request?.task.cancel()
    }
}

enum AIStreamEvent {
    case textDelta(String)
    case toolCall(AIToolCall)
    case conversationUpdated(AIConversation)
    case compacting(attempt: Int)
    case compactCompleted(CompactBoundary)
    case done(AIMessage)
    case error(Error)
}

enum AIProviderError: LocalizedError {
    case notConfigured(String)
    case invalidBaseURL(String)
    case invalidResponse(String)
    case network(Error)
    case httpStatus(Int, String)
    case cancelled

    var errorDescription: String? {
        switch self {
        case .notConfigured(let message):
            return message
        case .invalidBaseURL(let url):
            return "无效的 API 地址：\(url)"
        case .invalidResponse(let reason):
            return "返回数据解析失败：\(reason)"
        case .network(let error):
            return "网络请求失败：\(error.localizedDescription)"
        case .httpStatus(let code, let body):
            if body.isEmpty {
                return "请求失败（HTTP \(code)）"
            }
            return "请求失败（HTTP \(code)）：\(body)"
        case .cancelled:
            return "请求已取消"
        }
    }
}

enum AIAgentLoopControl {
    static let maxToolLoopIterations = 30
}

nonisolated struct AIHiddenTagFilter {
    static let recordBoardStartTag = "<record_board>"
    static let recordBoardEndTag = "</record_board>"

    private var buffer = ""
    private var isInsideRecordBoard = false

    mutating func consume(_ text: String) -> String {
        guard !text.isEmpty else { return "" }
        if buffer.isEmpty, !isInsideRecordBoard, !text.utf8.contains(0x3C) { return text }
        buffer.append(text)
        return drain(final: false)
    }

    mutating func finish() -> String {
        let visible = drain(final: true)
        buffer.removeAll(keepingCapacity: false)
        isInsideRecordBoard = false
        return visible
    }

    static func strip(_ text: String) -> String {
        guard !text.isEmpty else { return "" }
        var filter = AIHiddenTagFilter()
        let visible = filter.consume(text) + filter.finish()
        return visible
    }

    private mutating func drain(final: Bool) -> String {
        var visible = ""

        while !buffer.isEmpty {
            if isInsideRecordBoard {
                if let range = buffer.range(of: Self.recordBoardEndTag) {
                    buffer.removeSubrange(buffer.startIndex..<range.upperBound)
                    isInsideRecordBoard = false
                    continue
                }

                if final {
                    buffer.removeAll(keepingCapacity: false)
                } else {
                    buffer = trailingCandidate(in: buffer, matching: Self.recordBoardEndTag)
                }
                break
            }

            if let range = buffer.range(of: Self.recordBoardStartTag) {
                visible.append(contentsOf: buffer[..<range.lowerBound])
                buffer.removeSubrange(buffer.startIndex..<range.upperBound)
                isInsideRecordBoard = true
                continue
            }

            if final {
                visible.append(buffer)
                buffer.removeAll(keepingCapacity: false)
            } else {
                let trailing = trailingCandidate(in: buffer, matching: Self.recordBoardStartTag)
                if visible.isEmpty, trailing.isEmpty {
                    visible = buffer
                } else {
                    visible.append(contentsOf: buffer.dropLast(trailing.count))
                }
                buffer = trailing
            }
            break
        }

        return visible
    }

    private func trailingCandidate(in text: String, matching tag: String) -> String {
        let tail = text.suffix(tag.count - 1)
        for index in tail.indices {
            let suffix = tail[index...]
            if tag.hasPrefix(suffix) {
                return String(suffix)
            }
        }
        return ""
    }
}

enum AIProviderHTTP {
    static func makeURL(baseURL: String, path: String) throws -> URL {
        let trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw AIProviderError.invalidBaseURL(baseURL)
        }
        let normalized = trimmed.hasSuffix("/") ? String(trimmed.dropLast()) : trimmed
        guard let url = URL(string: normalized + path) else {
            throw AIProviderError.invalidBaseURL(baseURL)
        }
        return url
    }

    /// Anthropic Messages API path is `/v1/messages`. Deck stores a base that already includes `/v1` for first-party (`https://api.anthropic.com/v1`).
    /// Some third-party docs (e.g. MiniMax `ANTHROPIC_BASE_URL=https://api.minimaxi.com/anthropic`) omit `/v1`; appending only `/messages` would hit a non-existent route (404).
    static func makeAnthropicMessagesURL(baseURL: String) throws -> URL {
        let trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw AIProviderError.invalidBaseURL(baseURL)
        }
        let normalized = trimmed.hasSuffix("/") ? String(trimmed.dropLast()) : trimmed
        let suffix = normalized.hasSuffix("/v1") ? "/messages" : "/v1/messages"
        guard let url = URL(string: normalized + suffix) else {
            throw AIProviderError.invalidBaseURL(baseURL)
        }
        return url
    }

    static func decodeJSONDictionary(_ data: Data) throws -> [String: Any] {
        let object = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        guard let dict = object as? [String: Any] else {
            throw AIProviderError.invalidResponse("根节点不是对象")
        }
        return dict
    }

    nonisolated static func stringBody(_ data: Data) -> String {
        String(data: data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    static func emitText(_ text: String, stream: Bool, continuation: AsyncThrowingStream<AIStreamEvent, Error>.Continuation) async {
        guard !text.isEmpty else { return }
        if !stream {
            let visible = AIHiddenTagFilter.strip(text)
            guard !visible.isEmpty else { return }
            continuation.yield(.textDelta(visible))
            return
        }

        var chunk = ""
        chunk.reserveCapacity(24)
        var count = 0
        let visible = AIHiddenTagFilter.strip(text)
        guard !visible.isEmpty else { return }
        for char in visible {
            if Task.isCancelled { return }
            chunk.append(char)
            count += 1
            if count >= 24 {
                continuation.yield(.textDelta(chunk))
                chunk.removeAll(keepingCapacity: true)
                count = 0
                await Task.yield()
            }
        }
        if !chunk.isEmpty {
            continuation.yield(.textDelta(chunk))
        }
    }
}
