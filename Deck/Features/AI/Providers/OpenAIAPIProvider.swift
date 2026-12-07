// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// OpenAI-compatible provider (OpenAI / DeepSeek / Groq / Together ...)

import Foundation

final class OpenAIAPIProvider: AIProviderProtocol, @unchecked Sendable {
    static let shared = OpenAIAPIProvider()
    static let local = OpenAIAPIProvider(localMode: true)
    static let openRouter = OpenAIAPIProvider(kind: .openRouter)

    enum Kind {
        case openAI
        case local
        case openRouter
    }

    private struct ToolCallAccumulator {
        var id: String?
        var name: String?
        var type: String?
        var arguments: String = ""
    }

    private struct ToolCallDraft {
        var index: Int
        var id: String
        var name: String
        var arguments: String
    }

    private struct StreamOnceResult {
        var assistantText: String
        /// Thinking / reasoning trace (e.g. DeepSeek `reasoning_content`); must be echoed on subsequent requests.
        var reasoningText: String
        var toolCalls: [ToolCallDraft]
        var assistantToolCallsMessage: [String: Any]?
        var finishReason: String?
    }

    private let session: URLSession
    private let kind: Kind
    private var localMode: Bool { kind == .local }
    private let responsesProvider: ChatGPTProvider
    private let requests = AIProviderRequests()

    convenience init(session: URLSession = .shared, localMode: Bool = false) {
        self.init(session: session, kind: localMode ? .local : .openAI)
    }

    init(session: URLSession = .shared, kind: Kind) {
        self.session = session
        self.kind = kind
        self.responsesProvider = ChatGPTProvider(session: session, apiMode: true)
    }

    var providerType: AIProviderType {
        switch kind {
        case .openAI: return .openaiAPI
        case .local: return .ollama
        case .openRouter: return .openRouter
        }
    }

    var name: String {
        switch kind {
        case .openAI: return "OpenAI API"
        case .local: return AIProviderConfiguration.fromUserDefaults().localAIClient.title
        case .openRouter: return "OpenRouter"
        }
    }

    private var baseURL: String {
        let config = AIProviderConfiguration.fromUserDefaults()
        switch kind {
        case .openAI: return config.openAIBaseURL
        case .local: return config.ollamaBaseURL
        case .openRouter: return AIProviderConfiguration.openRouterBaseURL
        }
    }

