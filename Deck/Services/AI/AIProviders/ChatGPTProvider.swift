// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
#if os(iOS)
import UIKit
#endif

final class ChatGPTProvider: AIProviderProtocol, @unchecked Sendable {
    static let shared = ChatGPTProvider()

    private struct StreamingEmissionState {
        var emittedText: String = ""
        var sawOutputTextDelta: Bool = false
        var sawCompletionEvent: Bool = false
        var hiddenTextFilter = AIHiddenTagFilter()
        var toolCalls: [AIToolCall] = []
        var seenToolCallIDs: Set<String> = []
        var outputItems: [[String: Any]] = []

        mutating func resetParsedOutputForAttempt() {
            sawCompletionEvent = false
            toolCalls.removeAll(keepingCapacity: true)
            seenToolCallIDs.removeAll(keepingCapacity: true)
            outputItems.removeAll(keepingCapacity: true)
        }

        mutating func appendToolCalls(_ calls: [AIToolCall]) {
            for call in calls where seenToolCallIDs.insert(call.id).inserted {
                toolCalls.append(call)
            }
        }
    }

    private let session: URLSession
    private let apiMode: Bool
    private let requests = AIProviderRequests()

    init(session: URLSession = .shared, apiMode: Bool = false) {
        self.session = session
        self.apiMode = apiMode
    }

    /// Matches codex-rs `get_codex_user_agent()` shape: `{originator}/{version} (OS ver; arch) Deck`.
    private static func deckCodexUserAgent() -> String {
        let originator = DeckChatGPTWireConstants.originatorValue
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
        #if os(iOS)
        let osName = "iOS"
        let osVersion = UIDevice.current.systemVersion
        #elseif os(macOS)
        let osName = "macOS"
        let v = ProcessInfo.processInfo.operatingSystemVersion
        let osVersion = "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
        #else
        let osName = "Darwin"
        let osVersion = ProcessInfo.processInfo.operatingSystemVersionString
        #endif
        #if arch(arm64)
        let archToken = "arm64"
        #elseif arch(x86_64)
        let archToken = "x86_64"
        #else
        let archToken = "unknown"
        #endif
        return "\(originator)/\(version) (\(osName) \(osVersion); \(archToken)) Deck"
    }

    private func applyCodexWireRequestHeaders(
        request: inout URLRequest,
        accessToken: String,
        accountId: String?,
        wireSessionID: UUID?
    ) {
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        guard !apiMode else { return }
        request.setValue(DeckChatGPTWireConstants.originatorValue, forHTTPHeaderField: "originator")
        request.setValue(Self.deckCodexUserAgent(), forHTTPHeaderField: "User-Agent")
        if let accountId, !accountId.isEmpty {
            request.setValue(accountId, forHTTPHeaderField: "ChatGPT-Account-ID")
        }
        if let wireSessionID {
            let sid = wireSessionID.uuidString
            request.setValue(sid, forHTTPHeaderField: "session_id")
            request.setValue(sid, forHTTPHeaderField: "x-client-request-id")
        }
    }

    var providerType: AIProviderType { apiMode ? .openaiAPI : .chatgpt }
    var name: String { apiMode ? "OpenAI API" : "ChatGPT 订阅" }

    var currentModel: String {
        AIProviderConfiguration.fromUserDefaults().model(for: apiMode ? .openaiAPI : .chatgpt)
    }

    /// The effort chosen in settings; a model id that ends in an effort still wins.
    private var configuredEffort: String? {
        guard !apiMode else { return nil }
        let effort = AIProviderConfiguration.fromUserDefaults().chatGPTEffort
        return effort.isEmpty ? nil : effort
    }

