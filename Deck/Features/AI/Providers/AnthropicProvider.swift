// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

final class AnthropicProvider: AIProviderProtocol, @unchecked Sendable {
    static let shared = AnthropicProvider()

    private struct ToolUseAccumulator {
        var id: String
        var name: String
        var initialInput: [String: Any]
        var inputJSONBuffer: String
    }

    private struct FinalizedToolUse {
        var index: Int
        var id: String
        var name: String
        var input: [String: Any]
    }

    private struct StreamedTurn {
        var text: String
        var toolCalls: [AIToolCall]
        var assistantMessagePayload: [String: Any]?
        var stopReason: String?
    }

    private let session: URLSession
    private let requests = AIProviderRequests()

    init(session: URLSession = .shared) {
        self.session = session
    }

    var providerType: AIProviderType { .anthropic }
    var name: String { "Anthropic API" }

    var currentModel: String {
        AIProviderConfiguration.fromUserDefaults().model(for: .anthropic)
    }

    var contextWindowSize: Int {
        AIModelLimits.window(of: .anthropic, model: currentModel, usual: 200_000)
    }

    var isConfigured: Bool {
        let config = AIProviderConfiguration.fromUserDefaults()
        let hasURL = !config.anthropicBaseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasModel = !currentModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasAPIKey = !(AIKeychainService.shared.getAPIKey(for: .anthropic) ?? "").isEmpty
        return hasURL && hasModel && hasAPIKey
    }

    func sendMessage(
        messages: [AIMessage],
        tools: [AIToolDefinition],
        stream: Bool,
        context: AIProviderCallContext?
    ) -> AsyncThrowingStream<AIStreamEvent, Error> {
        _ = context
        return requests.stream { [self] continuation in
            do {
                let result: (text: String, toolCalls: [AIToolCall])
                if stream {
                    result = try await self.requestStreamingCompletion(
                        messages: messages,
                        tools: tools,
                        continuation: continuation
                    )
                } else {
                    result = try await self.requestCompletion(messages: messages, tools: tools)
                    await AIProviderHTTP.emitText(result.text, stream: false, continuation: continuation)
                    for toolCall in result.toolCalls {
                        if Task.isCancelled { throw AIProviderError.cancelled }
                        continuation.yield(.toolCall(toolCall))
                    }
                }

                let done = AIMessage.assistant(
                    text: result.text,
                    format: .markdown,
                    toolCalls: result.toolCalls.isEmpty ? nil : result.toolCalls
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
        requests.cancelCurrent()
    }

    private func requestCompletion(
        messages: [AIMessage],
        tools: [AIToolDefinition]
    ) async throws -> (text: String, toolCalls: [AIToolCall]) {
        let config = AIProviderConfiguration.fromUserDefaults()
        guard let apiKey = AIKeychainService.shared.getAPIKey(for: .anthropic),
              !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AIProviderError.notConfigured("Anthropic API Key 未配置。")
        }

        let url = try AIProviderHTTP.makeAnthropicMessagesURL(baseURL: config.anthropicBaseURL)
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 300
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")

        let payload = requestPayload(
            systemPrompt: messages.first(where: { $0.role == .system })?.content.text,
            messages: messages.compactMap { $0.anthropicMessagePayload() },
            tools: tools.map { $0.anthropicToolPayload() },
            stream: false
        )
        request.httpBody = try JSONSerialization.data(withJSONObject: payload, options: .sortedKeys)

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw AIProviderError.invalidResponse("无效的 HTTP 响应")
            }
            guard (200..<300).contains(http.statusCode) else {
                throw AIProviderError.httpStatus(http.statusCode, AIProviderHTTP.stringBody(data))
            }

            let json = try AIProviderHTTP.decodeJSONDictionary(data)
            guard let content = json["content"] as? [[String: Any]] else {
                throw AIProviderError.invalidResponse("content 缺失")
            }
            let parsed = parseAnthropicContentBlocks(content)
            return (parsed.text, parsed.toolCalls)
        } catch {
            if error is AIProviderError { throw error }
            throw AIProviderError.network(error)
        }
    }

