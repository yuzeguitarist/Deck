import Foundation

enum TestFailure: Error { case failed(String) }

@main
struct AIProviderRegressionTests {
    static var checks = 0
    static func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        guard condition() else { throw TestFailure.failed(message) }
        checks += 1
    }

    static func jsonBody(_ request: URLRequest) throws -> [String: Any] {
        if let data = request.httpBody { return try AIProviderHTTP.decodeJSONDictionary(data) }
        guard let stream = request.httpBodyStream else { throw TestFailure.failed("Missing request body") }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count <= 0 { break }
            data.append(contentsOf: buffer.prefix(count))
        }
        return try AIProviderHTTP.decodeJSONDictionary(data)
    }

    static func collect(_ provider: AIProviderProtocol, stream: Bool) async throws -> String {
        var result = ""
        for try await event in provider.sendMessage(messages: [.user(text: "Hello", attachments: [])], tools: [], stream: stream) {
            if case .done(let message) = event { result = message.content.text }
        }
        return result
    }

    static func expectIndependentStreamCancellation(_ provider: AIProviderProtocol) async throws {
        let (started, reportStarted) = AsyncStream<FixtureURLProtocol>.makeStream()
        let (stopped, reportStopped) = AsyncStream<FixtureURLProtocol>.makeStream()
        FixtureURLProtocol.handler = { _ in
            (200, "text/event-stream", "data: {\"type\":\"response.output_text.delta\",\"delta\":\"fixture\"}\n\ndata: {\"type\":\"response.completed\"}\n\n")
        }
        FixtureURLProtocol.holdOpen = { reportStarted.yield($0) }
        FixtureURLProtocol.didStop = { reportStopped.yield($0) }
        let timeout = Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            reportStarted.finish()
            reportStopped.finish()
        }
        defer {
            timeout.cancel()
            FixtureURLProtocol.holdOpen = nil
            FixtureURLProtocol.didStop = nil
        }

        var starts = started.makeAsyncIterator()
        let first = Task { try await collect(provider, stream: true) }
        defer { first.cancel() }
        guard let firstRequest = await starts.next() else { throw TestFailure.failed("First stream failed to begin") }
        let second = Task { try await collect(provider, stream: true) }
        defer { second.cancel() }
        guard let secondRequest = await starts.next() else { throw TestFailure.failed("Second stream failed to begin") }

        first.cancel()
        _ = try? await first.value
        var stops = stopped.makeAsyncIterator()
        let stoppedRequest = await stops.next()
        try expect(stoppedRequest === firstRequest, "Cancelling the first stream only stops its URL request")

        secondRequest.finish()
        let result = try await second.value
        try expect(result == "fixture", "The second stream completes with the exact expected text")
    }

    static func expectStreamFraming(_ provider: AIProviderProtocol, contentType: String, body: String, deltas: [String]) async throws {
        FixtureURLProtocol.handler = { _ in (200, contentType, body) }
        var actual: [[UInt8]] = []
        var done: [UInt8]?
        for try await event in provider.sendMessage(messages: [.user(text: "Hello")], tools: [], stream: true) {
            switch event {
            case .textDelta(let delta): actual.append(Array(delta.utf8))
            case .done(let message): done = Array(message.content.text.utf8)
            default: break
            }
        }
        try expect(actual == deltas.map { Array($0.utf8) }, "\(provider.name) preserves CRLF/EOF delta boundaries and bytes")
        try expect(done == Array(deltas.joined().utf8), "\(provider.name) preserves final UTF-8 bytes")
    }

    static func checkOllamaChoice(_ provider: OllamaProvider) async throws {
        let original = DeckUserDefaults.aiOllamaModel
        DeckUserDefaults.aiOllamaModel = ""
        AIModelCatalogCache.store([AIModelInfo(id: "first", name: "First")], for: .ollama)
        defer {
            DeckUserDefaults.aiOllamaModel = original
            AIModelCatalogCache.remove(.ollama)
        }
        for choice in [nil, AIModelChoice(provider: .ollama, model: "selected:small")] {
            let expected = choice?.model ?? "first"
            FixtureURLProtocol.handler = { request in
                if request.url?.path == "/api/tags" {
                    return (200, "application/json", #"{"models":[{"name":"first:latest"},{"name":"selected:small"}]}"#)
                }
                let body = try jsonBody(request)
                try expect(body["model"] as? String == expected, "The resolved model is sent to Ollama")
                return (200, "application/x-ndjson", #"{"message":{"content":"yes"},"done":true}"#)
            }
            try await AIModelOverride.$current.withValue(choice) {
                try expect(provider.isConfigured && provider.currentModel == expected, "The account has a model")
                let reply = try await collect(provider, stream: true)
                try expect(reply == "yes", "Ollama answers without a pinned model")
                let connected = await provider.checkConnection()
                try expect(connected, "The connection check uses the same model")
            }
        }
    }

    static func checkOllamaToolIdentity(_ provider: OllamaProvider) async throws {
        let rounds = [
            """
            {"message":{"tool_calls":[{"id":"a","function":{"name":"find","arguments":{"q":"one"}}}]},"done":false}
            {"message":{"tool_calls":[{"id":"b","function":{"name":"find","arguments":{"q":"two"}}}]},"done":false}
            {"message":{"tool_calls":[{"id":"a","function":{"arguments":{"limit":5}}}]},"done":true}
            """,
            #"{"message":{"tool_calls":[{"function":{"index":0,"name":"list"}}]},"done":true}"#,
            #"{"message":{"tool_calls":[{"function":{"index":0,"name":"read"}}]},"done":true}"#,
            #"{"message":{"content":"finished"},"done":true}"#
        ]
        var results: [Int] = []
        FixtureURLProtocol.handler = { request in
            let sent = try jsonBody(request)["messages"] as? [[String: Any]] ?? []
            let round = results.count
            try expect(round < rounds.count, "The model received an extra tool round")
            results.append(sent.filter { $0["role"] as? String == "tool" }.count)
            return (200, "application/x-ndjson", rounds[round])
        }
        var calls: [AIToolCall] = []
        for try await event in provider.sendMessage(messages: [.user(text: "find both")], tools: [], stream: true) {
            if case .toolCall(let call) = event { calls.append(call) }
        }
        try expect(results == [0, 2, 3, 4], "Each distinct call returns its result, got \(results)")
        try expect(calls.map(\.tool) == ["find", "find", "list", "read"], "Calls keep their first-seen order")
        try expect(calls.prefix(2).map(\.id) == ["a", "b"], "Calls keep the provider's IDs")
        try expect(calls[0].parameters == ["q": .string("one"), "limit": .number(5)], "Fragments join their call")
        try expect(calls[1].parameters == ["q": .string("two")], "A second call keeps only its own arguments")
        try expect(Set(calls.map(\.id)).count == calls.count, "An index in another round starts another call")
    }

    static func expectOllamaRoundText(_ provider: OllamaProvider) async throws {
        FixtureURLProtocol.handler = { request in
            let messages = try jsonBody(request)["messages"] as? [[String: Any]] ?? []
            let tools = messages.filter { $0["role"] as? String == "tool" }
            switch tools.count {
            case 0:
                return (200, "application/x-ndjson", #"{"message":{"tool_calls":[{"id":"round-1","function":{"name":"fixture_tool"}}]},"done":true}"#)
            case 1:
                return (200, "application/x-ndjson", """
                    {"message":{"content":" \\t中文<rec","thinking":"推理e\\u0301<record_"},"done":false}
                    {"message":{"content":"ord_board>hidden</record_board>e\\u0301 ","thinking":"board>private</record_board> keep","tool_calls":[{"id":"round-2","function":{"name":"fixture_tool"}}]},"done":true}
                    """)
            case 2:
                let previous = messages.last { $0["role"] as? String == "assistant" }
                let precedingText = previous?["content"] as? String ?? ""
                try expect(precedingText.utf8.elementsEqual(" \t中文e\u{0301} ".utf8), "Ollama replays only that round's exact visible text")
                let precedingThinking = previous?["thinking"] as? String ?? ""
                try expect(precedingThinking.utf8.elementsEqual("推理e\u{0301} keep".utf8), "Ollama replays filtered thinking only in its tool turn")
                return (200, "application/x-ndjson", #"{"message":{"content":"finished<"},"done":true}"#)
            default:
                throw TestFailure.failed("Unexpected Ollama tool round")
            }
        }

        var events: [String] = []
        for try await event in provider.sendMessage(messages: [.user(text: "Hello")], tools: [], stream: true) {
            switch event {
            case .textDelta(let text): events.append("delta:" + text)
            case .toolCall(let call): events.append("tool:" + call.id)
            case .toolRound: break
            case .done(let message): events.append("done:" + message.content.text)
            default: throw TestFailure.failed("Unexpected Ollama event")
            }
        }
        let expected = ["tool:round-1", "delta: \t中文", "delta:e\u{0301} ", "tool:round-2", "delta:finished", "delta:<", "done:中文e\u{0301} finished<"]
        try expect(events.map { Array($0.utf8) } == expected.map { Array($0.utf8) }, "Ollama preserves exact event order and bytes across empty and text tool rounds")
    }

    static func expectChatCompletionsRoundText(_ provider: OpenAIAPIProvider) async throws {
        let firstText = " \t中文\ne\u{0301} "
        let retryFrame = "data: {\"error\":{\"message\":\"Provider returned error\"}}\n\n"
        var attempts = 0
        FixtureURLProtocol.handler = { request in
            attempts += 1
            if attempts == 1 {
                let frames = [
                    #"data: {"choices":[{"delta":{"content":" \t中文\ne\u0301 ","reasoning_content":" trace ","tool_calls":["#,
                    #"data: {"index":0,"id":"round-1","type":"function","function":{"name":"fixture_tool","arguments":"{}"}}]}}]}"#,
                    "", ""
                ]
                return (200, "text/event-stream", frames.joined(separator: "\r\n"))
            }
            let messages = try jsonBody(request)["messages"] as? [[String: Any]] ?? []
            let assistant = messages.last { $0["role"] as? String == "assistant" }
            let replayedText = assistant?["content"] as? String ?? ""
            try expect(replayedText.utf8.elementsEqual(firstText.utf8), "Chat Completions replays only the tool round's raw visible text")
            try expect(assistant?["reasoning_content"] as? String == " trace " && messages.last?["tool_call_id"] as? String == "round-1", "Chat Completions replays reasoning and tool identity")
            if attempts == 2 {
                let hidden = "data: {\"choices\":[{\"delta\":{\"content\":\"<record_board>hidden</record_board>\"}}]}\n\n"
                return (200, "text/event-stream", hidden + retryFrame)
            }
            return (200, "application/json", #"{"choices":[{"message":{"content":" 結束e\u0301 ","reasoning_content":" final "}}]}"#)
        }

        var events: [String] = []
        for try await event in provider.sendMessage(messages: [.user(text: "Hello")], tools: [], stream: true) {
            switch event {
            case .textDelta(let text): events.append("delta:" + text)
            case .toolCall(let call): events.append("tool:" + call.id)
            case .toolRound: break
            case .done(let message):
                events.append("done:" + message.content.text)
                try expect(message.content.reasoningContent == "final", "Chat Completions preserves trimmed final reasoning")
            default: throw TestFailure.failed("Unexpected Chat Completions event")
            }
        }
        let expected = ["delta:" + firstText, "tool:round-1", "delta:結束e\u{0301}", "done:中文\ne\u{0301} 結束e\u{0301}"]
        try expect(attempts == 3 && events.map { Array($0.utf8) } == expected.map { Array($0.utf8) }, "Chat Completions retries a new round before visible output and preserves exact fallback bytes")

        attempts = 0
        FixtureURLProtocol.handler = { _ in
            attempts += 1
            let visible = "data: {\"choices\":[{\"delta\":{\"content\":\" \"}}]}\n\n"
            return (200, "text/event-stream", visible + retryFrame)
        }
        var deltas: [String] = []
        do {
            for try await event in provider.sendMessage(messages: [.user(text: "Hello")], tools: [], stream: true) {
                if case .textDelta(let text) = event { deltas.append(text) }
            }
            throw TestFailure.failed("Chat Completions resumed after a visible delta and retryable error")
        } catch AIProviderError.service(let reason) {
            try expect(attempts == 1 && deltas == [" "] && reason.contains("Provider returned error"), "Chat Completions never retries an attempt after emitting even whitespace")
        }
    }

    /// Two rounds of a Claude answer: the first thinks and calls a tool, the second answers.
    static func checkAnthropicRounds(session: URLSession) async throws {
        AIKeychainService.shared.keys[.anthropic] = "fixture-anthropic"
        DeckUserDefaults.aiAnthropicEffort = "low"
        defer { DeckUserDefaults.aiAnthropicEffort = "" }
        var bodies: [[String: Any]] = []
        func frames(_ events: [String]) -> String { events.map { "data: \($0)\n\n" }.joined() }
        FixtureURLProtocol.handler = { request in
            bodies.append(try jsonBody(request))
            if bodies.count == 1 {
                return (200, "text/event-stream", frames([
                    #"{"type":"content_block_start","index":0,"content_block":{"type":"thinking","thinking":"","signature":""}}"#,
                    #"{"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"Let me "}}"#,
                    #"{"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"see"}}"#,
                    #"{"type":"content_block_delta","index":0,"delta":{"type":"signature_delta","signature":"c2ln"}}"#,
                    #"{"type":"content_block_start","index":1,"content_block":{"type":"tool_use","id":"one","name":"search_clipboard","input":{}}}"#,
                    #"{"type":"content_block_delta","index":1,"delta":{"type":"input_json_delta","partial_json":"{\"query\":1}"}}"#,
                    #"{"type":"content_block_stop","index":1}"#,
                    #"{"type":"message_delta","delta":{"stop_reason":"tool_use"}}"#
                ]))
            }
            return (200, "text/event-stream", frames([
                #"{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"Found"}}"#,
                #"{"type":"message_delta","delta":{"stop_reason":"end_turn"}}"#
            ]))
        }
        let tool = AIToolDefinition(name: "search_clipboard", description: "Search", parameters: [:])
        let messages: [AIMessage] = [.system("Instructions"), .user(text: "Hi"), .assistant(text: "Hello"), .user(text: "Find it")]
        var answer = ""
        for try await event in AnthropicProvider(session: session).sendMessage(messages: messages, tools: [tool], stream: true) {
            if case .textDelta(let text) = event { answer += text }
        }
        try expect(answer == "Found" && bodies.count == 2, "Claude answers after its tool")
        func marks(_ value: Any) -> Int {
            if let fields = value as? [String: Any] { return (fields["cache_control"] == nil ? 0 : 1) + fields.values.reduce(0) { $0 + marks($1) } }
            return (value as? [Any])?.reduce(0) { $0 + marks($1) } ?? 0
        }
        for (index, body) in bodies.enumerated() {
            let sent = body["messages"] as? [[String: Any]] ?? []
            try expect(marks(body) <= 4 && marks(body["system"] ?? 0) == 1, "Instructions are marked for the cache, within the service's limit")
            try expect(marks(sent[1]) == 1 && marks(sent.last ?? [:]) == 1, "So are the earlier messages and the last one, round \(index)")
            try expect((body["max_tokens"] as? Int ?? 0) > 4096, "An answer has room")
            try expect((body["output_config"] as? [String: Any])?["effort"] as? String == "low", "The chosen effort is sent")
        }
        let repeated = (bodies[1]["messages"] as? [[String: Any]])?[3]["content"] as? [[String: Any]] ?? []
        try expect(repeated.first?["thinking"] as? String == "Let me see" && repeated.first?["signature"] as? String == "c2ln", "Reasoning goes back as it came")
        try expect(repeated.last?["type"] as? String == "tool_use", "Followed by the call")
    }

    /// A Claude answer asked for in one piece: the request does not ask for a stream, and the reply is
    /// read as plain JSON, its text and its tool calls.
    static func checkAnthropicWhole(session: URLSession) async throws {
        AIKeychainService.shared.keys[.anthropic] = "fixture-anthropic"
        var body: [String: Any] = [:]
        FixtureURLProtocol.handler = { request in
            body = try jsonBody(request)
            return (200, "application/json", #"""
                {"content":[{"type":"text","text":"Found it"},{"type":"tool_use","id":"one","name":"search_clipboard","input":{"query":"invoice"}}],"stop_reason":"tool_use"}
                """#)
        }
        let tool = AIToolDefinition(name: "search_clipboard", description: "Search", parameters: [:])
        var answer: AIMessage?
        var calls: [AIToolCall] = []
        for try await event in AnthropicProvider(session: session).sendMessage(messages: [.user(text: "Find it")], tools: [tool], stream: false) {
            switch event {
            case .toolCall(let call): calls.append(call)
            case .done(let message): answer = message
            default: break
            }
        }
        try expect(body["stream"] as? Bool == false, "A request for one reply does not ask for a stream")
        try expect((body["tools"] as? [[String: Any]])?.first?["name"] as? String == "search_clipboard", "The tools go with it")
        try expect(answer?.content.text == "Found it", "The text of a plain JSON reply is read")
        try expect(calls.map(\.tool) == ["search_clipboard"] && calls.first?.parameters["query"] == .string("invoice"), "So is its tool call")
    }

    /// What a tool returned is written out without the weight of JSON, and the same way every time.
    static func checkResultText() throws {
        let found = AIJSONValue.object(["ok": .bool(true), "count": .number(2), "more": .bool(true), "items": .array([
            .object(["item_id": .number(7), "app": .string("Mail"), "snippet": .string("Invoice B42\n1,280.00 EUR")]),
            .object(["item_id": .number(3), "app": .string("Notes, old"), "snippet": .string("Call back")])
        ])])
        try expect(AIToolResultText(found).text == """
            more: true
            items:
            ## item_id: 7, app: Mail
            Invoice B42
            1,280.00 EUR
            ## item_id: 3, app: "Notes, old"
            Call back
            """, "Rows as text:\n\(AIToolResultText(found).text)")
        try expect(AIToolResultText(.object(["ok": .bool(true)])).text == "Done.", "Nothing more to say")
        try expect(AIToolResultText(.object(["ok": .bool(true), "text": .string("all")])).text == "all", "One text is that text")
        try expect(AIToolResultText(.object(["items": .array([])])).text == "items: none", "Nothing found is said")
        try expect(AIToolResultText(.object(["ok": .bool(true), "text": .string("")])).text == "Empty.", "So is an empty text")

        // A service refuses a call without its output, and arguments that were cut off.
        let calls = [AIToolCall(id: "a", tool: "read", parameters: [:], arguments: #"{"query": "inv"#), AIToolCall(id: "b", tool: "read", parameters: [:])]
        let chat: [AIMessage] = [.user(text: "Hi"), .assistant(text: "", toolCalls: calls), .tool(toolCallId: "a", text: "")]
        let items = ChatGPTProvider.shared.buildResponsesInput(from: chat).inputItems
        func ids(_ type: String) -> Set<String> { Set(items.filter { $0["type"] as? String == type }.compactMap { $0["call_id"] as? String }) }
        try expect(ids("function_call") == ["a", "b"] && ids("function_call_output") == ["a", "b"], "Every call has its output")
        try expect(items.contains { $0["call_id"] as? String == "a" && $0["arguments"] as? String == "{}" }, "Broken arguments are left out: \(items)")
    }

    /// While a message is being written a connection is opened once, without the key, and Ollama loads its model.
    static func checkPreparation(session: URLSession, ollama: OllamaProvider) async throws {
        var requests: [URLRequest] = []
        FixtureURLProtocol.handler = { request in
            requests.append(request)
            return (200, "application/json", "{}")
        }
        for _ in 0..<2 { await AnthropicProvider(session: session).prepare() }
        try expect(requests.map(\.httpMethod) == ["HEAD"] && requests[0].url?.path == "/", "One connection: \(requests)")
        try expect(requests[0].value(forHTTPHeaderField: "x-api-key") == nil, "Opened without the key")
        var loading: [String: Any] = [:]
        FixtureURLProtocol.handler = { request in
            loading = try jsonBody(request)
            return (200, "application/json", "{}")
        }
        await ollama.prepare()
        try expect((loading["messages"] as? [Any])?.isEmpty == true, "No messages load the model")
        try expect((loading["options"] as? [String: Any])?["num_ctx"] as? Int == ollama.contextWindowSize, "With the context it will have")
    }

    /// Tools that only read begin while the model writes, up to the first that changes something.
    static func checkEarlyTools(session: URLSession) async throws {
        var rounds = 0
        FixtureURLProtocol.handler = { _ in
            rounds += 1
            guard rounds == 1 else {
                return (200, "text/event-stream", #"data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"Done"}}"# + "\n\n")
            }
            let names = ["read_one", "read_two", "change", "read_three"]
            let frames = names.enumerated().flatMap { index, name in [
                #"data: {"type":"content_block_start","index":\#(index),"content_block":{"type":"tool_use","id":"\#(name)","name":"\#(name)","input":{}}}"#,
                #"data: {"type":"content_block_delta","index":\#(index),"delta":{"type":"input_json_delta","partial_json":"{}"}}"#,
                #"data: {"type":"content_block_stop","index":\#(index)}"#
            ] }
            return (200, "text/event-stream", frames.map { $0 + "\n\n" }.joined())
        }
        var order: [String] = []
        let tool = AIToolDefinition(name: "read_one", description: "Read")
        for try await event in AnthropicProvider(session: session).sendMessage(messages: [.user(text: "Go")], tools: [tool], stream: true) {
            if case .toolCall(let call) = event { order.append(call.id) }
        }
        try expect(Set(AIToolService.shared.early) == ["read_one", "read_two"], "Reading begins early: \(AIToolService.shared.early)")
        try expect(order == ["read_one", "read_two", "change", "read_three"] && rounds == 2, "Every tool runs once")
    }

    static func checkContextErrors() throws {
        let cases: [(String, Int, Int?)] = [
            ("This model's maximum context length is 8192 tokens. However, your messages resulted in 10,240 tokens.", 32_768, 8_192),
            (#"{"error":{"message":"prompt is too long: 210000 tokens > 200000 maximum"}}"#, 256_000, 200_000),
            (#"{"error":{"code":400,"message":"the request exceeds the available context size (4096 tokens), try increasing it"}}"#, 32_768, 4_096),
            (#"{"error":{"code":"context_length_exceeded"}}"#, 100_000, 50_000),
            ("Invalid API key", 100_000, nil)
        ]
        for (body, assumed, window) in cases {
            try expect(AIProviderError.httpStatus(400, body).window(assumed: assumed) == window, "Context limit in \(body)")
        }
        try expect(AIProviderError.cancelled.window(assumed: 100) == nil, "Only refused requests teach a limit")
    }

    static func main() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FixtureURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }

        try await ContextTests.run { condition, message in try expect(condition, message) }
        try await checkConversationPersistence()
        try PictureTests.run { try expect($0, $1) }

        var hiddenTags = AIHiddenTagFilter()
        for (chunk, visible) in [
            ("前", "前"), ("<reco", ""), ("rd_board>hidden", ""), ("without tags", ""),
            ("</record", ""), ("_board>中", "中"), ("後<rec", "後"), ("over", "<recover"), ("完<", "完")
        ] {
            try expect(hiddenTags.consume(chunk).utf8.elementsEqual(visible.utf8), "Preserve hidden-tag stream bytes for \(String(reflecting: chunk))")
        }
        try expect(hiddenTags.finish() == "<", "Flush the incomplete start tag exactly")

        try expect(AIProviderConfiguration().openAIModel.isEmpty, "New OpenAI configuration follows the provider")
        try expect(AIProviderConfiguration().chatGPTModel.isEmpty, "New ChatGPT configuration follows the provider")
        try expect(AIProviderConfiguration().model(for: .chatgpt) == AIProviderType.chatgpt.fallbackModel, "Fallback until the list is read")
        DeckUserDefaults.aiOpenAIModel = "gpt-5.3"
        try expect(AIProviderConfiguration.fromUserDefaults().openAIModel.isEmpty, "Clear the retired official default")
        DeckUserDefaults.aiOpenAIBaseURL = "https://proxy.example/v1"
        DeckUserDefaults.aiOpenAIModel = "gpt-5.3"
        DeckUserDefaults.aiModelCatalogVersion = 0
        try expect(AIProviderConfiguration.fromUserDefaults().openAIModel == "gpt-5.3", "Preserve proxy model")
        DeckUserDefaults.aiOpenAIBaseURL = "https://api.openai.com/v1"
        try expect(AIProviderConfiguration.fromUserDefaults().openAIModel == "gpt-5.3", "Migration runs once; preserve later model selection")
        DeckUserDefaults.aiOpenAIModel = "custom-pinned-model"
        try expect(AIProviderConfiguration.fromUserDefaults().openAIModel == "custom-pinned-model", "Preserve explicit model")
        DeckUserDefaults.aiOpenAIBaseURL = "https://opencode.ai/zen/v1"
        AIKeychainService.shared.keys[.openaiAPI] = "public"
        DeckUserDefaults.aiModelCatalogVersion = 0
        let migratedZen = AIProviderConfiguration.fromUserDefaults()
        try expect(migratedZen.openAIBaseURL == "https://api.openai.com/v1" && migratedZen.openAIModel.isEmpty, "Remove retired Zen profile")
        try expect(AIKeychainService.shared.getAPIKey(for: .openaiAPI) == nil, "Remove Zen credentials before changing host")
        DeckUserDefaults.aiLocalAIClient = ""
        try expect(AIProviderConfiguration.fromUserDefaults().localAIClient == .ollama, "Legacy local client migration")
        var local = AIProviderConfiguration(localAIClient: .lmStudio)
        local.ollamaBaseURL = "http://localhost:1234/v1"
        local.ollamaModel = "qwen-test"
        local.persistToUserDefaults()
        try expect(AIProviderConfiguration.fromUserDefaults().localAIClient == .lmStudio, "Persist client")
        try expect(AIProviderConfiguration.fromUserDefaults().ollamaModel == "qwen-test", "Persist model")

        for (base, path, native, expected) in [
            ("http://localhost:1234", "models", false, "http://localhost:1234/v1/models"),
            ("http://localhost:1234/v1/", "chat/completions", false, "http://localhost:1234/v1/chat/completions"),
            ("http://localhost:1234/v1/chat/completions", "models", false, "http://localhost:1234/v1/models"),
            ("http://localhost:11434/api/", "api/tags", true, "http://localhost:11434/api/tags"),
            ("http://localhost:11434/v1", "api/chat", true, "http://localhost:11434/api/chat"),
            ("http://[::1]:8080/v1", "models", false, "http://[::1]:8080/v1/models"),
            ("https://proxy.example/prefix/v1/responses", "models", false, "https://proxy.example/prefix/v1/models")
        ] {
            let url = try AIEndpoint.url(baseURL: base, path: path, ollama: native)
            try expect(url.absoluteString == expected, "Normalize \(base)")
        }
        for invalid in ["", "localhost:1234", "file:///tmp/model", "http://", "http://host/v1?token=x", "http://user:secret@host"] {
            do { _ = try AIEndpoint.url(baseURL: invalid, path: "models"); throw TestFailure.failed("Accepted invalid URL") }
            catch is AIProviderError { checks += 1 }
        }

        let discovery = AIModelDiscovery(session: session)
        FixtureURLProtocol.handler = { request in
            try expect(request.url?.path == "/api/tags", "Native Ollama tags route")
            return (200, "application/json", #"{"models":[{"name":"qwen:latest"},{"model":"gemma:test"},{"name":"qwen:latest"}]}"#)
        }
        let tags = try await discovery.models(provider: .ollama, baseURL: "http://localhost:11434/api", apiKey: "")
        try expect(tags == ["gemma:test", "qwen:latest"], "Decode and deduplicate native models")
        FixtureURLProtocol.handler = { request in
            try expect(request.url?.path == "/v1/models", "Compatible model route")
            try expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-local", "Optional local authentication")
            return (200, "application/json", #"{"data":[{"id":" local-a "},{"id":"local-b"}]}"#)
        }
        let compatible = try await discovery.models(provider: .ollama, baseURL: "http://localhost:1234", apiKey: "fixture-local", localClient: .lmStudio)
        try expect(compatible == ["local-a", "local-b"], "LM Studio model IDs")
        FixtureURLProtocol.handler = { _ in (200, "application/json", #"{"data":[]}"#) }
        let empty = try await discovery.models(provider: .openaiAPI, baseURL: "http://localhost:8080/v1", apiKey: "")
        try expect(empty.isEmpty, "Empty list is distinct from failure")
        for (code, body) in [(200, "<html>server online</html>"), (200, #"{"status":"ok"}"#), (200, #"{"data":[{"name":"missing-id"}]}"#), (401, #"{"error":"unauthorized"}"#), (404, "missing"), (500, "failed")] {
            FixtureURLProtocol.handler = { _ in (code, "application/json", body) }
            do { _ = try await discovery.models(provider: .openaiAPI, baseURL: "http://localhost:8080", apiKey: ""); throw TestFailure.failed("Accepted non-model response") }
            catch is TestFailure { throw TestFailure.failed("Discovery false positive") }
            catch { checks += 1 }
        }
        var pageCount = 0
        FixtureURLProtocol.handler = { request in
            pageCount += 1
            try expect(request.value(forHTTPHeaderField: "x-api-key") == "fixture-anthropic", "Anthropic authentication")
            if pageCount == 1 { return (200, "application/json", #"{"data":[{"id":"claude-a"}],"has_more":true,"last_id":"claude-a"}"#) }
            try expect(request.url?.query?.contains("after_id=claude-a") == true, "Pagination cursor")
            return (200, "application/json", #"{"data":[{"id":"claude-b"}],"has_more":false}"#)
        }
        let claude = try await discovery.models(provider: .anthropic, baseURL: "https://api.anthropic.com/v1", apiKey: "fixture-anthropic")
        try expect(claude.count == 2 && pageCount == 2, "Anthropic pagination")
        FixtureURLProtocol.handler = { request in
            try expect(request.url?.path == "/anthropic/v1/models", "Anthropic proxy version normalization")
            return (200, "application/json", #"{"data":[]}"#)
        }
        _ = try await discovery.models(provider: .anthropic, baseURL: "https://proxy.example/anthropic", apiKey: "fixture")
        FixtureURLProtocol.handler = { _ in throw URLError(.cannotConnectToHost) }
        do { _ = try await discovery.models(provider: .ollama, baseURL: "http://localhost:11434", apiKey: ""); throw TestFailure.failed("Offline accepted") }
        catch is URLError { checks += 1 }
        let cancelled = Task {
            try Task.checkCancellation()
            return try await discovery.models(provider: .ollama, baseURL: "http://localhost:11434", apiKey: "")
        }
        cancelled.cancel()
        do { _ = try await cancelled.value; throw TestFailure.failed("Cancelled discovery succeeded") }
        catch is CancellationError { checks += 1 }

        DeckUserDefaults.aiLocalAIClient = "lmStudio"
        DeckUserDefaults.aiOllamaModel = "local-a"
        DeckUserDefaults.aiOllamaBaseURL = "http://localhost:1234"
        AIKeychainService.shared.keys = [:]
        FixtureURLProtocol.handler = { request in
            try expect(request.url?.path == "/v1/chat/completions", "Local inference route")
            try expect(request.value(forHTTPHeaderField: "Authorization") == nil, "No fake local key")
            let payload = try jsonBody(request)
            try expect(payload["model"] as? String == "local-a", "Detected model used for inference")
            return (200, "application/json", #"{"choices":[{"message":{"role":"assistant","content":"local works"},"finish_reason":"stop"}]}"#)
        }
        let localProvider = OpenAIAPIProvider(session: session, localMode: true)
        try expect(localProvider.isConfigured, "Local client requires no token")
        let localText = try await collect(localProvider, stream: false)
        try expect(localText == "local works", "Local inference decodes text")
        DeckUserDefaults.aiLocalAIClient = "ollama"
        DeckUserDefaults.aiOllamaBaseURL = "http://localhost:11434/api"
        AIKeychainService.shared.keys[.ollama] = "fixture-native"
        FixtureURLProtocol.handler = { request in
            try expect(request.url?.path == "/api/chat", "Native Ollama inference route")
            try expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-native", "Native Ollama optional auth")
            return (200, "application/x-ndjson", "{\"message\":{\"role\":\"assistant\",\"content\":\"native works\"},\"done\":true}\n")
        }
        let nativeText = try await collect(OllamaProvider(session: session), stream: true)
        try expect(nativeText == "native works", "Native Ollama NDJSON inference")

        DeckUserDefaults.aiOpenAIBaseURL = "https://api.openai.com/v1"
        DeckUserDefaults.aiOpenAIModel = "gpt-6.1-terra"
        AIKeychainService.shared.keys[.openaiAPI] = "fixture-api"
        let apiProvider = OpenAIAPIProvider(session: session)

        // Another service with OpenAI's API has an address, a key and a model of its own.
        DeckUserDefaults.aiCompatibleBaseURL = "https://api.example.com/v1"
        DeckUserDefaults.aiCompatibleModel = "gpt-6-lookalike"
        let otherService = OpenAIAPIProvider(session: session, kind: .compatible)
        try expect(!otherService.isConfigured, "The key of OpenAI is not used for another service")
        AIKeychainService.shared.keys[.compatible] = "fixture-compatible"
        FixtureURLProtocol.handler = { request in
            try expect(request.url?.absoluteString == "https://api.example.com/v1/chat/completions", "The service's own address")
            try expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-compatible", "The service's own key")
            let payload = try jsonBody(request)
            try expect(payload["model"] as? String == "gpt-6-lookalike", "The service's own model")
            return (200, "application/json", #"{"choices":[{"message":{"role":"assistant","content":"compatible works"},"finish_reason":"stop"}]}"#)
        }
        let otherServiceText = try await collect(otherService, stream: false)
        try expect(otherServiceText == "compatible works", "A compatible service beside OpenAI")
        try expect(apiProvider.currentModel == "gpt-6.1-terra", "OpenAI keeps its model")

        for stream in [false, true] {
            FixtureURLProtocol.handler = { request in
                try expect(request.url?.path == "/v1/responses", "Terra uses Responses")
                try expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-api", "API key auth")
                try expect(request.value(forHTTPHeaderField: "originator") == nil, "API request has no Codex headers")
                let payload = try jsonBody(request)
                try expect(payload["model"] as? String == "gpt-6.1-terra", "Exact Terra model ID")
                try expect(payload["temperature"] == nil, "No incompatible sampling")
                return (200, "text/event-stream", "data: {\"type\":\"response.output_text.delta\",\"delta\":\"Terra works\"}\n\ndata: {\"type\":\"response.completed\",\"response\":{\"output\":[{\"type\":\"message\",\"content\":[{\"type\":\"output_text\",\"text\":\"Terra works\"}]}]}}\n\n")
            }
            let text = try await collect(apiProvider, stream: stream)
            try expect(text == "Terra works", "Responses streaming mode \(stream)")
        }
        for stream in [false, true] {
            var turn = 0
            FixtureURLProtocol.handler = { request in
                turn += 1
                if turn == 1 {
                    return (200, "text/event-stream", "data: {\"type\":\"response.completed\",\"response\":{\"output\":[{\"type\":\"reasoning\",\"id\":\"rs_fixture\",\"encrypted_content\":\"encrypted fixture\",\"summary\":[]},{\"type\":\"function_call\",\"id\":\"fc_fixture\",\"call_id\":\"call_fixture\",\"name\":\"fixture_tool\",\"arguments\":\"{}\"}]}}\n\n")
                }
                let payload = try jsonBody(request)
                let input = payload["input"] as? [[String: Any]] ?? []
                try expect(input.contains { $0["encrypted_content"] as? String == "encrypted fixture" }, "Preserve encrypted reasoning")
                try expect(input.filter { $0["type"] as? String == "function_call" }.count == 1, "No duplicate tool call")
                try expect(input.contains { $0["type"] as? String == "function_call_output" && $0["call_id"] as? String == "call_fixture" }, "Matching tool result call ID")
                return (200, "application/json", #"{"output":[{"type":"message","role":"assistant","content":[{"type":"output_text","text":"tool worked"}]}]}"#)
            }
            let text = try await collect(apiProvider, stream: stream)
            try expect(text == "tool worked" && turn == 2, "Responses tool continuation mode \(stream)")
        }
        for type in ["response.failed", "response.incomplete", "error"] {
            FixtureURLProtocol.handler = { _ in (200, "text/event-stream", "data: {\"type\":\"\(type)\",\"error\":{\"message\":\"fixture failure\"}}\n\n") }
            do { _ = try await collect(apiProvider, stream: false); throw TestFailure.failed("Failed response accepted") }
            catch AIProviderError.invalidResponse { checks += 1 }
        }
        FixtureURLProtocol.handler = { _ in (401, "application/json", #"{"error":"invalid API key"}"#) }
        do { _ = try await collect(apiProvider, stream: false); throw TestFailure.failed("401 accepted") }
        catch AIProviderError.httpStatus(let code, _) { try expect(code == 401, "API 401 surfaced") }
        try expect(AIOAuthService.shared.accessCount == 0, "API never accesses OAuth")

        let first = "資料"
        let second = " e\u{0301}👩🏽‍💻"
        let deltas = [first, second]
        let responsesFrames = deltas.map { "data: {\"type\":\"response.output_text.delta\",\"delta\":\"\($0)\"}" }
            + ["data: {\"type\":\"response.completed\"}"]
        try await expectStreamFraming(apiProvider, contentType: "text/event-stream", body: responsesFrames.joined(separator: "\r\n\r\n"), deltas: deltas)

        let completionFrames = deltas.map { "data: {\"choices\":[{\"delta\":{\"content\":\"\($0)\"}}]}" }
        try await expectStreamFraming(localProvider, contentType: "text/event-stream", body: completionFrames.joined(separator: "\r\n\r\n"), deltas: deltas)
        try await expectChatCompletionsRoundText(localProvider)

        AIKeychainService.shared.keys[.anthropic] = "fixture-anthropic"
        let anthropicFrames = deltas.map { "event: content_block_delta\r\ndata: {\"index\":0,\"delta\":{\"type\":\"text_delta\",\"text\":\"\($0)\"}}" }
        try await expectStreamFraming(AnthropicProvider(session: session), contentType: "text/event-stream", body: anthropicFrames.joined(separator: "\r\n\r\n"), deltas: deltas)
        try await checkAnthropicRounds(session: session)
        try await checkAnthropicWhole(session: session)
        try await checkEarlyTools(session: session)
        try checkContextErrors()
        try checkResultText()

        let ndjson = "{\"message\":{\"content\":\"\(first)\"},\"done\":false}\r\n\r\n{\"message\":{\"content\":\"\(second)\"},\"done\":true}"
        let ollama = OllamaProvider(session: session)
        try await checkOllamaChoice(ollama)
        try await checkOllamaToolIdentity(ollama)
        try await expectStreamFraming(ollama, contentType: "application/x-ndjson", body: ndjson, deltas: deltas)
        try await expectOllamaRoundText(ollama)
        try await checkPreparation(session: session, ollama: ollama)

        try await expectIndependentStreamCancellation(apiProvider)
        print("Passed \(checks) AI provider regression checks")
    }
}