    private func configuredAPIKey() throws -> String {
        let key = (AIKeychainService.shared.getAPIKey(for: providerType) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard localMode || !key.isEmpty else { throw AIProviderError.notConfigured("\(name) API Key 未配置。") }
        return key
    }

    var currentModel: String {
        AIProviderConfiguration.fromUserDefaults().model(for: providerType)
    }

    /// Servers that do not say how much their models read are asked for a cautious amount first.
    var contextWindowSize: Int {
        let usual: Int
        switch kind {
        case .openAI: usual = AIProviderConfiguration.isOfficialOpenAIBaseURL(baseURL) ? 256_000 : 128_000
        case .openRouter: usual = 128_000
        case .local: usual = 32_768
        }
        return AIModelLimits.window(of: providerType, model: currentModel, usual: usual)
    }

    var isConfigured: Bool {
        let hasURL = (try? AIEndpoint.url(baseURL: baseURL, path: "chat/completions")) != nil
        let hasModel = !currentModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasAPIKey = (try? configuredAPIKey()) != nil
        return hasURL && hasModel && hasAPIKey
    }

    func sendMessage(
        messages: [AIMessage],
        tools: [AIToolDefinition],
        stream: Bool,
        context: AIProviderCallContext?
    ) -> AsyncThrowingStream<AIStreamEvent, Error> {
        if kind == .openAI && (AIProviderConfiguration.isOfficialOpenAIBaseURL(baseURL) || currentModel.hasPrefix("gpt-6")) {
            return responsesProvider.sendMessage(messages: messages, tools: tools, stream: stream, context: context)
        }
        return requests.stream { [self] continuation in
            do {
                let result: (text: String, toolCalls: [AIToolCall], reasoningText: String)
                if stream {
                    result = try await self.requestStreamingCompletionLoop(
                        initialMessages: messages,
                        tools: tools,
                        streamToUI: true,
                        continuation: continuation
                    )
                } else {
                    let once = try await self.requestCompletion(messages: messages, tools: tools)
                    result = (once.text, once.toolCalls, once.reasoningText)
                    await AIProviderHTTP.emitText(result.text, stream: false, continuation: continuation)
                    for toolCall in result.toolCalls {
                        if Task.isCancelled { throw AIProviderError.cancelled }
                        continuation.yield(.toolCall(toolCall))
                    }
                }

                let done = AIMessage.assistant(
                    text: result.text,
                    format: .markdown,
                    toolCalls: result.toolCalls.isEmpty ? nil : result.toolCalls,
                    reasoningContent: result.reasoningText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ? nil
                        : result.reasoningText
                )
                continuation.yield(.done(done))
                continuation.finish()
            } catch {
                if Task.isCancelled {
                    continuation.finish(throwing: AIProviderError.cancelled)
                } else {
                    continuation.yield(.error(error))
                    continuation.finish(throwing: error)
                }
            }
        }
    }

    func cancelCurrentRequest() {
        responsesProvider.cancelCurrentRequest()
        requests.cancelCurrent()
    }

    private func requestCompletion(
        messages: [AIMessage],
        tools: [AIToolDefinition]
    ) async throws -> (text: String, toolCalls: [AIToolCall], reasoningText: String) {
        let apiKey = try configuredAPIKey()
        guard !currentModel.isEmpty else { throw AIProviderError.notConfigured("请先选择本地模型。") }
        let url = try AIEndpoint.url(baseURL: baseURL, path: "chat/completions")
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 120
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !apiKey.isEmpty { request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization") }

        var payload: [String: Any] = [
            "model": currentModel,
            "messages": messages.map { $0.openAIMessagePayload() },
            "stream": false
        ]
        if !tools.isEmpty {
            payload["tools"] = tools.map { $0.openAIToolPayload() }
            payload["tool_choice"] = "auto"
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: payload, options: .sortedKeys)

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw AIProviderError.invalidResponse("无效的 HTTP 响应")
            }
            logHTTPMeta(url: request.url, response: http)
            guard (200..<300).contains(http.statusCode) else {
                throw AIProviderError.httpStatus(http.statusCode, AIProviderHTTP.stringBody(data))
            }

            let contentType = normalizedContentType(from: http)
            if isEventStreamContentType(contentType) {
                return try parseCompletionSSEData(data)
            }
            if isJSONContentType(contentType) || contentType.isEmpty {
                return try parseCompletionJSONData(data)
            }

            if let jsonResult = try? parseCompletionJSONData(data) {
                return jsonResult
            }
            if let sseResult = try? parseCompletionSSEData(data) {
                return sseResult
            }
            throw AIProviderError.invalidResponse("不支持的响应 Content-Type：\(contentType)")
        } catch {
            if error is AIProviderError { throw error }
            throw AIProviderError.network(error)
        }
    }

