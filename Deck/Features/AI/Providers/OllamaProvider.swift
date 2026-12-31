// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

final class OllamaProvider: AIProviderProtocol, @unchecked Sendable {
    static let shared = OllamaProvider()

    private nonisolated struct StreamOnceResult {
        var text: String
        var thinking: String
        var rawToolCalls: [[String: Any]]
    }

    private let session: URLSession
    private let requests = AIProviderRequests()

    init(session: URLSession = AIHTTPRedirectDelegate.sharedSession) {
        self.session = session
    }

    var providerType: AIProviderType { .ollama }
    var name: String { "Ollama" }

    var currentModel: String {
        AIProviderConfiguration.fromUserDefaults().model(for: .ollama)
    }

    /// What the model is loaded with: Ollama takes a few thousand tokens unless it is told otherwise and
    /// silently drops the beginning of anything longer. Larger windows take memory the Mac may not have.
    var contextWindowSize: Int {
        contextWindow(for: currentModel)
    }

    private func contextWindow(for model: String) -> Int {
        min(AIModelLimits.window(of: .ollama, model: model, usual: 16_384), 32_768)
    }

    var isConfigured: Bool {
        (try? destination()) != nil
    }

    private func destination() throws -> (url: URL, model: String) {
        let config = AIProviderConfiguration.fromUserDefaults()
        let model = config.model(for: .ollama).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty else {
            throw AIProviderError.notConfigured(NSLocalizedString("未选择模型。请在 AI 设置中选择模型。", comment: "AI error: no model is chosen"))
        }
        return (try AIEndpoint.url(baseURL: config.ollamaBaseURL, path: "api/chat", ollama: true), model)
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
                let result = try await self.runAgentLoop(
                    messages: messages,
                    tools: tools,
                    streamToUI: stream,
                    continuation: continuation
                )

                if !stream {
                    await AIProviderHTTP.emitText(result.text, stream: false, continuation: continuation)
                }

                let done = AIMessage.assistant(
                    text: result.text,
                    format: .markdown,
                    toolCalls: result.toolCalls.isEmpty ? nil : result.toolCalls
                )
                continuation.yield(.done(done))
                continuation.finish()
            } catch {
                if Task.isCancelled || error is CancellationError {
                    continuation.finish(throwing: AIProviderError.cancelled)
                } else {
                    continuation.yield(.error(error))
                    continuation.finish(throwing: error)
                }
            }
        }
    }

    /// Has Ollama load the model, which can take longer than the answer. It loads it once more when the
    /// size of the context is another one, so that is the same as in a request.
    func prepare() async {
        guard let (url, model) = try? destination(),
              var request = try? chatRequest(to: url, model: model, messages: [], tools: []) else { return }
        request.timeoutInterval = 60
        _ = try? await session.data(for: request)
    }

    func cancelCurrentRequest() {
        requests.cancelCurrent()
    }

    func checkConnection() async -> Bool {
        let config = AIProviderConfiguration.fromUserDefaults()
        let model = config.model(for: .ollama)
        do {
            let models = try await AIModelDiscovery(session: session).models(provider: .ollama, baseURL: config.ollamaBaseURL, apiKey: AIKeychainService.shared.getAPIKey(for: .ollama) ?? "")
            return models.contains(model) || models.contains(model + ":latest")
        } catch {
            return false
        }
    }

    private func requestCompletion(
        messages: [AIMessage],
        tools: [AIToolDefinition]
    ) async throws -> (text: String, toolCalls: [AIToolCall]) {
        try await runAgentLoop(
            messages: messages,
            tools: tools,
            streamToUI: false,
            continuation: nil
        )
    }

    private func runAgentLoop(
        messages: [AIMessage],
        tools: [AIToolDefinition],
        streamToUI: Bool,
        continuation: AsyncThrowingStream<AIStreamEvent, Error>.Continuation?
    ) async throws -> (text: String, toolCalls: [AIToolCall]) {
        let (url, model) = try destination()
        var messagesPayload = ollamaMessagePayloads(from: messages)
        var accumulatedText = ""
        var executedToolCalls: [AIToolCall] = []

        do {
            let room = roomWithinAnswer(instructions: "", tools: tools)
            for round in 1...AIAgentLoopControl.maxToolLoopIterations {
                if Task.isCancelled { throw AIProviderError.cancelled }
                AIToolHistoryTrimmer.trim(&messagesPayload, toFit: room)

                let once = try await streamChatOnce(
                    url: url,
                    model: model,
                    messagesPayload: messagesPayload,
                    tools: round < AIAgentLoopControl.maxToolLoopIterations ? tools : [],
                    streamToUI: streamToUI,
                    continuation: continuation
                )
                if accumulatedText.isEmpty {
                    accumulatedText = once.text
                } else {
                    accumulatedText.append(contentsOf: once.text)
                }

                let parsedToolCalls = parseToolCalls(once.rawToolCalls)
                if parsedToolCalls.isEmpty {
                    return (accumulatedText.trimmingCharacters(in: .whitespacesAndNewlines), executedToolCalls)
                }

                if let assistantMessagePayload = buildAssistantMessagePayload(
                    text: once.text,
                    thinking: AIHiddenTagFilter.strip(once.thinking),
                    rawToolCalls: once.rawToolCalls
                ) {
                    messagesPayload.append(assistantMessagePayload)
                }

                continuation?.yield(.toolRound)
                let executions = try await AIToolService.shared.executeBatch(parsedToolCalls) { execution in
                    continuation?.yield(.toolCall(execution.toolCall))
                }
                executedToolCalls.append(contentsOf: executions.map(\.toolCall))

                for (call, execution) in zip(parsedToolCalls, executions) {
                    if Task.isCancelled { throw AIProviderError.cancelled }

                    messagesPayload.append([
                        "role": "tool",
                        "tool_name": call.tool,
                        "content": execution.modelText
                    ])
                }
            }

            throw AIProviderError.incomplete
        } catch {
            if error is AIProviderError { throw error }
            if error is CancellationError { throw AIProviderError.cancelled }
            throw AIProviderError.network(error)
        }
    }

    private func chatRequest(to url: URL, model: String, messages: [[String: Any]], tools: [AIToolDefinition]) throws -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 120
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/x-ndjson", forHTTPHeaderField: "Accept")
        if let key = AIKeychainService.shared.getAPIKey(for: .ollama), !key.isEmpty {
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }

        var payload: [String: Any] = [
            "model": model,
            "messages": messages,
            "stream": true,
            "options": ["num_ctx": contextWindow(for: model)]
        ]
        if !tools.isEmpty {
            payload["tools"] = tools.map { $0.openAIToolPayload() }
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: payload, options: .sortedKeys)
        return request
    }

    private func streamChatOnce(
        url: URL,
        model: String,
        messagesPayload: [[String: Any]],
        tools: [AIToolDefinition],
        streamToUI: Bool,
        continuation: AsyncThrowingStream<AIStreamEvent, Error>.Continuation?
    ) async throws -> StreamOnceResult {
        let request = try chatRequest(to: url, model: model, messages: messagesPayload, tools: tools)

        return try await receiveChatResponse(
            request: request,
            session: session,
            streamToUI: streamToUI,
            continuation: continuation
        )
    }

    @concurrent
    private nonisolated func receiveChatResponse(
        request: URLRequest,
        session: URLSession,
        streamToUI: Bool,
        continuation: AsyncThrowingStream<AIStreamEvent, Error>.Continuation?
    ) async throws -> sending StreamOnceResult {
        do {
            let (bytes, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw AIProviderError.invalidResponse("No HTTP response")
            }
            guard (200..<300).contains(http.statusCode) else {
                let errorBody = try await collectErrorBody(from: bytes, limit: 8_192)
                throw AIProviderError.httpStatus(http.statusCode, errorBody)
            }

            var lineBuffer: [UInt8] = []
            var assistantText = ""
            var assistantThinking = ""
            var rawToolCalls: [[String: Any]] = []
            var toolArgumentFragmentBuffers: [Int: String] = [:]
            var hiddenTextFilter = AIHiddenTagFilter()

            for try await byte in bytes {
                if Task.isCancelled { throw AIProviderError.cancelled }

                if byte == 0x0A {
                    let line = decodeLine(from: lineBuffer)
                    lineBuffer.removeAll(keepingCapacity: true)
                    let isDone = try consumeNDJSONLine(
                        line,
                        isFinalLine: false,
                        streamToUI: streamToUI,
                        continuation: continuation,
                        assistantText: &assistantText,
                        assistantThinking: &assistantThinking,
                        hiddenTextFilter: &hiddenTextFilter,
                        rawToolCalls: &rawToolCalls,
                        toolArgumentFragmentBuffers: &toolArgumentFragmentBuffers
                    )
                    if isDone { break }
                } else {
                    lineBuffer.append(byte)
                }
            }

            if !lineBuffer.isEmpty {
                let line = decodeLine(from: lineBuffer)
                _ = try consumeNDJSONLine(
                    line,
                    isFinalLine: true,
                    streamToUI: streamToUI,
                    continuation: continuation,
                    assistantText: &assistantText,
                    assistantThinking: &assistantThinking,
                    hiddenTextFilter: &hiddenTextFilter,
                    rawToolCalls: &rawToolCalls,
                    toolArgumentFragmentBuffers: &toolArgumentFragmentBuffers
                )
            }
            let trailingVisibleText = hiddenTextFilter.finish()
            if !trailingVisibleText.isEmpty {
                assistantText.append(contentsOf: trailingVisibleText)
                if streamToUI {
                    continuation?.yield(.textDelta(trailingVisibleText))
                }
            }
            applyPendingArgumentFragments(
                to: &rawToolCalls,
                buffers: toolArgumentFragmentBuffers
            )

            return StreamOnceResult(
                text: assistantText,
                thinking: assistantThinking,
                rawToolCalls: rawToolCalls
            )
        } catch {
            if error is AIProviderError { throw error }
            if error is CancellationError { throw AIProviderError.cancelled }
            throw AIProviderError.network(error)
        }
    }

    private nonisolated func consumeNDJSONLine(
        _ line: String,
        isFinalLine: Bool,
        streamToUI: Bool,
        continuation: AsyncThrowingStream<AIStreamEvent, Error>.Continuation?,
        assistantText: inout String,
        assistantThinking: inout String,
        hiddenTextFilter: inout AIHiddenTagFilter,
        rawToolCalls: inout [[String: Any]],
        toolArgumentFragmentBuffers: inout [Int: String]
    ) throws -> Bool {
        let payloadText = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !payloadText.isEmpty else { return false }

        guard let payloadData = payloadText.data(using: .utf8),
              let payload = try? JSONSerialization.jsonObject(
                  with: payloadData,
                  options: [.fragmentsAllowed]
              ) as? [String: Any] else {
            if isFinalLine {
                throw AIProviderError.invalidResponse("The stream ended within a line")
            }
            throw AIProviderError.invalidResponse("A line is not valid JSON")
        }

        if let errorMessage = ollamaErrorMessage(from: payload) {
            throw AIProviderError.service(errorMessage)
        }

        let message = payload["message"] as? [String: Any]
        let delta = (message?["content"] as? String) ?? ""
        if !delta.isEmpty {
            let visible = hiddenTextFilter.consume(delta)
            if !visible.isEmpty {
                assistantText.append(contentsOf: visible)
                if streamToUI {
                    continuation?.yield(.textDelta(visible))
                }
            }
        }
        if let thinkingDelta = message?["thinking"] as? String, !thinkingDelta.isEmpty {
            assistantThinking.append(contentsOf: thinkingDelta)
        }

        if let toolCalls = message?["tool_calls"] as? [[String: Any]], !toolCalls.isEmpty {
            mergeToolCalls(
                toolCalls,
                into: &rawToolCalls,
                toolArgumentFragmentBuffers: &toolArgumentFragmentBuffers
            )
        } else if let toolCalls = payload["tool_calls"] as? [[String: Any]], !toolCalls.isEmpty {
            mergeToolCalls(
                toolCalls,
                into: &rawToolCalls,
                toolArgumentFragmentBuffers: &toolArgumentFragmentBuffers
            )
        }

        if let done = payload["done"] as? Bool {
            return done
        }
        return false
    }

    private func parseToolCalls(_ rawCalls: [[String: Any]]) -> [AIToolCall] {
        rawCalls.compactMap { raw in
            let id = toolCallID(raw) ?? UUID().uuidString
            if let function = raw["function"] as? [String: Any],
               let name = normalizedNonEmptyString(from: function["name"]) {
                var params: [String: AIJSONValue] = [:]
                if let rawArgString = function["arguments"] as? String {
                    params = AIToolCall.parseOpenAIArguments(rawArgString)
                } else if let rawArgObject = function["arguments"] as? [String: Any] {
                    params = rawArgObject.mapValues { AIJSONValue.from(any: $0) }
                } else if let rawArgString = raw["arguments"] as? String {
                    params = AIToolCall.parseOpenAIArguments(rawArgString)
                } else if let rawArgObject = raw["arguments"] as? [String: Any] {
                    params = rawArgObject.mapValues { AIJSONValue.from(any: $0) }
                }
                return AIToolCall(id: id, tool: name, parameters: params, timestamp: Date())
            }

            if let name = normalizedNonEmptyString(from: raw["name"]) {
                let params: [String: AIJSONValue]
                if let rawArgObject = raw["arguments"] as? [String: Any] {
                    params = rawArgObject.mapValues { AIJSONValue.from(any: $0) }
                } else if let rawArgString = raw["arguments"] as? String {
                    params = AIToolCall.parseOpenAIArguments(rawArgString)
                } else if let rawInput = raw["input"] as? [String: Any] {
                    params = rawInput.mapValues { AIJSONValue.from(any: $0) }
                } else {
                    params = [:]
                }
                return AIToolCall(id: id, tool: name, parameters: params, timestamp: Date())
            }
            return nil
        }
    }

    private func buildAssistantMessagePayload(
        text: String,
        thinking: String,
        rawToolCalls: [[String: Any]]
    ) -> [String: Any]? {
        let hasText = !text.isEmpty
        let hasThinking = !thinking.isEmpty
        let hasToolCalls = !rawToolCalls.isEmpty
        guard hasText || hasThinking || hasToolCalls else { return nil }

        var payload: [String: Any] = [
            "role": "assistant",
            "content": text
        ]
        if hasThinking {
            payload["thinking"] = thinking
        }
        if hasToolCalls {
            payload["tool_calls"] = rawToolCalls
        }
        return payload
    }

    private nonisolated func mergeToolCalls(
        _ incoming: [[String: Any]],
        into allCalls: inout [[String: Any]],
        toolArgumentFragmentBuffers: inout [Int: String]
    ) {
        for call in incoming {
            guard let key = toolCallKey(call),
                  let index = allCalls.firstIndex(where: { toolCallKey($0) == key }) else {
                allCalls.append(call)
                continue
            }
            allCalls[index] = mergeToolCall(
                existing: allCalls[index], incoming: call, argumentFragmentBuffer: &toolArgumentFragmentBuffers[index]
            )
        }
    }

    /// An index joins fragments in one response. Only the provider's ID identifies a call beyond it.
    private nonisolated enum ToolCallKey: Equatable {
        case id(String)
        case index(Int)
    }

    private nonisolated func toolCallID(_ call: [String: Any]) -> String? {
        let function = call["function"] as? [String: Any]
        return normalizedNonEmptyString(from: call["id"])
            ?? normalizedNonEmptyString(from: call["call_id"])
            ?? normalizedNonEmptyString(from: function?["id"])
    }

    private nonisolated func toolCallKey(_ call: [String: Any]) -> ToolCallKey? {
        if let id = toolCallID(call) { return .id(id) }
        let function = call["function"] as? [String: Any]
        return (intValue(any: function?["index"]) ?? intValue(any: call["index"])).map(ToolCallKey.index)
    }

    private nonisolated func mergeToolCall(
        existing: [String: Any],
        incoming: [String: Any],
        argumentFragmentBuffer: inout String?
    ) -> [String: Any] {
        var merged = existing
        for (key, value) in incoming {
            if key == "function",
               let incomingFunction = value as? [String: Any] {
                let existingFunction = merged["function"] as? [String: Any] ?? [:]
                merged["function"] = mergeToolFunction(
                    existing: existingFunction,
                    incoming: incomingFunction,
                    argumentFragmentBuffer: &argumentFragmentBuffer
                )
                continue
            }
            merged[key] = value
        }
        return merged
    }

    private nonisolated func mergeToolFunction(
        existing: [String: Any],
        incoming: [String: Any],
        argumentFragmentBuffer: inout String?
    ) -> [String: Any] {
        var merged = existing
        for (key, value) in incoming {
            if key == "arguments" {
                if let newString = value as? String {
                    if let oldString = merged["arguments"] as? String {
                        merged["arguments"] = oldString + newString
                    } else if let oldObject = merged["arguments"] as? [String: Any] {
                        let combined = (argumentFragmentBuffer ?? "") + newString
                        if let parsed = parseJSONObject(combined) {
                            merged["arguments"] = oldObject.merging(parsed) { _, new in new }
                            argumentFragmentBuffer = nil
                        } else if oldObject.isEmpty {
                            merged["arguments"] = combined
                            argumentFragmentBuffer = nil
                        } else {
                            argumentFragmentBuffer = combined
                        }
                    } else if merged["arguments"] == nil {
                        let combined = (argumentFragmentBuffer ?? "") + newString
                        merged["arguments"] = combined
                        argumentFragmentBuffer = nil
                    }
                    continue
                }
                if let newObject = value as? [String: Any] {
                    if let oldObject = merged["arguments"] as? [String: Any] {
                        merged["arguments"] = oldObject.merging(newObject) { _, new in new }
                    } else if let oldString = merged["arguments"] as? String,
                              let parsed = parseJSONObject(oldString) {
                        merged["arguments"] = parsed.merging(newObject) { _, new in new }
                    } else {
                        merged["arguments"] = newObject
                    }
                    argumentFragmentBuffer = nil
                    continue
                }
            }
            merged[key] = value
        }
        return merged
    }

    private nonisolated func parseJSONObject(_ raw: String) -> [String: Any]? {
        guard let data = raw.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else {
            return nil
        }
        return object as? [String: Any]
    }

    private nonisolated func applyPendingArgumentFragments(
        to rawToolCalls: inout [[String: Any]],
        buffers: [Int: String]
    ) {
        for (index, fragmentRaw) in buffers {
            guard index >= 0, index < rawToolCalls.count else { continue }
            let fragment = fragmentRaw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !fragment.isEmpty else { continue }

            guard var function = rawToolCalls[index]["function"] as? [String: Any] else { continue }

            if let arguments = function["arguments"] as? [String: Any] {
                if let patch = parseJSONObject(fragment) {
                    function["arguments"] = arguments.merging(patch) { _, new in new }
                } else {
                    var merged = arguments
                    merged["_raw_arguments_fragment"] = fragment
                    function["arguments"] = merged
                }
            } else if let arguments = function["arguments"] as? String {
                function["arguments"] = arguments + fragment
            } else {
                function["arguments"] = fragment
            }

            rawToolCalls[index]["function"] = function
        }
    }

    private func ollamaMessagePayloads(from aiMessages: [AIMessage]) -> [[String: Any]] {
        let toolNameByID = toolNameMap(from: aiMessages)

        return AIMessage.joined(aiMessages).map { message in
            switch message.role {
            case .user where !message.seenPictures.isEmpty:
                return ["role": "user", "content": message.serializedTextForProvider(), "images": message.seenPictures.map(\.base64)]
            case .system, .user, .assistant:
                return message.openAIMessagePayload()
            case .tool:
                var payload: [String: Any] = [
                    "role": "tool",
                    "content": message.content.text
                ]
                if let toolCallID = message.content.toolCallId,
                   let toolName = toolNameByID[toolCallID],
                   !toolName.isEmpty {
                    payload["tool_name"] = toolName
                }
                return payload
            }
        }
    }

    private func toolNameMap(from aiMessages: [AIMessage]) -> [String: String] {
        var map: [String: String] = [:]
        for message in aiMessages where message.role == .assistant {
            let toolCalls = message.content.toolCalls ?? []
            for call in toolCalls {
                let id = call.id.trimmingCharacters(in: .whitespacesAndNewlines)
                if !id.isEmpty {
                    map[id] = call.tool
                }
            }
        }
        return map
    }

    private nonisolated func normalizedNonEmptyString(from value: Any?) -> String? {
        guard let text = value as? String else { return nil }
        let normalized = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return normalized.isEmpty ? nil : normalized
    }

    private nonisolated func intValue(any: Any?) -> Int? {
        if let value = any as? Int { return value }
        if let value = any as? NSNumber { return value.intValue }
        if let value = any as? String { return Int(value) }
        return nil
    }

    private nonisolated func ollamaErrorMessage(from payload: [String: Any]) -> String? {
        if let text = normalizedNonEmptyString(from: payload["error"]) {
            return text
        }
        if let errorObject = payload["error"] as? [String: Any] {
            if let message = normalizedNonEmptyString(from: errorObject["message"]) {
                return message
            }
            if let text = normalizedNonEmptyString(from: errorObject["error"]) {
                return text
            }
        }
        return nil
    }

    private nonisolated func collectBodyData(from bytes: URLSession.AsyncBytes, limit: Int) async throws -> Data {
        var data = Data()
        data.reserveCapacity(min(limit, 4096))

        for try await byte in bytes {
            if data.count >= limit { break }
            data.append(byte)
        }

        return data
    }

    private nonisolated func collectErrorBody(from bytes: URLSession.AsyncBytes, limit: Int) async throws -> String {
        let data = try await collectBodyData(from: bytes, limit: limit)
        return AIProviderHTTP.stringBody(data)
    }

    private nonisolated func decodeLine(from bytes: [UInt8]) -> String {
        var line = String(decoding: bytes, as: UTF8.self)
        if line.hasSuffix("\r") {
            line.removeLast()
        }
        return line
    }
}