    /// The models the signed-in ChatGPT plan offers, from the same endpoint Codex reads.
    /// Falls back to the list Codex keeps on this Mac when the endpoint can't be reached.
    static func subscriptionModels() async throws -> [AIModelInfo] {
        let cacheFile = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".codex/models_cache.json")
        let cached = try? Data(contentsOf: cacheFile)
        let clientVersion = cached
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }?["client_version"] as? String
            ?? "0.173.0"
        do {
            var components = URLComponents(string: "https://chatgpt.com/backend-api/codex/models")!
            components.queryItems = [URLQueryItem(name: "client_version", value: clientVersion)]
            let request = try await backendRequest(components.url!)
            let (data, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) {
                let models = AIModelCatalog.codexModels(data)
                if !models.isEmpty { return models }
            }
        } catch {
            if cached == nil { throw error }
        }
        return cached.map(AIModelCatalog.codexModels) ?? []
    }

    /// How much of the signed-in plan is used, from the endpoint Codex reads it from.
    static func subscriptionUsage() async throws -> AIPlanUsage? {
        let request = try await backendRequest(URL(string: "https://chatgpt.com/backend-api/wham/usage")!)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return nil }
        return AIPlanUsageReader.chatGPT(data, readAt: Date())
    }

    /// A GET to the ChatGPT backend, signed in as the plan.
    private static func backendRequest(_ url: URL) async throws -> URLRequest {
        let token = try await AIOAuthService.shared.validAccessToken()
        var request = URLRequest(url: url)
        request.timeoutInterval = 12
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue(DeckChatGPTWireConstants.originatorValue, forHTTPHeaderField: "originator")
        request.setValue(deckCodexUserAgent(), forHTTPHeaderField: "User-Agent")
        if let accountID = AIOAuthService.shared.currentAccountId(), !accountID.isEmpty {
            request.setValue(accountID, forHTTPHeaderField: "ChatGPT-Account-ID")
        }
        return request
    }

    var contextWindowSize: Int { 256_000 }

    var isConfigured: Bool {
        apiMode ? !(AIKeychainService.shared.getAPIKey(for: .openaiAPI) ?? "").isEmpty : AIOAuthService.shared.isLoggedIn()
    }

    private func credentials() async throws -> (token: String, accountID: String) {
        if apiMode {
            guard let key = AIKeychainService.shared.getAPIKey(for: .openaiAPI)?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty else {
                throw AIProviderError.notConfigured("OpenAI API Key 未配置。")
            }
            return (key, "")
        }
        let token = try await AIOAuthService.shared.validAccessToken()
        guard let accountID = AIOAuthService.shared.currentAccountId()?.trimmingCharacters(in: .whitespacesAndNewlines), !accountID.isEmpty else {
            throw AIProviderError.notConfigured("ChatGPT 账户信息缺失，请在设置里重新登录 ChatGPT。")
        }
        return (token, accountID)
    }

    private func responsesURL() throws -> URL {
        if apiMode {
            return try AIEndpoint.url(baseURL: AIProviderConfiguration.fromUserDefaults().openAIBaseURL, path: "responses")
        }
        return URL(string: "https://chatgpt.com/backend-api/codex/responses")!
    }

    func sendMessage(
        messages: [AIMessage],
        tools: [AIToolDefinition],
        stream: Bool,
        context: AIProviderCallContext?
    ) -> AsyncThrowingStream<AIStreamEvent, Error> {
        requests.stream { [self] continuation in
            do {
                let result: (text: String, toolCalls: [AIToolCall])
                if stream {
                    result = try await self.requestStreamingCompletion(
                        messages: messages,
                        tools: tools,
                        continuation: continuation,
                        wireContext: context
                    )
                } else {
                    result = try await self.requestCompletion(
                        messages: messages,
                        tools: tools,
                        wireContext: context
                    )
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
        tools: [AIToolDefinition],
        wireContext: AIProviderCallContext?
    ) async throws -> (text: String, toolCalls: [AIToolCall]) {
        guard isConfigured else {
            throw AIProviderError.notConfigured("ChatGPT 尚未登录。")
        }

        let auth = try await credentials()
        var accessToken = auth.token
        var accountId = auth.accountID
        let url = try responsesURL()

        let prepared = buildResponsesInput(from: messages)
        var inputItems = prepared.inputItems
        let instructions = prepared.instructions
        var finalText = ""
        var executedToolCalls: [AIToolCall] = []
        let selected = parseModelAndReasoning(from: currentModel)

        do {
            // Follows the codex-rs Responses API approach: function_call -> execute -> send back function_call_output
            for _ in 0..<AIAgentLoopControl.maxToolLoopIterations {
                if Task.isCancelled { throw AIProviderError.cancelled }

                var payload: [String: Any] = [
                    "model": selected.model,
                    "instructions": instructions,
                    "input": inputItems,
                    // This endpoint requires stream=true and returns an SSE event stream.
                    "stream": true,
                    "store": false,
                    "parallel_tool_calls": true
                ]
                payload["include"] = ["reasoning.encrypted_content"]
                if let effort = selected.reasoningEffort ?? configuredEffort {
                    payload["reasoning"] = ["effort": effort]
                    payload["include"] = ["reasoning.encrypted_content"]
                }
                if let sessionUUID = wireContext?.codexSessionID {
                    payload["prompt_cache_key"] = sessionUUID.uuidString
                }
                if !tools.isEmpty {
                    payload["tools"] = tools.map { responsesToolPayload(from: $0) }
                    payload["tool_choice"] = "auto"
                }
                let payloadData = try JSONSerialization.data(withJSONObject: payload, options: [])
                let wireSessionID = wireContext?.codexSessionID

                var result = try await sendCompletionRequest(
                    to: url,
                    accessToken: accessToken,
                    accountId: accountId,
                    payloadData: payloadData,
                    wireSessionID: wireSessionID
                )

                if result.response.statusCode == 401 && !apiMode {
                    _ = try await AIOAuthService.shared.forceRefreshAccessToken()
                    accessToken = try await AIOAuthService.shared.validAccessToken()
                    if let refreshedAccountID = AIOAuthService.shared.currentAccountId()?
                        .trimmingCharacters(in: .whitespacesAndNewlines),
                       !refreshedAccountID.isEmpty {
                        accountId = refreshedAccountID
                    }
                    result = try await sendCompletionRequest(
                        to: url,
                        accessToken: accessToken,
                        accountId: accountId,
                        payloadData: payloadData,
                        wireSessionID: wireSessionID
                    )
                }

                guard (200..<300).contains(result.response.statusCode) else {
                    throw AIProviderError.httpStatus(result.response.statusCode, AIProviderHTTP.stringBody(result.data))
                }

                let parsed: (text: String, toolCalls: [AIToolCall])
                if let json = try? AIProviderHTTP.decodeJSONDictionary(result.data) {
                    parsed = try parseResponsesOutput(json)
                } else {
                    parsed = try parseResponsesSSE(result.data)
                }
                if !parsed.text.isEmpty {
                    finalText = parsed.text
                }

                if parsed.toolCalls.isEmpty {
                    return (text: finalText, toolCalls: executedToolCalls)
                }

                let executions = try await AIToolService.shared.executeBatch(parsed.toolCalls)
                executedToolCalls.append(contentsOf: executions.map(\.toolCall))
                let outputItems = responseOutputItems(from: result.data)
                inputItems.append(contentsOf: outputItems)
                for (call, execution) in zip(parsed.toolCalls, executions) {
                    if Task.isCancelled { throw AIProviderError.cancelled }
                    if outputItems.isEmpty { inputItems.append(responsesFunctionCallInputItem(for: call)) }
                    inputItems.append(
                        responsesFunctionCallOutputInputItem(
                            callID: call.id,
                            output: functionCallOutputString(from: execution)
                        )
                    )
                }
            }

            throw AIProviderError.invalidResponse("工具调用循环超过上限（30 次），已中止。")
        } catch {
            if error is AIProviderError || error is AIOAuthError { throw error }
            throw AIProviderError.network(error)
        }
    }

    private func requestStreamingCompletion(
        messages: [AIMessage],
        tools: [AIToolDefinition],
        continuation: AsyncThrowingStream<AIStreamEvent, Error>.Continuation,
        wireContext: AIProviderCallContext?
    ) async throws -> (text: String, toolCalls: [AIToolCall]) {
        guard isConfigured else {
            throw AIProviderError.notConfigured("ChatGPT 尚未登录。")
        }

        let auth = try await credentials()
        var accessToken = auth.token
        var accountId = auth.accountID
        let url = try responsesURL()

        let prepared = buildResponsesInput(from: messages)
        var inputItems = prepared.inputItems
        let instructions = prepared.instructions
        var finalText = ""
        var executedToolCalls: [AIToolCall] = []
        let selected = parseModelAndReasoning(from: currentModel)
        let wireSessionID = wireContext?.codexSessionID

        do {
            // Follows the codex-rs Responses API approach: function_call -> execute -> send back function_call_output
            for _ in 0..<AIAgentLoopControl.maxToolLoopIterations {
                if Task.isCancelled { throw AIProviderError.cancelled }

                var payload: [String: Any] = [
                    "model": selected.model,
                    "instructions": instructions,
                    "input": inputItems,
                    "stream": true,
                    "store": false,
                    "parallel_tool_calls": true
                ]
                payload["include"] = ["reasoning.encrypted_content"]
                if let effort = selected.reasoningEffort ?? configuredEffort {
                    payload["reasoning"] = ["effort": effort]
                    payload["include"] = ["reasoning.encrypted_content"]
                }
                if let sessionUUID = wireSessionID {
                    payload["prompt_cache_key"] = sessionUUID.uuidString
                }
                if !tools.isEmpty {
                    payload["tools"] = tools.map { responsesToolPayload(from: $0) }
                    payload["tool_choice"] = "auto"
                }
                let payloadData = try JSONSerialization.data(withJSONObject: payload, options: [])

                let parsed = try await streamResponsesTurnOnceWithRetry(
                    url: url,
                    payloadData: payloadData,
                    accessToken: &accessToken,
                    accountId: &accountId,
                    wireSessionID: wireSessionID,
                    continuation: continuation
                )

                if !parsed.text.isEmpty {
                    finalText = parsed.text
                }

                if parsed.toolCalls.isEmpty {
                    return (text: finalText, toolCalls: executedToolCalls)
                }

                let executions = try await AIToolService.shared.executeBatch(parsed.toolCalls) { execution in
                    continuation.yield(.toolCall(execution.toolCall))
                }
                executedToolCalls.append(contentsOf: executions.map(\.toolCall))
                inputItems.append(contentsOf: parsed.outputItems)
                for (call, execution) in zip(parsed.toolCalls, executions) {
                    if Task.isCancelled { throw AIProviderError.cancelled }
                    if parsed.outputItems.isEmpty { inputItems.append(responsesFunctionCallInputItem(for: call)) }
                    inputItems.append(
                        responsesFunctionCallOutputInputItem(
                            callID: call.id,
                            output: functionCallOutputString(from: execution)
                        )
                    )
                }
            }

            throw AIProviderError.invalidResponse("工具调用循环超过上限（30 次），已中止。")
        } catch {
            if error is AIProviderError || error is AIOAuthError { throw error }
            throw AIProviderError.network(error)
        }
    }

    private func streamResponsesTurnOnceWithRetry(
        url: URL,
        payloadData: Data,
        accessToken: inout String,
        accountId: inout String,
        wireSessionID: UUID?,
        continuation: AsyncThrowingStream<AIStreamEvent, Error>.Continuation
    ) async throws -> (text: String, toolCalls: [AIToolCall], outputItems: [[String: Any]]) {
        let maxRetries = 5
        var retries = 0
        var emissionState = StreamingEmissionState()
        var lastError: Error?

        while true {
            if Task.isCancelled { throw AIProviderError.cancelled }
            var replayDropCount = emissionState.emittedText.count
            emissionState.resetParsedOutputForAttempt()

            do {
                var result = try await sendCompletionRequestStream(
                    to: url,
                    accessToken: accessToken,
                    accountId: accountId,
                    payloadData: payloadData,
                    wireSessionID: wireSessionID
                )

                if result.response.statusCode == 401 && !apiMode {
                    _ = try await AIOAuthService.shared.forceRefreshAccessToken()
                    accessToken = try await AIOAuthService.shared.validAccessToken()
                    if let refreshedAccountID = AIOAuthService.shared.currentAccountId()?
                        .trimmingCharacters(in: .whitespacesAndNewlines),
                       !refreshedAccountID.isEmpty {
                        accountId = refreshedAccountID
                    }
                    result = try await sendCompletionRequestStream(
                        to: url,
                        accessToken: accessToken,
                        accountId: accountId,
                        payloadData: payloadData,
                        wireSessionID: wireSessionID
                    )
                }

                guard (200..<300).contains(result.response.statusCode) else {
                    let body = try await collectErrorBody(from: result.bytes, limit: 1_048_576)
                    throw AIProviderError.httpStatus(result.response.statusCode, body)
                }

                let contentType = normalizedContentType(from: result.response)
                if !contentType.isEmpty && !contentType.contains("text/event-stream") {
                    let bodyData = try await collectBodyData(from: result.bytes, limit: 8_388_608)
                    let parsed: (text: String, toolCalls: [AIToolCall])
                    if let sseResult = try? parseResponsesSSE(bodyData) {
                        parsed = sseResult
                    } else if let json = try? AIProviderHTTP.decodeJSONDictionary(bodyData) {
                        parsed = try parseResponsesOutput(json)
                    } else {
                        throw AIProviderError.invalidResponse("无法解析 ChatGPT 响应（Content-Type: \(contentType)）")
                    }
                    emitFallbackTextIfNeeded(
                        parsed.text,
                        emissionState: &emissionState,
                        continuation: continuation
                    )
                    return (
                        text: parsed.text.isEmpty
                            ? emissionState.emittedText.trimmingCharacters(in: .whitespacesAndNewlines)
                            : parsed.text,
                        toolCalls: parsed.toolCalls,
                        outputItems: responseOutputItems(from: bodyData)
                    )
                }

                try await collectResponsesSSEDataAndEmitDeltas(
                    from: result.bytes,
                    continuation: continuation,
                    emissionState: &emissionState,
                    replayDropCount: &replayDropCount
                )
                let trailingVisibleText = emissionState.hiddenTextFilter.finish()
                if !trailingVisibleText.isEmpty {
                    emissionState.emittedText += trailingVisibleText
                    continuation.yield(.textDelta(trailingVisibleText))
                }

                let resolvedText = emissionState.emittedText.trimmingCharacters(in: .whitespacesAndNewlines)
                return (resolvedText, emissionState.toolCalls, emissionState.outputItems)
            } catch {
                if Task.isCancelled || error is CancellationError {
                    throw AIProviderError.cancelled
                }
                lastError = error
                guard shouldRetryStreamingError(error), retries < maxRetries else {
                    throw error
                }

                retries += 1
                let delay = streamRetryDelayNanoseconds(for: retries, error: error)
                do {
                    try await Task.sleep(nanoseconds: delay)
                } catch {
                    throw AIProviderError.cancelled
                }
            }
        }

        throw lastError ?? AIProviderError.invalidResponse("流式请求失败")
    }

    private func shouldRetryStreamingError(_ error: Error) -> Bool {
        if error is AIOAuthError { return false }

        if let providerError = error as? AIProviderError {
            switch providerError {
            case .cancelled, .notConfigured, .invalidBaseURL:
                return false
            case .httpStatus(let code, _):
                return [408, 409, 425, 429, 500, 502, 503, 504, 520, 522, 524].contains(code)
            case .network(let inner):
                return isTransientNetworkError(inner)
            case .invalidResponse(let reason):
                let lower = reason.lowercased()
                return lower.contains("sse 事件解析失败")
                    || lower.contains("stream closed before")
                    || lower.contains("response.completed")
                    || lower.contains("timed out")
            }
        }

        return isTransientNetworkError(error)
    }

    private func isTransientNetworkError(_ error: Error) -> Bool {
        guard let urlError = error as? URLError else { return false }
        return [
            .timedOut,
            .networkConnectionLost,
            .cannotConnectToHost,
            .cannotFindHost,
            .dnsLookupFailed,
            .notConnectedToInternet,
            .internationalRoamingOff,
            .dataNotAllowed
        ].contains(urlError.code)
    }

    private func streamRetryDelayNanoseconds(for retry: Int, error: Error) -> UInt64 {
        let base: Double = 0.35
        let cap: Double = 3.0
        var seconds = min(base * pow(1.8, Double(max(0, retry - 1))), cap)
        if case AIProviderError.httpStatus(let code, _) = error, code == 429 {
            seconds = max(seconds, 1.2)
        }
        return UInt64(seconds * 1_000_000_000)
    }

    private func sendCompletionRequest(
        to url: URL,
        accessToken: String,
        accountId: String?,
        payloadData: Data,
        wireSessionID: UUID?
    ) async throws -> (data: Data, response: HTTPURLResponse) {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 120
        applyCodexWireRequestHeaders(
            request: &request,
            accessToken: accessToken,
            accountId: accountId,
            wireSessionID: wireSessionID
        )
        request.httpBody = payloadData

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw AIProviderError.invalidResponse("无效的 HTTP 响应")
        }
        return (data, http)
    }

    private func sendCompletionRequestStream(
        to url: URL,
        accessToken: String,
        accountId: String?,
        payloadData: Data,
        wireSessionID: UUID?
    ) async throws -> (bytes: URLSession.AsyncBytes, response: HTTPURLResponse) {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 120
        applyCodexWireRequestHeaders(
            request: &request,
            accessToken: accessToken,
            accountId: accountId,
            wireSessionID: wireSessionID
        )
        request.httpBody = payloadData

        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw AIProviderError.invalidResponse("无效的 HTTP 响应")
        }
        return (bytes, http)
    }

    private func parseResponsesOutput(_ json: [String: Any]) throws -> (text: String, toolCalls: [AIToolCall]) {
        guard let output = json["output"] as? [[String: Any]] else {
            throw AIProviderError.invalidResponse("responses output 缺失")
        }

        var textParts: [String] = []
        var toolCalls: [AIToolCall] = []

        for item in output {
            guard let type = item["type"] as? String else { continue }
            switch type {
            case "message":
                guard let role = item["role"] as? String, role == "assistant" else { continue }
                let contentItems = item["content"] as? [[String: Any]] ?? []
                for content in contentItems {
                    guard let contentType = content["type"] as? String else { continue }
                    if contentType == "output_text" || contentType == "text",
                       let text = content["text"] as? String,
                       !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        textParts.append(text)
                    }
                }

            case "function_call":
                guard let name = item["name"] as? String else { continue }
                let id =
                    (item["call_id"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                    ?? (item["id"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                    ?? UUID().uuidString
                let rawArguments = (item["arguments"] as? String) ?? "{}"
                let params = AIToolCall.parseOpenAIArguments(rawArguments)
                toolCalls.append(AIToolCall(id: id, tool: name, parameters: params, timestamp: Date()))

            default:
                continue
            }
        }

        let text = AIHiddenTagFilter.strip(textParts.joined(separator: "\n"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (text: text, toolCalls: toolCalls)
    }

    private func parseResponsesSSE(_ data: Data) throws -> (text: String, toolCalls: [AIToolCall]) {
        guard let raw = String(data: data, encoding: .utf8) else {
            throw AIProviderError.invalidResponse("SSE 数据不是有效的 UTF-8 文本")
        }

        let normalized = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let eventBlocks = normalized.components(separatedBy: "\n\n")

        // A single accumulator uses less memory than an array of small strings, especially for long text.
        var deltaText = ""
        var messageTextParts: [String] = []
        var toolCalls: [AIToolCall] = []
        var seenToolCallIDs = Set<String>()
        var sawCompletion = false

        for block in eventBlocks {
            let trimmedBlock = block.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmedBlock.isEmpty { continue }

            var dataLines: [String] = []
            for rawLine in block.components(separatedBy: "\n") {
                let line = rawLine.trimmingCharacters(in: .whitespaces)
                if line.hasPrefix("data:") {
                    var value = String(line.dropFirst(5))
                    if value.hasPrefix(" ") {
                        value.removeFirst()
                    }
                    dataLines.append(value)
                }
            }

            if dataLines.isEmpty { continue }
            let payloadText = dataLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if payloadText.isEmpty || payloadText == "[DONE]" { continue }

            guard let payloadData = payloadText.data(using: .utf8),
                  let payload = try JSONSerialization.jsonObject(with: payloadData, options: [.fragmentsAllowed]) as? [String: Any] else {
                throw AIProviderError.invalidResponse("SSE 事件解析失败：\(String(payloadText.prefix(200)))")
            }

            guard let type = payload["type"] as? String else { continue }
            switch type {
            case "error", "response.failed", "response.incomplete":
                throw AIProviderError.invalidResponse(payloadText)
            case "response.output_text.delta":
                if let delta = payload["delta"] as? String, !delta.isEmpty {
                    deltaText.append(contentsOf: delta)
                }

            case "response.output_item.done":
                guard let item = payload["item"] as? [String: Any] else { continue }
                let parsed = try parseResponsesOutput(["output": [item]])
                if !parsed.text.isEmpty {
                    messageTextParts.append(parsed.text)
                }
                for call in parsed.toolCalls where seenToolCallIDs.insert(call.id).inserted {
                    toolCalls.append(call)
                }

            case "response.completed", "response.done":
                sawCompletion = true
                guard let response = payload["response"] as? [String: Any],
                      let output = response["output"] as? [[String: Any]] else {
                    continue
                }
                let parsed = try parseResponsesOutput(["output": output])
                if deltaText.isEmpty, !parsed.text.isEmpty {
                    messageTextParts = [parsed.text]
                }
                for call in parsed.toolCalls where seenToolCallIDs.insert(call.id).inserted {
                    toolCalls.append(call)
                }

            default:
                continue
            }
        }

        guard sawCompletion else { throw AIProviderError.invalidResponse("stream closed before response.completed") }
        let textSource = deltaText.isEmpty ? messageTextParts.joined(separator: "\n") : deltaText
        let text = AIHiddenTagFilter.strip(textSource)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (text: text, toolCalls: toolCalls)
    }

    /// Preserve reasoning (including encrypted content) and call IDs across tool turns.
    private func responseOutputItems(from data: Data) -> [[String: Any]] {
        if let json = try? AIProviderHTTP.decodeJSONDictionary(data), let output = json["output"] as? [[String: Any]] { return output }
        let raw = String(decoding: data, as: UTF8.self)
        var items: [[String: Any]] = []
        for line in raw.components(separatedBy: .newlines) where line.hasPrefix("data:") {
            let body = String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces)
            guard let json = try? AIProviderHTTP.decodeJSONDictionary(Data(body.utf8)) else { continue }
            if let response = json["response"] as? [String: Any], let output = response["output"] as? [[String: Any]] { return output }
            if json["type"] as? String == "response.output_item.done", let item = json["item"] as? [String: Any] { items.append(item) }
        }
        return items
    }

    private func collectResponsesSSEDataAndEmitDeltas(
        from bytes: URLSession.AsyncBytes,
        continuation: AsyncThrowingStream<AIStreamEvent, Error>.Continuation,
        emissionState: inout StreamingEmissionState,
        replayDropCount: inout Int
    ) async throws {
        var lineBuffer: [UInt8] = []
        lineBuffer.reserveCapacity(4096)
        var currentEventName: String?
        var dataLines: [String] = []
        var receivedByteCount = 0

        for try await byte in bytes {
            if Task.isCancelled { throw AIProviderError.cancelled }
            receivedByteCount += 1
            if receivedByteCount > 8_388_608 {
                throw AIProviderError.invalidResponse("SSE 响应体过大（超过 8MB）")
            }

            if byte == 0x0A {
                let line = decodeSSELine(from: lineBuffer)
                lineBuffer.removeAll(keepingCapacity: true)
                try consumeStreamingSSELine(
                    line,
                    currentEventName: &currentEventName,
                    dataLines: &dataLines,
                    emissionState: &emissionState,
                    replayDropCount: &replayDropCount,
                    continuation: continuation
                )
            } else {
                lineBuffer.append(byte)
            }
        }

        if !lineBuffer.isEmpty {
            let line = decodeSSELine(from: lineBuffer)
            try consumeStreamingSSELine(
                line,
                currentEventName: &currentEventName,
                dataLines: &dataLines,
                emissionState: &emissionState,
                replayDropCount: &replayDropCount,
                continuation: continuation
            )
        }

        try flushStreamingSSEEvent(
            currentEventName: &currentEventName,
            dataLines: &dataLines,
            emissionState: &emissionState,
            replayDropCount: &replayDropCount,
            continuation: continuation
        )
        guard emissionState.sawCompletionEvent else {
            throw AIProviderError.invalidResponse("stream closed before response.completed")
        }
    }

    private func consumeStreamingSSELine(
        _ line: String,
        currentEventName: inout String?,
        dataLines: inout [String],
        emissionState: inout StreamingEmissionState,
        replayDropCount: inout Int,
        continuation: AsyncThrowingStream<AIStreamEvent, Error>.Continuation
    ) throws {
        if line.isEmpty {
            try flushStreamingSSEEvent(
                currentEventName: &currentEventName,
                dataLines: &dataLines,
                emissionState: &emissionState,
                replayDropCount: &replayDropCount,
                continuation: continuation
            )
            return
        }

        if line.hasPrefix(":") { return }
        if line.hasPrefix("event:") {
            if !dataLines.isEmpty {
                try flushStreamingSSEEvent(
                    currentEventName: &currentEventName,
                    dataLines: &dataLines,
                    emissionState: &emissionState,
                    replayDropCount: &replayDropCount,
                    continuation: continuation
                )
            }
            currentEventName = String(line.dropFirst(6)).trimmingCharacters(in: .whitespaces)
            return
        }
        guard line.hasPrefix("data:") else { return }

        var value = String(line.dropFirst(5))
        if value.hasPrefix(" ") {
            value.removeFirst()
        }
        dataLines.append(value)
    }

    private func flushStreamingSSEEvent(
        currentEventName: inout String?,
        dataLines: inout [String],
        emissionState: inout StreamingEmissionState,
        replayDropCount: inout Int,
        continuation: AsyncThrowingStream<AIStreamEvent, Error>.Continuation
    ) throws {
        defer {
            dataLines.removeAll(keepingCapacity: true)
            currentEventName = nil
        }

        guard !dataLines.isEmpty else { return }
        let payloadText = dataLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        if payloadText.isEmpty || payloadText == "[DONE]" { return }

        guard let payloadData = payloadText.data(using: .utf8),
              let payload = try JSONSerialization.jsonObject(with: payloadData, options: [.fragmentsAllowed]) as? [String: Any] else {
            throw AIProviderError.invalidResponse("SSE 事件解析失败：\(String(payloadText.prefix(200)))")
        }

        let type = (payload["type"] as? String) ?? currentEventName ?? ""
        switch type {
        case "error", "response.failed", "response.incomplete":
            throw AIProviderError.invalidResponse(payloadText)
        case "response.output_text.delta":
            if let delta = payload["delta"] as? String, !delta.isEmpty {
                emitStreamingDelta(
                    delta,
                    emissionState: &emissionState,
                    replayDropCount: &replayDropCount,
                    continuation: continuation
                )
            }

        case "response.output_item.added":
            guard !emissionState.sawOutputTextDelta else { return }
            guard let item = payload["item"] as? [String: Any] else { return }
            let parsed = try parseResponsesOutput(["output": [item]])
            emitFallbackTextIfNeeded(parsed.text, emissionState: &emissionState, continuation: continuation)

        case "response.output_item.done":
            guard let item = payload["item"] as? [String: Any] else { return }
            emissionState.outputItems.append(item)
            let parsed = try parseResponsesOutput(["output": [item]])
            emissionState.appendToolCalls(parsed.toolCalls)
            guard !emissionState.sawOutputTextDelta else { return }
            emitFallbackTextIfNeeded(parsed.text, emissionState: &emissionState, continuation: continuation)

        case "response.completed", "response.done":
            emissionState.sawCompletionEvent = true
            guard let response = payload["response"] as? [String: Any],
                  let output = response["output"] as? [[String: Any]] else { return }
            emissionState.outputItems = output
            let parsed = try parseResponsesOutput(["output": output])
            emissionState.appendToolCalls(parsed.toolCalls)
            guard !emissionState.sawOutputTextDelta else { return }
            emitFallbackTextIfNeeded(parsed.text, emissionState: &emissionState, continuation: continuation)

        case "response.content_part.added":
            guard !emissionState.sawOutputTextDelta else { return }
            guard let part = payload["part"] as? [String: Any],
                  let partType = part["type"] as? String,
                  (partType == "output_text" || partType == "text"),
                  let text = part["text"] as? String,
                  !text.isEmpty else { return }
            emitStreamingDelta(
                text,
                emissionState: &emissionState,
                replayDropCount: &replayDropCount,
                continuation: continuation
            )

        default:
            return
        }
    }

    private func emitStreamingDelta(
        _ delta: String,
        emissionState: inout StreamingEmissionState,
        replayDropCount: inout Int,
        continuation: AsyncThrowingStream<AIStreamEvent, Error>.Continuation
    ) {
        guard !delta.isEmpty else { return }

        var candidate = delta
        if replayDropCount > 0 {
            let count = candidate.count
            if count <= replayDropCount {
                replayDropCount -= count
                return
            }

            let start = candidate.index(candidate.startIndex, offsetBy: replayDropCount)
            candidate = String(candidate[start...])
            replayDropCount = 0
        }

        guard !candidate.isEmpty else { return }
        let visible = emissionState.hiddenTextFilter.consume(candidate)
        guard !visible.isEmpty else { return }
        emissionState.sawOutputTextDelta = true
        emissionState.emittedText += visible
        continuation.yield(.textDelta(visible))
    }

    private func emitFallbackTextIfNeeded(
        _ text: String,
        emissionState: inout StreamingEmissionState,
        continuation: AsyncThrowingStream<AIStreamEvent, Error>.Continuation
    ) {
        let candidate = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !candidate.isEmpty else { return }

        let emitted = emissionState.emittedText
        if emitted.isEmpty {
            emissionState.emittedText = candidate
            continuation.yield(.textDelta(candidate))
            return
        }

        if candidate.hasPrefix(emitted) {
            let start = candidate.index(candidate.startIndex, offsetBy: emitted.count)
            let delta = String(candidate[start...])
            if !delta.isEmpty {
                emissionState.emittedText = candidate
                continuation.yield(.textDelta(delta))
            }
        }
    }

    private func collectBodyData(from bytes: URLSession.AsyncBytes, limit: Int) async throws -> Data {
        var data = Data()
        data.reserveCapacity(min(limit, 16 * 1024))
        for try await byte in bytes {
            if Task.isCancelled { throw AIProviderError.cancelled }
            if data.count >= limit {
                throw AIProviderError.invalidResponse("响应体过大（超过 \(limit) 字节）")
            }
            data.append(byte)
        }
        return data
    }

    private func collectErrorBody(from bytes: URLSession.AsyncBytes, limit: Int) async throws -> String {
        let data = try await collectBodyData(from: bytes, limit: limit)
        return AIProviderHTTP.stringBody(data)
    }

    private func normalizedContentType(from response: HTTPURLResponse) -> String {
        let raw = response.value(forHTTPHeaderField: "Content-Type") ?? ""
        return raw.lowercased()
    }

    private func decodeSSELine(from bytes: [UInt8]) -> String {
        guard !bytes.isEmpty else { return "" }
        var line = String(decoding: bytes, as: UTF8.self)
        if line.hasSuffix("\r") {
            line.removeLast()
        }
        return line
    }

    func buildResponsesInput(from messages: [AIMessage]) -> (instructions: String, inputItems: [[String: Any]]) {
        var instructionParts: [String] = []
        var inputItems: [[String: Any]] = []

        for (index, message) in messages.enumerated() {
            switch message.role {
            case .system:
                let text = message.content.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty {
                    instructionParts.append(text)
                }

            case .user:
                let text = responseText(for: message)
                if text.isEmpty { continue }
                inputItems.append([
                    "type": "message",
                    "role": "user",
                    "content": [
                        ["type": "input_text", "text": text]
                    ]
                ])

            case .assistant:
                let toolCalls = message.content.toolCalls ?? []
                let explicitToolOutputIDs = followingToolOutputIDs(
                    in: messages,
                    startIndex: index + 1
                )
                for call in toolCalls {
                    inputItems.append(responsesFunctionCallInputItem(for: call))

                    let callID = call.id.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !callID.isEmpty,
                          !explicitToolOutputIDs.contains(callID),
                          let output = functionCallOutputString(from: call),
                          !output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                        continue
                    }
                    inputItems.append(
                        responsesFunctionCallOutputInputItem(callID: callID, output: output)
                    )
                }

                let text = responseText(for: message)
                if !text.isEmpty {
                    inputItems.append([
                        "type": "message",
                        "role": "assistant",
                        "content": [
                            ["type": "output_text", "text": text]
                        ]
                    ])
                }

            case .tool:
                let callID = message.content.toolCallId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let output = message.content.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !callID.isEmpty, !output.isEmpty else { continue }
                inputItems.append(
                    responsesFunctionCallOutputInputItem(callID: callID, output: output)
                )
            }
        }

        return (instructions: instructionParts.joined(separator: "\n\n"), inputItems: inputItems)
    }

    private func responseText(for message: AIMessage) -> String {
        let payload = message.openAIMessagePayload()
        let text = (payload["content"] as? String) ?? ""
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func followingToolOutputIDs(in messages: [AIMessage], startIndex: Int) -> Set<String> {
        guard startIndex < messages.count else { return [] }
        var ids = Set<String>()
        var cursor = startIndex

        while cursor < messages.count, messages[cursor].role == .tool {
            let callID = messages[cursor].content.toolCallId?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !callID.isEmpty {
                ids.insert(callID)
            }
            cursor += 1
        }

        return ids
    }

    private func responsesToolPayload(from tool: AIToolDefinition) -> [String: Any] {
        var properties: [String: Any] = [:]
        for (key, value) in tool.parameters {
            var property: [String: Any] = [
                "type": value.type,
                "description": value.description
            ]
            if let enumValues = value.enumValues, !enumValues.isEmpty {
                property["enum"] = enumValues
            }
            if let defaultValue = value.defaultValue {
                property["default"] = defaultValue.foundationObject
            }
            if let items = value.items {
                property["items"] = items.schemaObject()
            }
            properties[key] = property
        }

        return [
            "type": "function",
            "name": tool.name,
            "description": tool.description,
            "strict": false,
            "parameters": [
                "type": "object",
                "properties": properties,
                "required": tool.required,
                "additionalProperties": false
            ]
        ]
    }

    private func responsesFunctionCallInputItem(for toolCall: AIToolCall) -> [String: Any] {
        [
            "type": "function_call",
            "call_id": toolCall.id,
            "name": toolCall.tool,
            "arguments": toolCallArgumentsString(toolCall.parameters)
        ]
    }

    private func responsesFunctionCallOutputInputItem(callID: String, output: String) -> [String: Any] {
        [
            "type": "function_call_output",
            "call_id": callID,
            "output": output
        ]
    }

    private func toolCallArgumentsString(_ parameters: [String: AIJSONValue]) -> String {
        let object = parameters.mapValues { $0.foundationObject }
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object, options: []),
              let text = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return text
    }

    private func functionCallOutputString(from toolCall: AIToolCall) -> String? {
        guard let result = toolCall.result else { return nil }

        switch result {
        case .string(let text):
            return text
        case .number(let value):
            return String(value)
        case .bool(let value):
            return value ? "true" : "false"
        case .null:
            return "null"
        case .object, .array:
            let value = result.foundationObject
            guard JSONSerialization.isValidJSONObject(value),
                  let data = try? JSONSerialization.data(withJSONObject: value, options: []),
                  let text = String(data: data, encoding: .utf8) else {
                return nil
            }
            return text
        }
    }

    private func functionCallOutputString(from execution: AIToolExecutionResult) -> String {
        guard let result = execution.toolCall.result else {
            return execution.outputText
        }

        switch result {
        case .string(let text):
            return text
        case .number(let value):
            return String(value)
        case .bool(let value):
            return value ? "true" : "false"
        case .null:
            return "null"
        case .object, .array:
            let value = result.foundationObject
            guard JSONSerialization.isValidJSONObject(value),
                  let data = try? JSONSerialization.data(withJSONObject: value, options: []),
                  let text = String(data: data, encoding: .utf8) else {
                return execution.outputText
            }
            return text
        }
    }

    private func parseModelAndReasoning(from rawModel: String) -> (model: String, reasoningEffort: String?) {
        let normalized = rawModel.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else {
            return (AIProviderType.chatgpt.defaultModel, nil)
        }

        let lower = normalized.lowercased()
        let mapping: [(suffix: String, effort: String)] = [
            ("-max", "max"),
            ("-x-high", "xhigh"),
            ("-xhigh", "xhigh"),
            ("-extra-high", "xhigh"),
            ("-extrahigh", "xhigh"),
            ("-high", "high"),
            ("-medium", "medium"),
            ("-low", "low"),
            ("-minimal", "minimal"),
            ("-none", "none")
        ]

        for item in mapping {
            if lower.hasSuffix(item.suffix) {
                let cut = normalized.index(normalized.endIndex, offsetBy: -item.suffix.count)
                let base = String(normalized[..<cut]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !base.isEmpty {
                    return (base, item.effort)
                }
            }
        }

        return (normalized, nil)
    }
}