    private func parseToolCalls(_ rawCalls: [[String: Any]]) -> [AIToolCall] {
        rawCalls.compactMap { raw in
            guard let function = raw["function"] as? [String: Any],
                  let name = function["name"] as? String else {
                return nil
            }
            let id = (raw["id"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? UUID().uuidString
            let rawArguments = (function["arguments"] as? String) ?? "{}"
            let params = AIToolCall.parseOpenAIArguments(rawArguments)
            return AIToolCall(id: id, tool: name, parameters: params, timestamp: Date())
        }
    }

    private func requestStreamingCompletionLoop(
        initialMessages: [AIMessage],
        tools: [AIToolDefinition],
        streamToUI: Bool,
        continuation: AsyncThrowingStream<AIStreamEvent, Error>.Continuation
    ) async throws -> (text: String, toolCalls: [AIToolCall], reasoningText: String) {
        let apiKey = try configuredAPIKey()
        guard !currentModel.isEmpty else { throw AIProviderError.notConfigured("请先选择本地模型。") }
        let url = try AIEndpoint.url(baseURL: baseURL, path: "chat/completions")
        var messagesPayload: [[String: Any]] = initialMessages.map { $0.openAIMessagePayload() }
        var accumulatedText = ""
        var executedToolCalls: [AIToolCall] = []

        let room = roomWithinAnswer(instructions: "", tools: tools)
        for round in 1...AIAgentLoopControl.maxToolLoopIterations {
            if Task.isCancelled { throw AIProviderError.cancelled }
            AIToolHistoryTrimmer.trim(&messagesPayload, toFit: room)

            let once = try await streamChatCompletionsOnceWithRetry(
                url: url,
                apiKey: apiKey,
                model: currentModel,
                messagesPayload: messagesPayload,
                tools: tools,
                mayCallTools: round < AIAgentLoopControl.maxToolLoopIterations,
                streamToUI: streamToUI,
                continuation: continuation
            )
            if accumulatedText.isEmpty {
                accumulatedText = once.assistantText
            } else {
                accumulatedText.append(contentsOf: once.assistantText)
            }

            if once.toolCalls.isEmpty {
                let reasoning = once.reasoningText.trimmingCharacters(in: .whitespacesAndNewlines)
                return (
                    accumulatedText.trimmingCharacters(in: .whitespacesAndNewlines),
                    executedToolCalls,
                    reasoning
                )
            }

            if let assistantToolCallsMessage = once.assistantToolCallsMessage {
                messagesPayload.append(assistantToolCallsMessage)
            }

            let calls: [AIToolCall] = once.toolCalls.map { draft in
                let params = AIToolCall.parseOpenAIArguments(draft.arguments)
                return AIToolCall(
                    id: draft.id,
                    tool: draft.name,
                    parameters: params,
                    timestamp: Date()
                )
            }
            let executions = try await AIToolService.shared.executeBatch(calls) { execution in
                continuation.yield(.toolCall(execution.toolCall))
            }
            executedToolCalls.append(contentsOf: executions.map(\.toolCall))

            for (draft, execution) in zip(once.toolCalls, executions) {
                if Task.isCancelled { throw AIProviderError.cancelled }
                messagesPayload.append([
                    "role": "tool",
                    "tool_call_id": draft.id,
                    "content": toolOutputString(from: execution)
                ])
            }
        }

        throw AIProviderError.incomplete
    }

    private func streamChatCompletionsOnceWithRetry(
        url: URL,
        apiKey: String,
        model: String,
        messagesPayload: [[String: Any]],
        tools: [AIToolDefinition],
        mayCallTools: Bool,
        streamToUI: Bool,
        continuation: AsyncThrowingStream<AIStreamEvent, Error>.Continuation
    ) async throws -> StreamOnceResult {
        let maxAttempts = 2
        var attempt = 0
        var lastError: Error?

        while attempt < maxAttempts {
            if Task.isCancelled { throw AIProviderError.cancelled }
            var assistantText = ""
            do {
                return try await streamChatCompletionsOnce(
                    url: url,
                    apiKey: apiKey,
                    model: model,
                    messagesPayload: messagesPayload,
                    tools: tools,
                    mayCallTools: mayCallTools,
                    streamToUI: streamToUI,
                    continuation: continuation,
                    assistantText: &assistantText
                )
            } catch {
                lastError = error
                if shouldRetryStreamingError(error) && assistantText.isEmpty && attempt + 1 < maxAttempts {
                    attempt += 1
                    try await Task.sleep(nanoseconds: 350_000_000)
                    continue
                }
                throw error
            }
        }

        throw lastError ?? AIProviderError.invalidResponse("流式请求失败")
    }

    private func streamChatCompletionsOnce(
        url: URL,
        apiKey: String,
        model: String,
        messagesPayload: [[String: Any]],
        tools: [AIToolDefinition],
        mayCallTools: Bool,
        streamToUI: Bool,
        continuation: AsyncThrowingStream<AIStreamEvent, Error>.Continuation,
        assistantText: inout String
    ) async throws -> StreamOnceResult {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 120
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        if !apiKey.isEmpty { request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization") }

        var payload: [String: Any] = [
            "model": model,
            "messages": messagesPayload,
            "stream": true
        ]
        if !tools.isEmpty {
            payload["tools"] = tools.map { $0.openAIToolPayload() }
            payload["tool_choice"] = mayCallTools ? "auto" : "none"
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: payload, options: .sortedKeys)

        do {
            let (bytes, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw AIProviderError.invalidResponse("无效的 HTTP 响应")
            }
            logHTTPMeta(url: request.url, response: http)
            guard (200..<300).contains(http.statusCode) else {
                let errorBody = try await collectErrorBody(from: bytes, limit: 1_048_576)
                throw AIProviderError.httpStatus(http.statusCode, errorBody)
            }

            let contentType = normalizedContentType(from: http)
            if !isEventStreamContentType(contentType) {
                let bodyData = try await collectBodyData(from: bytes, limit: 8_388_608)
                if isJSONContentType(contentType) || contentType.isEmpty {
                    return try buildStreamOnceResultFromJSONData(
                        bodyData,
                        streamToUI: streamToUI,
                        continuation: continuation
                    )
                }

                if let jsonResult = try? buildStreamOnceResultFromJSONData(
                    bodyData,
                    streamToUI: streamToUI,
                    continuation: continuation
                ) {
                    return jsonResult
                }

                if let sseFallback = try? parseCompletionSSEData(bodyData) {
                    return buildStreamOnceResult(
                        text: sseFallback.text,
                        reasoningText: sseFallback.reasoningText,
                        toolCalls: sseFallback.toolCalls,
                        streamToUI: streamToUI,
                        continuation: continuation
                    )
                }

                throw AIProviderError.invalidResponse("不支持的响应 Content-Type：\(contentType)")
            }

            var dataLines: [String] = []
            var assistantReasoning = ""
            var finishReason: String?
            var toolAccumulators: [Int: ToolCallAccumulator] = [:]
            var lineBuffer: [UInt8] = []
            var hiddenTextFilter = AIHiddenTagFilter()

            for try await byte in bytes {
                if Task.isCancelled { throw AIProviderError.cancelled }
                if byte == 0x0A {
                    let line = decodeSSELine(from: lineBuffer)
                    lineBuffer.removeAll(keepingCapacity: true)
                    try consumeSSELine(
                        line,
                        dataLines: &dataLines,
                        continuation: continuation,
                        streamToUI: streamToUI,
                        assistantText: &assistantText,
                        assistantReasoning: &assistantReasoning,
                        hiddenTextFilter: &hiddenTextFilter,
                        toolAccumulators: &toolAccumulators,
                        finishReason: &finishReason
                    )
                } else {
                    lineBuffer.append(byte)
                }
            }

            if !lineBuffer.isEmpty {
                let line = decodeSSELine(from: lineBuffer)
                try consumeSSELine(
                    line,
                    dataLines: &dataLines,
                    continuation: continuation,
                    streamToUI: streamToUI,
                    assistantText: &assistantText,
                    assistantReasoning: &assistantReasoning,
                    hiddenTextFilter: &hiddenTextFilter,
                    toolAccumulators: &toolAccumulators,
                    finishReason: &finishReason
                )
            }

            _ = try flushSSEEvent(
                dataLines: &dataLines,
                continuation: continuation,
                streamToUI: streamToUI,
                assistantText: &assistantText,
                assistantReasoning: &assistantReasoning,
                hiddenTextFilter: &hiddenTextFilter,
                toolAccumulators: &toolAccumulators,
                finishReason: &finishReason
            )
            let trailingVisibleText = hiddenTextFilter.finish()
            if !trailingVisibleText.isEmpty {
                assistantText.append(contentsOf: trailingVisibleText)
                if streamToUI {
                    continuation.yield(.textDelta(trailingVisibleText))
                }
            }

            let drafts = makeToolCallDrafts(from: toolAccumulators)

            let assistantToolCallsMessage = buildAssistantToolCallsMessage(
                text: assistantText,
                toolCalls: drafts,
                reasoningContent: assistantReasoning.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? nil
                    : assistantReasoning
            )

            return StreamOnceResult(
                assistantText: assistantText,
                reasoningText: assistantReasoning,
                toolCalls: drafts,
                assistantToolCallsMessage: assistantToolCallsMessage,
                finishReason: finishReason
            )
        } catch {
            if error is AIProviderError { throw error }
            throw AIProviderError.network(error)
        }
    }

    @discardableResult
    private func flushSSEEvent(
        dataLines: inout [String],
        continuation: AsyncThrowingStream<AIStreamEvent, Error>.Continuation,
        streamToUI: Bool,
        assistantText: inout String,
        assistantReasoning: inout String,
        hiddenTextFilter: inout AIHiddenTagFilter,
        toolAccumulators: inout [Int: ToolCallAccumulator],
        finishReason: inout String?
    ) throws -> Bool {
        guard !dataLines.isEmpty else { return false }
        let payloadText = dataLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        dataLines.removeAll(keepingCapacity: true)

        let consumed = try consumeSSEPayloadText(
            payloadText,
            toolAccumulators: &toolAccumulators,
            finishReason: &finishReason,
            reasoningAccumulator: &assistantReasoning
        )
        if let piece = consumed.delta {
            let visible = hiddenTextFilter.consume(piece)
            if !visible.isEmpty {
                assistantText.append(contentsOf: visible)
                if streamToUI {
                    continuation.yield(.textDelta(visible))
                }
            }
        }

        return consumed.isDone
    }

    private func consumeSSELine(
        _ line: String,
        dataLines: inout [String],
        continuation: AsyncThrowingStream<AIStreamEvent, Error>.Continuation,
        streamToUI: Bool,
        assistantText: inout String,
        assistantReasoning: inout String,
        hiddenTextFilter: inout AIHiddenTagFilter,
        toolAccumulators: inout [Int: ToolCallAccumulator],
        finishReason: inout String?
    ) throws {
        if line.isEmpty {
            _ = try flushSSEEvent(
                dataLines: &dataLines,
                continuation: continuation,
                streamToUI: streamToUI,
                assistantText: &assistantText,
                assistantReasoning: &assistantReasoning,
                hiddenTextFilter: &hiddenTextFilter,
                toolAccumulators: &toolAccumulators,
                finishReason: &finishReason
            )
            return
        }

        guard line.hasPrefix("data:") else { return }
        var dataPart = String(line.dropFirst(5))
        if dataPart.hasPrefix(" ") {
            dataPart.removeFirst()
        }
        dataLines.append(dataPart)
    }

    private func parseCompletionJSONData(_ data: Data) throws -> (text: String, toolCalls: [AIToolCall], reasoningText: String) {
        let json = try AIProviderHTTP.decodeJSONDictionary(data)
        guard let choices = json["choices"] as? [[String: Any]],
              let firstChoice = choices.first,
              let message = firstChoice["message"] as? [String: Any] else {
            throw AIProviderError.invalidResponse("choices/message 缺失")
        }

        let text = AIHiddenTagFilter.strip(message["content"] as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let reasoningRaw = (message["reasoning_content"] as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let rawToolCalls = message["tool_calls"] as? [[String: Any]] ?? []
        let toolCalls = parseToolCalls(rawToolCalls)
        return (text, toolCalls, reasoningRaw)
    }

    private func parseCompletionSSEData(_ data: Data) throws -> (text: String, toolCalls: [AIToolCall], reasoningText: String) {
        guard let raw = String(data: data, encoding: .utf8) else {
            throw AIProviderError.invalidResponse("SSE 数据不是有效的 UTF-8 文本")
        }

        let normalized = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        var dataLines: [String] = []
        var assistantText = ""
        var assistantReasoning = ""
        var finishReason: String?
        var toolAccumulators: [Int: ToolCallAccumulator] = [:]
        var hiddenTextFilter = AIHiddenTagFilter()

        for line in normalized.components(separatedBy: "\n") {
            if line.isEmpty {
                let payloadText = dataLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                dataLines.removeAll(keepingCapacity: true)
                let consumed = try consumeSSEPayloadText(
                    payloadText,
                    toolAccumulators: &toolAccumulators,
                    finishReason: &finishReason,
                    reasoningAccumulator: &assistantReasoning
                )
                if let piece = consumed.delta {
                    assistantText.append(contentsOf: hiddenTextFilter.consume(piece))
                }
                continue
            }

            guard line.hasPrefix("data:") else { continue }
            var dataPart = String(line.dropFirst(5))
            if dataPart.hasPrefix(" ") {
                dataPart.removeFirst()
            }
            dataLines.append(dataPart)
        }

        if !dataLines.isEmpty {
            let payloadText = dataLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            let consumed = try consumeSSEPayloadText(
                payloadText,
                toolAccumulators: &toolAccumulators,
                finishReason: &finishReason,
                reasoningAccumulator: &assistantReasoning
            )
            if let piece = consumed.delta {
                assistantText.append(contentsOf: hiddenTextFilter.consume(piece))
            }
        }
        assistantText.append(contentsOf: hiddenTextFilter.finish())

        let toolCalls = makeToolCallDrafts(from: toolAccumulators).map { draft in
            AIToolCall(
                id: draft.id,
                tool: draft.name,
                parameters: AIToolCall.parseOpenAIArguments(draft.arguments),
                timestamp: Date()
            )
        }

        return (
            assistantText.trimmingCharacters(in: .whitespacesAndNewlines),
            toolCalls,
            assistantReasoning.trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }

    private func buildStreamOnceResultFromJSONData(
        _ data: Data,
        streamToUI: Bool,
        continuation: AsyncThrowingStream<AIStreamEvent, Error>.Continuation
    ) throws -> StreamOnceResult {
        let parsed = try parseCompletionJSONData(data)
        return buildStreamOnceResult(
            text: parsed.text,
            reasoningText: parsed.reasoningText,
            toolCalls: parsed.toolCalls,
            streamToUI: streamToUI,
            continuation: continuation
        )
    }

    private func buildStreamOnceResult(
        text: String,
        reasoningText: String,
        toolCalls: [AIToolCall],
        streamToUI: Bool,
        continuation: AsyncThrowingStream<AIStreamEvent, Error>.Continuation
    ) -> StreamOnceResult {
        let trimmed = AIHiddenTagFilter.strip(text)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if streamToUI, !trimmed.isEmpty {
            continuation.yield(.textDelta(trimmed))
        }

        let drafts = toolCalls.enumerated().map { idx, call in
            ToolCallDraft(
                index: idx,
                id: call.id,
                name: call.tool,
                arguments: serializeParameters(call.parameters)
            )
        }

        let trimmedReasoning = reasoningText.trimmingCharacters(in: .whitespacesAndNewlines)

        return StreamOnceResult(
            assistantText: trimmed,
            reasoningText: reasoningText,
            toolCalls: drafts,
            assistantToolCallsMessage: buildAssistantToolCallsMessage(
                text: trimmed,
                toolCalls: drafts,
                reasoningContent: trimmedReasoning.isEmpty ? nil : reasoningText
            ),
            finishReason: nil
        )
    }

    private func consumeSSEPayloadText(
        _ payloadText: String,
        toolAccumulators: inout [Int: ToolCallAccumulator],
        finishReason: inout String?,
        reasoningAccumulator: inout String
    ) throws -> (delta: String?, isDone: Bool) {
        guard !payloadText.isEmpty else { return (nil, false) }
        if payloadText == "[DONE]" { return (nil, true) }

        guard let payloadData = payloadText.data(using: .utf8),
              let payload = try JSONSerialization.jsonObject(with: payloadData, options: [.fragmentsAllowed]) as? [String: Any] else {
            throw AIProviderError.invalidResponse("SSE 事件解析失败：\(String(payloadText.prefix(200)))")
        }

        if let errorDict = payload["error"] as? [String: Any] {
            let message = (errorDict["message"] as? String)
                ?? (errorDict["type"] as? String)
                ?? "未知错误"
            if message.localizedCaseInsensitiveContains("provider returned error") {
                throw AIProviderError.invalidResponse("OpenRouter 上游模型临时错误（Provider returned error），请重试。")
            }
            throw AIProviderError.invalidResponse("OpenAI SSE 错误：\(message)")
        }

        guard let choices = payload["choices"] as? [[String: Any]],
              let choice = choices.first else {
            return (nil, false)
        }

        if let reason = choice["finish_reason"] as? String, !reason.isEmpty {
            finishReason = reason
        }

        var piece: String?
        if let delta = choice["delta"] as? [String: Any] {
            if let thinking = delta["reasoning_content"] as? String, !thinking.isEmpty {
                reasoningAccumulator.append(thinking)
            }
            if let text = delta["content"] as? String, !text.isEmpty {
                piece = text
            }
            if let rawToolCalls = delta["tool_calls"] as? [[String: Any]] {
                for raw in rawToolCalls {
                    mergeToolCallDelta(raw, into: &toolAccumulators)
                }
            }
        }

        return (piece, false)
    }

    private func makeToolCallDrafts(from toolAccumulators: [Int: ToolCallAccumulator]) -> [ToolCallDraft] {
        toolAccumulators.keys.sorted().compactMap { index -> ToolCallDraft? in
            guard let item = toolAccumulators[index],
                  let name = item.name,
                  !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return nil
            }

            let rawID = item.id?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let id = rawID.isEmpty ? UUID().uuidString : rawID

            return ToolCallDraft(
                index: index,
                id: id,
                name: name,
                arguments: item.arguments.isEmpty ? "{}" : item.arguments
            )
        }
    }

    private func mergeToolCallDelta(_ raw: [String: Any], into accumulators: inout [Int: ToolCallAccumulator]) {
        let index: Int = {
            if let value = raw["index"] as? Int {
                return value
            }
            if let value = raw["index"] as? NSNumber {
                return value.intValue
            }
            if let text = raw["index"] as? String, let value = Int(text) {
                return value
            }
            return (accumulators.keys.max() ?? -1) + 1
        }()

        var updated = accumulators[index] ?? ToolCallAccumulator()
        if let id = raw["id"] as? String, !id.isEmpty {
            updated.id = id
        }
        if let type = raw["type"] as? String, !type.isEmpty {
            updated.type = type
        }
        if let function = raw["function"] as? [String: Any] {
            if let name = function["name"] as? String, !name.isEmpty {
                updated.name = name
            }
            if let arguments = function["arguments"] as? String, !arguments.isEmpty {
                updated.arguments += arguments
            }
        }

        accumulators[index] = updated
    }

    private func buildAssistantToolCallsMessage(
        text: String,
        toolCalls: [ToolCallDraft],
        reasoningContent: String?
    ) -> [String: Any]? {
        guard !toolCalls.isEmpty else { return nil }

        let toolCallPayload: [[String: Any]] = toolCalls.map { call in
            [
                "id": call.id,
                "type": "function",
                "function": [
                    "name": call.name,
                    "arguments": call.arguments
                ]
            ]
        }

        var message: [String: Any] = [
            "role": "assistant",
            "content": text,
            "tool_calls": toolCallPayload
        ]
        if let reasoningContent,
           !reasoningContent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            message["reasoning_content"] = reasoningContent
        }
        return message
    }

    private func toolOutputString(from execution: AIToolExecutionResult) -> String {
        guard let result = execution.toolCall.result else {
            return execution.outputText
        }

        switch result {
        case .string(let value):
            return value
        case .number(let value):
            if value.rounded() == value {
                return String(Int(value))
            }
            return String(value)
        case .bool(let value):
            return value ? "true" : "false"
        case .null:
            return "null"
        case .object, .array:
            let object = result.foundationObject
            guard JSONSerialization.isValidJSONObject(object),
                  let data = try? JSONSerialization.data(withJSONObject: object, options: []),
                  let text = String(data: data, encoding: .utf8) else {
                return String(describing: object)
            }
            return text
        }
    }

    private func serializeParameters(_ parameters: [String: AIJSONValue]) -> String {
        let object = parameters.mapValues { $0.foundationObject }
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object, options: []),
              let text = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return text
    }

    private func normalizedContentType(from response: HTTPURLResponse) -> String {
        response.value(forHTTPHeaderField: "Content-Type")?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased() ?? ""
    }

    private func isEventStreamContentType(_ contentType: String) -> Bool {
        contentType.contains("text/event-stream")
    }

    private func isJSONContentType(_ contentType: String) -> Bool {
        contentType.contains("application/json") || contentType.contains("+json")
    }

    private func shouldRetryStreamingError(_ error: Error) -> Bool {
        if let providerError = error as? AIProviderError {
            switch providerError {
            case .invalidResponse(let message):
                let lower = message.lowercased()
                return lower.contains("provider returned error")
                    || lower.contains("上游模型临时错误")
                    || lower.contains("temporarily unavailable")
            case .httpStatus(let code, _):
                return [408, 429, 500, 502, 503, 504, 520, 522, 524].contains(code)
            case .network(let inner):
                if let urlError = inner as? URLError {
                    return [
                        .timedOut,
                        .networkConnectionLost,
                        .cannotConnectToHost,
                        .cannotFindHost,
                        .dnsLookupFailed
                    ].contains(urlError.code)
                }
                return false
            case .notConfigured, .invalidBaseURL, .cancelled, .incomplete, .refused:
                return false
            }
        }
        return false
    }

    private func collectBodyData(from bytes: URLSession.AsyncBytes, limit: Int) async throws -> Data {
        var data = Data()
        data.reserveCapacity(min(limit, 4096))

        for try await byte in bytes {
            if data.count >= limit { break }
            data.append(byte)
        }

        return data
    }

    private func decodeSSELine(from bytes: [UInt8]) -> String {
        var line = String(decoding: bytes, as: UTF8.self)
        if line.hasSuffix("\r") {
            line.removeLast()
        }
        return line
    }

    private func collectErrorBody(from bytes: URLSession.AsyncBytes, limit: Int) async throws -> String {
        let data = try await collectBodyData(from: bytes, limit: limit)
        return AIProviderHTTP.stringBody(data)
    }

    private func logHTTPMeta(url: URL?, response: HTTPURLResponse) {
        let finalURL = (url ?? response.url)?.absoluteString ?? "<unknown>"
        let contentType = response.value(forHTTPHeaderField: "Content-Type") ?? "<unknown>"
        print("[OpenAIAPIProvider] URL=\(finalURL) | HTTP=\(response.statusCode) | Content-Type=\(contentType)")
    }
}
