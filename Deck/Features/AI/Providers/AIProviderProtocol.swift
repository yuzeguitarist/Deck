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

protocol AIProviderProtocol: Sendable {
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

    /// Gets ready for a message that is being written, so its answer comes sooner.
    func prepare() async

    /// Whether the provider keeps the conversation itself, so Deck sends no compacted history.
    var managesOwnContext: Bool { get }
}

extension AIProviderProtocol {
    var managesOwnContext: Bool { false }

    func prepare() async {}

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
                    // Progress of running tools is reported through the same stream, in order with the text.
                    let context = AIToolExecutionContextScope.current?.reporting { continuation.yield(.toolProgress($0)) }
                    await AIToolExecutionContextScope.$current.withValue(context) { await produce(continuation) }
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
    /// The model has written the calls of a round, which are now run.
    case toolRound
    /// A tool call that is already running has started or made progress.
    case toolProgress(AIToolCall)
    /// A tool call that ended, or one to run.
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
    /// What the service sent cannot be read. The reason is for the log.
    case invalidResponse(String)
    /// What the service itself says went wrong.
    case service(String)
    case network(Error)
    /// The status and what the server sent with it.
    case httpStatus(Int, String)
    case cancelled
    /// The answer ended before it was complete.
    case incomplete
    /// The model's safeguards declined to answer.
    case refused

    var errorDescription: String? {
        switch self {
        case .notConfigured(let message):
            return message
        case .invalidBaseURL(let url):
            return String(format: NSLocalizedString("API 地址“%@”无效。请在 AI 设置中检查。", comment: "AI error: invalid server address"), url)
        case .invalidResponse:
            return NSLocalizedString("无法读取 AI 服务的响应。请重试。", comment: "AI error: unexpected reply")
        case .service(let message):
            return String(format: NSLocalizedString("AI 服务报告错误：%@", comment: "AI error: what the service says went wrong"), message)
        case .network(let error):
            return String(format: NSLocalizedString("无法连接 AI 服务。%@", comment: "AI error: network failure, with details"), error.localizedDescription)
        case .httpStatus(let code, let body):
            if let known = Self.description(of: code) { return known }
            let refused = String(format: NSLocalizedString("AI 服务拒绝了此请求（HTTP %lld）。", comment: "AI error: the server refused the request"), code)
            guard let message = Self.message(in: body) else { return refused }
            return String(format: NSLocalizedString("%@%@", comment: "AI error: what happened, then what the server said"), refused, message)
        case .cancelled:
            return NSLocalizedString("请求已取消。", comment: "AI error: the request was cancelled")
        case .incomplete:
            return NSLocalizedString("连接已中断，回复不完整。", comment: "AI error: the answer ended early")
        case .refused:
            return NSLocalizedString("模型拒绝了此请求。请修改后重试。", comment: "AI error: the model's safeguards declined")
        }
    }

    /// A description of status codes that mean the same for all services; nil for others.
    private static func description(of code: Int) -> String? {
        switch code {
        case 401, 403:
            return NSLocalizedString("无法验证账户。请重新登录或检查 API 密钥。", comment: "AI error: the key or sign-in was refused")
        case 402:
            return NSLocalizedString("账户余额不足。请充值后重试。", comment: "AI error: the account has no credit left")
        case 429:
            return NSLocalizedString("已达到用量上限。请稍后重试。", comment: "AI error: rate limit or quota")
        case 500...:
            return NSLocalizedString("AI 服务暂时不可用。请稍后重试。", comment: "AI error: the server failed")
        default:
            return nil
        }
    }

    /// What a server says about an error, out of the JSON the services wrap it in.
    nonisolated static func message(in body: String) -> String? {
        let text = body.trimmingCharacters(in: .whitespacesAndNewlines)
        // A page is what a proxy answers with; there is nothing in it for a person to read here.
        guard !text.isEmpty, !text.hasPrefix("<") else { return nil }
        func find(in value: Any?) -> String? {
            switch value {
            case let text as String: return text.isEmpty ? nil : text
            case let list as [Any]: return list.lazy.compactMap { find(in: $0) }.first
            case let fields as [String: Any]: return ["error", "message", "detail", "msg"].lazy.compactMap { find(in: fields[$0]) }.first
            default: return nil
            }
        }
        let object = try? JSONSerialization.jsonObject(with: Data(text.utf8))
        return String((object == nil ? text : find(in: object) ?? text).prefix(400))
    }
}

enum AIAgentLoopControl {
    /// How often a model may call tools for one answer. In the last round it has to answer.
    static let maxToolLoopIterations = 50
}

extension AIProviderProtocol {
    /// How long the messages of a request may become while one answer calls tools.
    func roomWithinAnswer(instructions: String, tools: [AIToolDefinition]) -> Int {
        AIContextBudget(window: contextWindowSize).limitWithinAnswer
            - AITokenEstimator.estimateTokenCount(for: instructions) - AITokenEstimator.estimateTokenCount(for: tools)
    }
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
            throw AIProviderError.invalidResponse("The JSON is not an object")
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
