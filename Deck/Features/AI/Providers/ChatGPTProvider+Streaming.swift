// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

extension ChatGPTProvider {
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
                AIToolRound.current?.written(call)
            }
        }
    }

    func requestStreamingCompletion(
        messages: [AIMessage],
        tools: [AIToolDefinition],
        continuation: AsyncThrowingStream<AIStreamEvent, Error>.Continuation,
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
        let wireSessionID = wireContext?.codexSessionID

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
                    payload["tool_choice"] = round < AIAgentLoopControl.maxToolLoopIterations ? "auto" : "none"
                }
                let payloadData = try JSONSerialization.data(withJSONObject: payload, options: .sortedKeys)

                let calls = AIToolRound()
                let parsed: (text: String, toolCalls: [AIToolCall], outputItems: [[String: Any]])
                do {
                    parsed = try await AIToolRound.$current.withValue(calls) {
                        try await streamResponsesTurnOnceWithRetry(
                            url: url,
                            payloadData: payloadData,
                            accessToken: &accessToken,
                            accountId: &accountId,
                            wireSessionID: wireSessionID,
                            continuation: continuation
                        )
                    }
                } catch {
                    calls.cancel()
                    throw error
                }

                if !parsed.text.isEmpty {
                    finalText = parsed.text
                }

                if parsed.toolCalls.isEmpty {
                    return (text: finalText, toolCalls: executedToolCalls)
                }

                continuation.yield(.toolRound)
                let executions = try await AIToolService.shared.executeBatch(parsed.toolCalls, round: calls) { execution in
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
                        throw AIProviderError.invalidResponse("Unexpected content type: \(contentType)")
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

        throw lastError ?? AIProviderError.invalidResponse("The stream failed")
    }

    private func shouldRetryStreamingError(_ error: Error) -> Bool {
        if error is AIOAuthError { return false }

        if let providerError = error as? AIProviderError {
            switch providerError {
            case .cancelled, .incomplete, .refused, .notConfigured, .invalidBaseURL:
                return false
            case .httpStatus(let code, _):
                return [408, 409, 425, 429, 500, 502, 503, 504, 520, 522, 524].contains(code)
            case .network(let inner):
                return isTransientNetworkError(inner)
            case .invalidResponse(let reason), .service(let reason):
                let lower = reason.lowercased()
                return lower.contains("not valid json")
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
            throw AIProviderError.invalidResponse("No HTTP response")
        }
        return (bytes, http)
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
                throw AIProviderError.invalidResponse("The response is larger than 8 MB")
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
            throw AIProviderError.invalidResponse("An event is not valid JSON")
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
                throw AIProviderError.invalidResponse("The response is larger than \(limit) bytes")
            }
            data.append(byte)
        }
        return data
    }

    private func collectErrorBody(from bytes: URLSession.AsyncBytes, limit: Int) async throws -> String {
        let data = try await collectBodyData(from: bytes, limit: limit)
        return AIProviderHTTP.stringBody(data)
    }

    private func decodeSSELine(from bytes: [UInt8]) -> String {
        guard !bytes.isEmpty else { return "" }
        var line = String(decoding: bytes, as: UTF8.self)
        if line.hasSuffix("\r") {
            line.removeLast()
        }
        return line
    }
}
