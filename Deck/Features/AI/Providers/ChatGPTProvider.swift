// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

final class ChatGPTProvider: AIProviderProtocol, @unchecked Sendable {
    static let shared = ChatGPTProvider()

    let session: URLSession
    let apiMode: Bool
    private let requests = AIProviderRequests()

    init(session: URLSession = AIHTTPRedirectDelegate.sharedSession, apiMode: Bool = false) {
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

    func applyCodexWireRequestHeaders(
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
    var name: String { apiMode ? "OpenAI API" : "ChatGPT" }

    var currentModel: String {
        AIProviderConfiguration.fromUserDefaults().model(for: apiMode ? .openaiAPI : .chatgpt)
    }

    /// The effort chosen in settings; a model id that ends in an effort still wins.
    var configuredEffort: String? {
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
            let (data, response) = try await AIHTTPRedirectDelegate.sharedSession.data(for: request)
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
        let (data, response) = try await AIHTTPRedirectDelegate.sharedSession.data(for: request)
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

    var contextWindowSize: Int {
        AIModelLimits.window(of: providerType, model: currentModel, usual: 256_000)
    }

    var isConfigured: Bool {
        apiMode ? !(AIKeychainService.shared.getAPIKey(for: .openaiAPI) ?? "").isEmpty : AIOAuthService.shared.isLoggedIn()
    }

    func credentials() async throws -> (token: String, accountID: String) {
        if apiMode {
            guard let key = AIKeychainService.shared.getAPIKey(for: .openaiAPI)?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty else {
                throw AIProviderError.notConfigured(NSLocalizedString("未添加 API 密钥。请在 AI 设置中添加。", comment: "AI error: the account has no API key"))
            }
            return (key, "")
        }
        let token = try await AIOAuthService.shared.validAccessToken()
        guard let accountID = AIOAuthService.shared.currentAccountId()?.trimmingCharacters(in: .whitespacesAndNewlines), !accountID.isEmpty else {
            throw AIProviderError.notConfigured(NSLocalizedString("登录信息已损坏。请重新登录。", comment: "OAuth error: invalid token file"))
        }
        return (token, accountID)
    }

    func responsesURL() throws -> URL {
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

    /// Also renews the sign-in when it has expired.
    func prepare() async {
        guard (try? await credentials()) != nil else { return }
        await AIConnection.open(to: try? responsesURL(), session: session)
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
            throw AIProviderError.notConfigured(NSLocalizedString("未登录 ChatGPT。请在 AI 设置中登录。", comment: "OAuth error: ChatGPT not logged in"))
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
            let room = roomWithinAnswer(instructions: instructions, tools: tools)
            for round in 1...AIAgentLoopControl.maxToolLoopIterations {
                if Task.isCancelled { throw AIProviderError.cancelled }
                AIToolHistoryTrimmer.trim(&inputItems, toFit: room)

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
                    payload["tool_choice"] = round < AIAgentLoopControl.maxToolLoopIterations ? "auto" : "none"
                }
                let payloadData = try JSONSerialization.data(withJSONObject: payload, options: .sortedKeys)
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
                            output: execution.modelText
                        )
                    )
                }
            }

            throw AIProviderError.incomplete
        } catch {
            if error is AIProviderError || error is AIOAuthError { throw error }
            throw AIProviderError.network(error)
        }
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
            throw AIProviderError.invalidResponse("No HTTP response")
        }
        return (data, http)
    }

    func parseResponsesOutput(_ json: [String: Any]) throws -> (text: String, toolCalls: [AIToolCall]) {
        guard let output = json["output"] as? [[String: Any]] else {
            throw AIProviderError.invalidResponse("The response has no output")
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
                toolCalls.append(AIToolCall(id: id, tool: name, parameters: params, timestamp: Date(), arguments: rawArguments))

            default:
                continue
            }
        }

        let text = AIHiddenTagFilter.strip(textParts.joined(separator: "\n"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (text: text, toolCalls: toolCalls)
    }

    func parseResponsesSSE(_ data: Data) throws -> (text: String, toolCalls: [AIToolCall]) {
        guard let raw = String(data: data, encoding: .utf8) else {
            throw AIProviderError.invalidResponse("The event stream is not UTF-8 text")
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
                throw AIProviderError.invalidResponse("An event is not valid JSON")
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
    func responseOutputItems(from data: Data) -> [[String: Any]] {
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

    func normalizedContentType(from response: HTTPURLResponse) -> String {
        let raw = response.value(forHTTPHeaderField: "Content-Type") ?? ""
        return raw.lowercased()
    }
}