    /// A request with marks for the service's cache: after the tools and instructions, before the
    /// person's newest message, and at the end, where the next round of the same answer goes on.
    private func requestPayload(systemPrompt: String?, messages: [[String: Any]], tools: [[String: Any]], stream: Bool) -> [String: Any] {
        let room = stream ? AIContextBudget(window: contextWindowSize).answerRoom : 16_000
        var payload: [String: Any] = [
            "model": currentModel,
            "max_tokens": min(AIModelLimits.longestAnswer(of: .anthropic, model: currentModel) ?? 8_192, room),
            "stream": stream
        ]
        if let systemPrompt, !systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            payload["system"] = [["type": "text", "text": systemPrompt, "cache_control": ["type": "ephemeral"]] as [String: Any]]
        }
        if !tools.isEmpty { payload["tools"] = tools }
        let effort = AIProviderConfiguration.fromUserDefaults().effort(for: .anthropic)
        if !effort.isEmpty { payload["output_config"] = ["effort": effort] }
        var messages = messages
        let question = messages.lastIndex { $0["role"] as? String == "user" && !Self.isToolResult($0) } ?? 0
        for index in Set([question - 1, messages.count - 1]) where messages.indices.contains(index) {
            messages[index] = Self.marked(messages[index])
        }
        payload["messages"] = messages
        return payload
    }

    private static func isToolResult(_ message: [String: Any]) -> Bool {
        (message["content"] as? [[String: Any]])?.contains { $0["type"] as? String == "tool_result" } ?? false
    }

    private static func marked(_ message: [String: Any]) -> [String: Any] {
        var message = message
        var blocks = message["content"] as? [[String: Any]] ?? [["type": "text", "text": message["content"] as? String ?? ""]]
        // Neither empty text nor reasoning takes a mark.
        guard let last = blocks.last, let type = last["type"] as? String, !type.hasSuffix("thinking"),
              type != "text" || (last["text"] as? String)?.isEmpty == false else { return message }
        blocks[blocks.count - 1]["cache_control"] = ["type": "ephemeral"]
        message["content"] = blocks
        return message
    }

    private func requestStreamingCompletion(
        messages: [AIMessage],
        tools: [AIToolDefinition],
        continuation: AsyncThrowingStream<AIStreamEvent, Error>.Continuation
    ) async throws -> (text: String, toolCalls: [AIToolCall]) {
        let config = AIProviderConfiguration.fromUserDefaults()
        guard let apiKey = AIKeychainService.shared.getAPIKey(for: .anthropic),
              !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AIProviderError.notConfigured("Anthropic API Key 未配置。")
        }

        let url = try AIProviderHTTP.makeAnthropicMessagesURL(baseURL: config.anthropicBaseURL)
        let systemPrompt = messages.first(where: { $0.role == .system })?.content.text
        var messageHistory = messages.compactMap { $0.anthropicMessagePayload() }
        var accumulatedText = ""
        var executedToolCalls: [AIToolCall] = []
        let room = roomWithinAnswer(instructions: systemPrompt ?? "", tools: tools)

        for round in 1...AIAgentLoopControl.maxToolLoopIterations {
            if Task.isCancelled { throw AIProviderError.cancelled }
            if AIToolHistoryTrimmer.trim(&messageHistory, toFit: room) {
                // Reasoning is only valid with the messages it was written after.
                messageHistory = messageHistory.map(Self.withoutReasoning)
            }

            let turn: StreamedTurn
            do {
                turn = try await streamOneTurn(
                    url: url,
                    apiKey: apiKey,
                    model: currentModel,
                    systemPrompt: systemPrompt,
                    messagesPayload: messageHistory,
                    tools: tools,
                    mayCallTools: round < AIAgentLoopControl.maxToolLoopIterations,
                    eagerInputStreaming: true,
                    continuation: continuation
                )
            } catch {
                if shouldRetryWithoutEagerInputStreaming(error) {
                    turn = try await streamOneTurn(
                        url: url,
                        apiKey: apiKey,
                        model: currentModel,
                        systemPrompt: systemPrompt,
                        messagesPayload: messageHistory,
                        tools: tools,
                        mayCallTools: round < AIAgentLoopControl.maxToolLoopIterations,
                        eagerInputStreaming: false,
                        continuation: continuation
                    )
                } else {
                    throw error
                }
            }

            if !turn.text.isEmpty {
                accumulatedText += turn.text
            }

            if turn.toolCalls.isEmpty {
                if turn.stopReason == "pause_turn" {
                    if let assistantMessagePayload = turn.assistantMessagePayload {
                        messageHistory.append(assistantMessagePayload)
                        continue
                    }
                    return (accumulatedText.trimmingCharacters(in: .whitespacesAndNewlines), executedToolCalls)
                }
                if turn.stopReason == "refusal", accumulatedText.isEmpty {
                    throw AIProviderError.refused
                }
                return (accumulatedText.trimmingCharacters(in: .whitespacesAndNewlines), executedToolCalls)
            }

            if let assistantMessagePayload = turn.assistantMessagePayload {
                messageHistory.append(assistantMessagePayload)
            }

            let executions = try await AIToolService.shared.executeBatch(turn.toolCalls) { execution in
                continuation.yield(.toolCall(execution.toolCall))
            }
            executedToolCalls.append(contentsOf: executions.map(\.toolCall))

            var toolResultBlocks: [[String: Any]] = []
            for (call, execution) in zip(turn.toolCalls, executions) {
                if Task.isCancelled { throw AIProviderError.cancelled }

                var block: [String: Any] = [
                    "type": "tool_result",
                    "tool_use_id": call.id,
                    "content": toolResultContentString(execution)
                ]
                if isErrorToolCall(execution.toolCall) {
                    block["is_error"] = true
                }
                toolResultBlocks.append(block)
            }

            if !toolResultBlocks.isEmpty {
                messageHistory.append([
                    "role": "user",
                    "content": toolResultBlocks
                ])
            }
        }

        throw AIProviderError.incomplete
    }

    private static func withoutReasoning(_ message: [String: Any]) -> [String: Any] {
        guard let blocks = message["content"] as? [[String: Any]] else { return message }
        var message = message
        message["content"] = blocks.filter { !["thinking", "redacted_thinking"].contains($0["type"] as? String) }
        return message
    }

    private func streamOneTurn(
        url: URL,
        apiKey: String,
        model: String,
        systemPrompt: String?,
        messagesPayload: [[String: Any]],
        tools: [AIToolDefinition],
        mayCallTools: Bool,
        eagerInputStreaming: Bool,
        continuation: AsyncThrowingStream<AIStreamEvent, Error>.Continuation
    ) async throws -> StreamedTurn {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 120
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")

        var payload = requestPayload(
            systemPrompt: systemPrompt,
            messages: messagesPayload,
            tools: anthropicToolsPayload(from: tools, eagerInputStreaming: eagerInputStreaming),
            stream: true
        )
        // After this many rounds the model has to say what it has.
        if !mayCallTools, !tools.isEmpty { payload["tool_choice"] = ["type": "none"] }
        request.httpBody = try JSONSerialization.data(withJSONObject: payload, options: .sortedKeys)

        do {
            let (bytes, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw AIProviderError.invalidResponse("无效的 HTTP 响应")
            }
            guard (200..<300).contains(http.statusCode) else {
                let errorBody = try await collectErrorBody(from: bytes, limit: 1_048_576)
                throw AIProviderError.httpStatus(http.statusCode, errorBody)
            }

            let contentType = normalizedContentType(from: http)
            if !contentType.contains("text/event-stream") {
                let bodyData = try await collectBodyData(from: bytes, limit: 8_388_608)
                return try buildTurnFromNonStreamJSONData(bodyData, continuation: continuation)
            }

            var currentEventName: String?
            var dataLines: [String] = []
            var lineBuffer: [UInt8] = []

            var textByIndex: [Int: String] = [:]
            var reasoning: [Int: [String: Any]] = [:]
            var toolAccumulators: [Int: ToolUseAccumulator] = [:]
            var finalizedToolUses: [Int: FinalizedToolUse] = [:]
            var streamedText = ""
            var stopReason: String?
            var hiddenTextFilter = AIHiddenTagFilter()
            var lastVisibleTextIndex: Int?

            for try await byte in bytes {
                if Task.isCancelled { throw AIProviderError.cancelled }

                if byte == 0x0A {
                    let line = decodeSSELine(from: lineBuffer)
                    lineBuffer.removeAll(keepingCapacity: true)
                    try consumeSSELine(
                        line,
                        currentEventName: &currentEventName,
                        dataLines: &dataLines,
                        textByIndex: &textByIndex,
                        reasoning: &reasoning,
                        hiddenTextFilter: &hiddenTextFilter,
                        lastVisibleTextIndex: &lastVisibleTextIndex,
                        toolAccumulators: &toolAccumulators,
                        finalizedToolUses: &finalizedToolUses,
                        streamedText: &streamedText,
                        stopReason: &stopReason,
                        continuation: continuation
                    )
                } else {
                    lineBuffer.append(byte)
                }
            }

            if !lineBuffer.isEmpty {
                let line = decodeSSELine(from: lineBuffer)
                try consumeSSELine(
                    line,
                    currentEventName: &currentEventName,
                    dataLines: &dataLines,
                    textByIndex: &textByIndex,
                    reasoning: &reasoning,
                    hiddenTextFilter: &hiddenTextFilter,
                    lastVisibleTextIndex: &lastVisibleTextIndex,
                    toolAccumulators: &toolAccumulators,
                    finalizedToolUses: &finalizedToolUses,
                    streamedText: &streamedText,
                    stopReason: &stopReason,
                    continuation: continuation
                )
            }

            // Trigger a final flush to handle any leftover data lines.
            try consumeSSELine(
                "",
                currentEventName: &currentEventName,
                dataLines: &dataLines,
                textByIndex: &textByIndex,
                reasoning: &reasoning,
                hiddenTextFilter: &hiddenTextFilter,
                lastVisibleTextIndex: &lastVisibleTextIndex,
                toolAccumulators: &toolAccumulators,
                finalizedToolUses: &finalizedToolUses,
                streamedText: &streamedText,
                stopReason: &stopReason,
                continuation: continuation
            )
            let trailingVisibleText = hiddenTextFilter.finish()
            if !trailingVisibleText.isEmpty {
                streamedText.append(contentsOf: trailingVisibleText)
                if let lastVisibleTextIndex {
                    textByIndex[lastVisibleTextIndex, default: ""].append(contentsOf: trailingVisibleText)
                }
                continuation.yield(.textDelta(trailingVisibleText))
            }

            // Fallback: if the server never sent a content_block_stop, finalize collected tool_use blocks anyway.
            for (index, accumulator) in toolAccumulators {
                if finalizedToolUses[index] != nil { continue }
                let finalInput = try parseToolUseInput(from: accumulator)
                let finalID = accumulator.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? UUID().uuidString
                    : accumulator.id
                let finalName = accumulator.name.trimmingCharacters(in: .whitespacesAndNewlines)
                if finalName.isEmpty { continue }
                finalizedToolUses[index] = FinalizedToolUse(
                    index: index,
                    id: finalID,
                    name: finalName,
                    input: finalInput
                )
            }

            let orderedToolUses = finalizedToolUses.keys.sorted().compactMap { finalizedToolUses[$0] }
            let toolCalls = orderedToolUses.map { toolUse in
                AIToolCall(
                    id: toolUse.id,
                    tool: toolUse.name,
                    parameters: toolUse.input.mapValues { AIJSONValue.from(any: $0) },
                    timestamp: Date()
                )
            }

            let assistantPayload = buildAssistantMessagePayload(
                textByIndex: textByIndex,
                toolUsesByIndex: finalizedToolUses,
                reasoning: reasoning
            )

            return StreamedTurn(
                text: streamedText,
                toolCalls: toolCalls,
                assistantMessagePayload: assistantPayload,
                stopReason: stopReason
            )
        } catch {
            if error is AIProviderError { throw error }
            if error is CancellationError { throw AIProviderError.cancelled }
            throw AIProviderError.network(error)
        }
    }

    private func buildTurnFromNonStreamJSONData(
        _ data: Data,
        continuation: AsyncThrowingStream<AIStreamEvent, Error>.Continuation
    ) throws -> StreamedTurn {
        let json = try AIProviderHTTP.decodeJSONDictionary(data)
        guard let content = json["content"] as? [[String: Any]] else {
            throw AIProviderError.invalidResponse("content 缺失")
        }

        let parsed = parseAnthropicContentBlocks(content)
        if !parsed.text.isEmpty {
            continuation.yield(.textDelta(parsed.text))
        }

        let assistantContent: [[String: Any]] = content.compactMap { block in
            guard let type = block["type"] as? String else { return nil }
            switch type {
            case "text":
                guard let rawText = block["text"] as? String else { return nil }
                let text = AIHiddenTagFilter.strip(rawText)
                guard !text.isEmpty else { return nil }
                return [
                    "type": "text",
                    "text": text
                ]
            case "tool_use":
                guard let id = block["id"] as? String,
                      let name = block["name"] as? String else {
                    return nil
                }
                return [
                    "type": "tool_use",
                    "id": id,
                    "name": name,
                    "input": (block["input"] as? [String: Any]) ?? [:]
                ]
            default:
                return nil
            }
        }

        let assistantPayload: [String: Any]? = assistantContent.isEmpty ? nil : [
            "role": "assistant",
            "content": assistantContent
        ]

        return StreamedTurn(
            text: parsed.text,
            toolCalls: parsed.toolCalls,
            assistantMessagePayload: parsed.toolCalls.isEmpty ? nil : assistantPayload,
            stopReason: json["stop_reason"] as? String
        )
    }

    private func consumeSSELine(
        _ line: String,
        currentEventName: inout String?,
        dataLines: inout [String],
        textByIndex: inout [Int: String],
        reasoning: inout [Int: [String: Any]],
        hiddenTextFilter: inout AIHiddenTagFilter,
        lastVisibleTextIndex: inout Int?,
        toolAccumulators: inout [Int: ToolUseAccumulator],
        finalizedToolUses: inout [Int: FinalizedToolUse],
        streamedText: inout String,
        stopReason: inout String?,
        continuation: AsyncThrowingStream<AIStreamEvent, Error>.Continuation
    ) throws {
        if line.isEmpty {
            try flushSSEEvent(
                eventName: currentEventName,
                dataLines: &dataLines,
                textByIndex: &textByIndex,
                reasoning: &reasoning,
                hiddenTextFilter: &hiddenTextFilter,
                lastVisibleTextIndex: &lastVisibleTextIndex,
                toolAccumulators: &toolAccumulators,
                finalizedToolUses: &finalizedToolUses,
                streamedText: &streamedText,
                stopReason: &stopReason,
                continuation: continuation
            )
            currentEventName = nil
            return
        }

        if line.hasPrefix("event:") {
            currentEventName = String(line.dropFirst(6)).trimmingCharacters(in: .whitespaces)
            return
        }

        if line.hasPrefix("data:") {
            var dataPart = String(line.dropFirst(5))
            if dataPart.hasPrefix(" ") {
                dataPart.removeFirst()
            }
            dataLines.append(dataPart)
        }
    }

    private func flushSSEEvent(
        eventName: String?,
        dataLines: inout [String],
        textByIndex: inout [Int: String],
        reasoning: inout [Int: [String: Any]],
        hiddenTextFilter: inout AIHiddenTagFilter,
        lastVisibleTextIndex: inout Int?,
        toolAccumulators: inout [Int: ToolUseAccumulator],
        finalizedToolUses: inout [Int: FinalizedToolUse],
        streamedText: inout String,
        stopReason: inout String?,
        continuation: AsyncThrowingStream<AIStreamEvent, Error>.Continuation
    ) throws {
        guard !dataLines.isEmpty else { return }
        let payloadText = dataLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        dataLines.removeAll(keepingCapacity: true)

        guard !payloadText.isEmpty else { return }
        if payloadText == "[DONE]" { return }

        guard let payloadData = payloadText.data(using: .utf8),
              let payload = try JSONSerialization.jsonObject(with: payloadData, options: [.fragmentsAllowed]) as? [String: Any] else {
            throw AIProviderError.invalidResponse("SSE 事件解析失败：\(String(payloadText.prefix(200)))")
        }

        let type = (payload["type"] as? String)
            ?? eventName
            ?? ""

        switch type {
        case "content_block_start":
            guard let index = intValue(any: payload["index"]),
                  let contentBlock = payload["content_block"] as? [String: Any],
                  let blockType = contentBlock["type"] as? String else {
                return
            }
            if ["thinking", "redacted_thinking"].contains(blockType) { reasoning[index] = contentBlock }
            if blockType == "tool_use" {
                let id = (contentBlock["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                let name = (contentBlock["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                toolAccumulators[index] = ToolUseAccumulator(
                    id: (id?.isEmpty == false ? id! : UUID().uuidString),
                    name: name ?? "",
                    initialInput: (contentBlock["input"] as? [String: Any]) ?? [:],
                    inputJSONBuffer: ""
                )
            }

        case "content_block_delta":
            guard let index = intValue(any: payload["index"]),
                  let delta = payload["delta"] as? [String: Any],
                  let deltaType = delta["type"] as? String else {
                return
            }

            if deltaType == "text_delta" {
                guard let piece = delta["text"] as? String, !piece.isEmpty else { return }
                let visible = hiddenTextFilter.consume(piece)
                guard !visible.isEmpty else { return }
                textByIndex[index, default: ""] += visible
                streamedText += visible
                lastVisibleTextIndex = index
                continuation.yield(.textDelta(visible))
                return
            }

            for (type, field) in [("thinking_delta", "thinking"), ("signature_delta", "signature")] where deltaType == type {
                let written = reasoning[index]?[field] as? String ?? ""
                reasoning[index]?[field] = written + (delta[field] as? String ?? "")
            }

            if deltaType == "input_json_delta" {
                guard let partial = delta["partial_json"] as? String else { return }
                var accumulator = toolAccumulators[index] ?? ToolUseAccumulator(
                    id: UUID().uuidString,
                    name: "",
                    initialInput: [:],
                    inputJSONBuffer: ""
                )
                accumulator.inputJSONBuffer += partial
                toolAccumulators[index] = accumulator
            }

        case "content_block_stop":
            guard let index = intValue(any: payload["index"]),
                  let accumulator = toolAccumulators[index] else {
                return
            }
            let input = try parseToolUseInput(from: accumulator)
            let trimmedName = accumulator.name.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedName.isEmpty {
                finalizedToolUses[index] = FinalizedToolUse(
                    index: index,
                    id: accumulator.id,
                    name: trimmedName,
                    input: input
                )
            }
            toolAccumulators[index] = nil

        case "message_delta":
            if let delta = payload["delta"] as? [String: Any],
               let reason = delta["stop_reason"] as? String,
               !reason.isEmpty {
                stopReason = reason
            }

        case "error":
            let errorPayload = payload["error"] as? [String: Any]
            let message = (errorPayload?["message"] as? String)
                ?? (errorPayload?["type"] as? String)
                ?? "未知错误"
            throw AIProviderError.invalidResponse("Anthropic error: \(message)")

        default:
            break
        }
    }

    private func parseAnthropicContentBlocks(_ content: [[String: Any]]) -> (text: String, toolCalls: [AIToolCall]) {
        var textBlocks: [String] = []
        var toolCalls: [AIToolCall] = []

        for block in content {
            guard let type = block["type"] as? String else { continue }
            switch type {
            case "text":
                if let text = block["text"] as? String, !text.isEmpty {
                    textBlocks.append(text)
                }
            case "tool_use":
                guard let name = block["name"] as? String else { continue }
                let id = (block["id"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? UUID().uuidString
                let input = (block["input"] as? [String: Any]) ?? [:]
                let parameters = input.mapValues { AIJSONValue.from(any: $0) }
                toolCalls.append(
                    AIToolCall(
                        id: id,
                        tool: name,
                        parameters: parameters,
                        timestamp: Date()
                    )
                )
            default:
                continue
            }
        }

        let text = AIHiddenTagFilter.strip(textBlocks.joined(separator: "\n\n"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (text, toolCalls)
    }

    private func parseJSONObject(_ raw: String) -> [String: Any]? {
        guard let data = raw.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else {
            return nil
        }
        return object as? [String: Any]
    }

    private func parseToolUseInput(from accumulator: ToolUseAccumulator) throws -> [String: Any] {
        let base = accumulator.initialInput
        let patchRaw = accumulator.inputJSONBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !patchRaw.isEmpty else { return base }

        guard let parsed = parseJSONObject(patchRaw) else {
            throw AIProviderError.invalidResponse("Anthropic tool_use 参数不是完整 JSON：\(String(patchRaw.prefix(200)))")
        }

        return base.merging(parsed) { _, new in new }
    }

    private func buildAssistantMessagePayload(
        textByIndex: [Int: String],
        toolUsesByIndex: [Int: FinalizedToolUse],
        reasoning: [Int: [String: Any]]
    ) -> [String: Any]? {
        let allIndexes = Set(textByIndex.keys).union(toolUsesByIndex.keys).union(reasoning.keys).sorted()
        guard !textByIndex.isEmpty || !toolUsesByIndex.isEmpty else { return nil }

        var content: [[String: Any]] = []
        for index in allIndexes {
            // The model goes on from its own reasoning, which it gets back as it came.
            if let block = reasoning[index] { content.append(block) }
            if let text = textByIndex[index],
               !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                content.append([
                    "type": "text",
                    "text": text
                ])
            }
            if let toolUse = toolUsesByIndex[index] {
                content.append([
                    "type": "tool_use",
                    "id": toolUse.id,
                    "name": toolUse.name,
                    "input": toolUse.input
                ])
            }
        }

        guard !content.isEmpty else { return nil }
        return [
            "role": "assistant",
            "content": content
        ]
    }

    private func toolResultContentString(_ execution: AIToolExecutionResult) -> String {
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

    private func isErrorToolCall(_ call: AIToolCall) -> Bool {
        if call.approved == false {
            return true
        }

        guard case .object(let object)? = call.result,
              let okValue = object["ok"],
              let ok = aiJSONBool(okValue) else {
            return false
        }
        return !ok
    }

    private func aiJSONBool(_ value: AIJSONValue) -> Bool? {
        switch value {
        case .bool(let bool):
            return bool
        case .number(let number):
            return number != 0
        case .string(let string):
            let lower = string.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if lower == "true" || lower == "1" { return true }
            if lower == "false" || lower == "0" { return false }
            return nil
        default:
            return nil
        }
    }

    private func intValue(any: Any?) -> Int? {
        if let value = any as? Int { return value }
        if let value = any as? NSNumber { return value.intValue }
        if let value = any as? String { return Int(value) }
        return nil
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

    private func collectErrorBody(from bytes: URLSession.AsyncBytes, limit: Int) async throws -> String {
        let data = try await collectBodyData(from: bytes, limit: limit)
        return AIProviderHTTP.stringBody(data)
    }

    private func decodeSSELine(from bytes: [UInt8]) -> String {
        var line = String(decoding: bytes, as: UTF8.self)
        if line.hasSuffix("\r") {
            line.removeLast()
        }
        return line
    }

    private func normalizedContentType(from response: HTTPURLResponse) -> String {
        response.value(forHTTPHeaderField: "Content-Type")?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased() ?? ""
    }

    private func anthropicToolsPayload(
        from tools: [AIToolDefinition],
        eagerInputStreaming: Bool
    ) -> [[String: Any]] {
        tools.map { tool in
            var payload = tool.anthropicToolPayload()
            if eagerInputStreaming {
                payload["eager_input_streaming"] = true
            }
            return payload
        }
    }

    private func shouldRetryWithoutEagerInputStreaming(_ error: Error) -> Bool {
        if let providerError = error as? AIProviderError {
            switch providerError {
            case .httpStatus(let code, let body):
                guard code == 400 else { return false }
                let lower = body.lowercased()
                return lower.contains("eager_input_streaming")
                    || lower.contains("unknown field")
                    || lower.contains("invalid_request_error")
            case .invalidResponse(let message):
                return message.lowercased().contains("eager_input_streaming")
            default:
                return false
            }
        }
        return false
    }
}
