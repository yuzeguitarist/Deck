// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Local CLI bridge for piping data into Deck

import AppKit
import Foundation
import Network
import Observation

@Observable
final class CLIBridgeService {
    static let shared = CLIBridgeService()

    private static let maxHeaderBytes = 32 * 1024
    private static let maxBodyBytes = 10 * 1024 * 1024
    private static let maxResponseBytes = 20 * 1024 * 1024

    @ObservationIgnored
    private nonisolated let ioQueue = DispatchQueue(label: "deck.cli.bridge", qos: .utility)

    @ObservationIgnored
    private var listener: NWListener?
    @ObservationIgnored
    private nonisolated(unsafe) var activeConnections: [ObjectIdentifier: CLIBridgeConnection] = [:]
    @ObservationIgnored
    private nonisolated let connectionsLock = NSLock()

    private(set) var isListening = false
    private(set) var activePort: Int?
    private(set) var lastError: String?

    private init() {}

    func start() {
        guard listener == nil else { return }
        guard DeckUserDefaults.cliBridgeEnabled else { return }
        guard let port = Self.resolvePort(DeckUserDefaults.cliBridgePort) else {
            updateListeningState(isListening: false, port: nil, error: "Invalid port")
            return
        }

        do {
            let parameters = NWParameters.tcp
            parameters.allowLocalEndpointReuse = true
            parameters.requiredInterfaceType = .loopback

            let listener = try NWListener(using: parameters, on: port)
            listener.newConnectionHandler = Self.makeNewConnectionHandler(for: self)
            listener.stateUpdateHandler = Self.makeStateUpdateHandler(for: self, port: Int(port.rawValue))
            listener.start(queue: ioQueue)
            self.listener = listener
        } catch {
            log.error("CLI Bridge failed to start: \(error)")
            updateListeningState(isListening: false, port: nil, error: error.localizedDescription)
        }
    }

    private nonisolated static func makeNewConnectionHandler(
        for service: CLIBridgeService
    ) -> @Sendable (NWConnection) -> Void {
        { [weak service] connection in
            Task { @MainActor [weak service] in
                service?.handleConnection(connection)
            }
        }
    }

    private nonisolated static func makeStateUpdateHandler(
        for service: CLIBridgeService,
        port: Int
    ) -> @Sendable (NWListener.State) -> Void {
        { [weak service] state in
            Task { @MainActor [weak service] in
                service?.handleListenerState(state, port: port)
            }
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
        let connections: [CLIBridgeConnection]
        connectionsLock.lock()
        connections = Array(activeConnections.values)
        activeConnections.removeAll()
        connectionsLock.unlock()
        for handler in connections {
            handler.cancel()
        }
        updateListeningState(isListening: false, port: nil, error: nil)
    }

    func restartIfNeeded(for port: Int) {
        let normalized = Self.normalizedPort(port)
        if DeckUserDefaults.cliBridgePort != normalized {
            DeckUserDefaults.cliBridgePort = normalized
        }

        guard DeckUserDefaults.cliBridgeEnabled else {
            stop()
            return
        }

        if isListening {
            guard activePort != normalized else { return }
            stop()
            start()
        } else {
            start()
        }
    }

    private func handleListenerState(_ state: NWListener.State, port: Int) {
        switch state {
        case .ready:
            log.info("CLI Bridge listening on 127.0.0.1:\(port)")
            updateListeningState(isListening: true, port: port, error: nil)
        case .failed(let error):
            log.error("CLI Bridge listener failed: \(error)")
            listener?.cancel()
            listener = nil
            updateListeningState(isListening: false, port: nil, error: error.localizedDescription)
        case .cancelled:
            updateListeningState(isListening: false, port: nil, error: nil)
        default:
            break
        }
    }

    private nonisolated func updateListeningState(isListening: Bool, port: Int?, error: String?) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.isListening = isListening
            self.activePort = isListening ? port : nil
            if let error {
                self.lastError = error
            } else if isListening {
                self.lastError = nil
            }
        }
    }

    private func handleConnection(_ connection: NWConnection) {
        guard DeckUserDefaults.cliBridgeEnabled else {
            connection.cancel()
            return
        }

        if case let .hostPort(host, _) = connection.endpoint,
           !Self.isLoopbackHost(host) {
            connection.cancel()
            return
        }

        let connectionId = ObjectIdentifier(connection)
        let handler = CLIBridgeConnection(
            connection: connection,
            queue: ioQueue,
            maxHeaderBytes: Self.maxHeaderBytes,
            maxBodyBytes: Self.maxBodyBytes,
            requestHandler: { request, respond in
                Task { @MainActor in
                    Self.handleRequest(request, respond: respond)
                }
            },
            onFinish: { [weak self] in
                self?.removeConnection(id: connectionId)
            }
        )
        connectionsLock.lock()
        activeConnections[connectionId] = handler
        connectionsLock.unlock()
        handler.start()
    }

    private static func isLoopbackHost(_ host: NWEndpoint.Host) -> Bool {
        let value = host.debugDescription.lowercased()
        return value == "127.0.0.1" || value == "::1" || value == "localhost"
    }

    private static func normalizedPort(_ port: Int) -> Int {
        min(max(port, 1), 65535)
    }

    private static func resolvePort(_ port: Int) -> NWEndpoint.Port? {
        let normalized = normalizedPort(port)
        if DeckUserDefaults.cliBridgePort != normalized {
            DeckUserDefaults.cliBridgePort = normalized
        }
        return NWEndpoint.Port(rawValue: UInt16(normalized))
    }

    private nonisolated func removeConnection(id: ObjectIdentifier) {
        connectionsLock.lock()
        activeConnections.removeValue(forKey: id)
        connectionsLock.unlock()
    }
}

nonisolated private struct CLIBridgeRequest: Sendable {
    let method: String
    let path: String
    let query: [String: String]
    let headers: [String: String]
    let body: Data
}

nonisolated private struct CLIBridgeResponse: Sendable {
    let statusCode: Int
    let reason: String
    let headers: [String: String]
    let body: Data

    static func ok(_ body: String, contentType: String = "text/plain; charset=utf-8") -> CLIBridgeResponse {
        CLIBridgeResponse(
            statusCode: 200,
            reason: "OK",
            headers: ["Content-Type": contentType],
            body: Data(body.utf8)
        )
    }

    static func okData(_ body: Data, contentType: String = "application/json; charset=utf-8") -> CLIBridgeResponse {
        CLIBridgeResponse(
            statusCode: 200,
            reason: "OK",
            headers: ["Content-Type": contentType],
            body: body
        )
    }

    static func noContent() -> CLIBridgeResponse {
        CLIBridgeResponse(statusCode: 204, reason: "No Content", headers: [:], body: Data())
    }

    static func badRequest(_ message: String) -> CLIBridgeResponse {
        CLIBridgeResponse(
            statusCode: 400,
            reason: "Bad Request",
            headers: ["Content-Type": "text/plain; charset=utf-8"],
            body: Data(message.utf8)
        )
    }

    static func notFound() -> CLIBridgeResponse {
        CLIBridgeResponse(
            statusCode: 404,
            reason: "Not Found",
            headers: ["Content-Type": "text/plain; charset=utf-8"],
            body: Data("Not Found".utf8)
        )
    }

    static func methodNotAllowed(allowed: String) -> CLIBridgeResponse {
        CLIBridgeResponse(
            statusCode: 405,
            reason: "Method Not Allowed",
            headers: [
                "Content-Type": "text/plain; charset=utf-8",
                "Allow": allowed
            ],
            body: Data("Method Not Allowed".utf8)
        )
    }

    static func payloadTooLarge() -> CLIBridgeResponse {
        CLIBridgeResponse(
            statusCode: 413,
            reason: "Payload Too Large",
            headers: ["Content-Type": "text/plain; charset=utf-8"],
            body: Data("Payload Too Large".utf8)
        )
    }

    static func locked(_ message: String) -> CLIBridgeResponse {
        CLIBridgeResponse(
            statusCode: 423,
            reason: "Locked",
            headers: ["Content-Type": "text/plain; charset=utf-8"],
            body: Data(message.utf8)
        )
    }

    static func forbidden(_ message: String) -> CLIBridgeResponse {
        CLIBridgeResponse(
            statusCode: 403,
            reason: "Forbidden",
            headers: ["Content-Type": "text/plain; charset=utf-8"],
            body: Data(message.utf8)
        )
    }

    static func internalServerError(_ message: String) -> CLIBridgeResponse {
        CLIBridgeResponse(
            statusCode: 500,
            reason: "Internal Server Error",
            headers: ["Content-Type": "text/plain; charset=utf-8"],
            body: Data(message.utf8)
        )
    }
}

private struct CLIBridgeAIRunRequest: Decodable {
    let prompt: String
    let text: String?
    let attachment: String?
    let intent: String?
    let provider: String?
    let autoSave: Bool?
    let tagId: Int?
}

private struct CLIBridgeAISearchRequest: Decodable {
    let prompt: String
    let query: String
    let mode: String?
    let limit: Int?
}

private struct CLIBridgeAITransformRequest: Decodable {
    let prompt: String
    let text: String
    let pluginId: String?
    let templateId: String?
    let autoSave: Bool?
    let tagId: Int?
}

private struct CLIBridgePasteQuickRequest: Decodable {
    let index: Int?
    let asPlainText: Bool?
    let pasteboardOnly: Bool?
    let targetBundleId: String?
    /// DB row id of the focused card when queue mode uses "start from focused card".
    let selectedItemId: Int64?
}

private struct CLIBridgeAIToolCallSummary: Encodable {
    let id: String
    let tool: String
    let parameters: [String: AIJSONValue]
    let result: AIJSONValue?
    let approved: Bool?
}

private struct CLIBridgeAIResponsePayload: Encodable {
    let ok: Bool
    let endpoint: String
    let conversationId: String
    let text: String
    let toolCalls: [CLIBridgeAIToolCallSummary]
    let searchResult: AIJSONValue?
    let pluginId: String?
    let pluginOutput: String?
    let templateId: String?
    let savedItemId: Int64?
    let warning: String?

    enum CodingKeys: String, CodingKey {
        case ok
        case endpoint
        case conversationId = "conversation_id"
        case text
        case toolCalls = "tool_calls"
        case searchResult = "search_result"
        case pluginId = "plugin_id"
        case pluginOutput = "plugin_output"
        case templateId = "template_id"
        case savedItemId = "saved_item_id"
        case warning
    }
}

private struct CLIBridgeAIExecutionSummary {
    let conversationId: UUID
    let assistantText: String
    let toolCalls: [AIToolCall]
}

nonisolated private final class CLIBridgeConnection: @unchecked Sendable {
    private enum ParseResult {
        case needMore
        case request(CLIBridgeRequest)
        case invalid(CLIBridgeResponse)
    }

    private struct LineBreak {
        let lineEnd: Int
        let nextIndex: Int
    }

    private let connection: NWConnection
    private let queue: DispatchQueue
    private let maxHeaderBytes: Int
    private let maxBodyBytes: Int
    private let requestHandler: @Sendable (CLIBridgeRequest, @escaping @Sendable (CLIBridgeResponse) -> Void) -> Void
    private let onFinish: (@Sendable () -> Void)?
    private var buffer = Data()
    private var hasResponded = false
    private var didFinish = false

    init(
        connection: NWConnection,
        queue: DispatchQueue,
        maxHeaderBytes: Int,
        maxBodyBytes: Int,
        requestHandler: @escaping @Sendable (CLIBridgeRequest, @escaping @Sendable (CLIBridgeResponse) -> Void) -> Void,
        onFinish: (@Sendable () -> Void)? = nil
    ) {
        self.connection = connection
        self.queue = queue
        self.maxHeaderBytes = maxHeaderBytes
        self.maxBodyBytes = maxBodyBytes
        self.requestHandler = requestHandler
        self.onFinish = onFinish
    }

    func start() {
        connection.start(queue: queue)
        receive()
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else { return }

            if let data {
                buffer.append(data)
            }

            if let error {
                log.debug("CLI Bridge connection error: \(error)")
                finish()
                return
            }

            switch parseRequest() {
            case .needMore:
                if isComplete {
                    sendResponse(.badRequest("Incomplete request"))
                } else {
                    receive()
                }
            case .request(let request):
                requestHandler(request) { [weak self] response in
                    guard let self else { return }
                    self.queue.async { [weak self] in
                        self?.sendResponse(response)
                    }
                }
            case .invalid(let response):
                sendResponse(response)
            }
        }
    }

    private func parseRequest() -> ParseResult {
        if buffer.count > maxHeaderBytes + maxBodyBytes {
            return .invalid(.payloadTooLarge())
        }

        guard let headerInfo = headerDelimiter(in: buffer) else {
            if buffer.count > maxHeaderBytes {
                return .invalid(.payloadTooLarge())
            }
            return .needMore
        }

        let headerData = buffer.subdata(in: 0..<headerInfo.headerEnd)
        let headerString = String(decoding: headerData, as: UTF8.self)
        let lines = headerString.split(whereSeparator: \.isNewline)

        guard let requestLine = lines.first else {
            return .invalid(.badRequest("Missing request line"))
        }

        let requestParts = requestLine.split(separator: " ")
        guard requestParts.count >= 2 else {
            return .invalid(.badRequest("Invalid request line"))
        }

        let method = String(requestParts[0])
        let target = String(requestParts[1])

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let value = line[line.index(after: colon)...]
                .trimmingCharacters(in: .whitespacesAndNewlines)
            headers[key] = value
        }

        let bodyStart = headerInfo.bodyStart
        let bodyResult = parseBody(from: bodyStart, headers: headers)
        switch bodyResult {
        case .needMore:
            return .needMore
        case .invalid(let response):
            return .invalid(response)
        case .body(let body):
            let (path, query) = parsePathAndQuery(target)
            let request = CLIBridgeRequest(
                method: method,
                path: path,
                query: query,
                headers: headers,
                body: body
            )
            return .request(request)
        }
    }

    private enum BodyParseResult {
        case needMore
        case body(Data)
        case invalid(CLIBridgeResponse)
    }

    private func parseBody(from start: Int, headers: [String: String]) -> BodyParseResult {
        let transferEncoding = headers["transfer-encoding"]?.lowercased() ?? ""
        if transferEncoding.contains("chunked") {
            let result = parseChunkedBody(from: start)
            switch result {
            case .complete(let body):
                return .body(body)
            case .needMore:
                return .needMore
            case .invalid:
                return .invalid(.badRequest("Invalid chunked body"))
            case .tooLarge:
                return .invalid(.payloadTooLarge())
            }
        }

        if let lengthString = headers["content-length"],
           let length = Int(lengthString) {
            guard length >= 0 else { return .invalid(.badRequest("Invalid content length")) }
            guard length <= maxBodyBytes else { return .invalid(.payloadTooLarge()) }
            let end = start + length
            guard buffer.count >= end else { return .needMore }
            let body = buffer.subdata(in: start..<end)
            return .body(body)
        }

        return .body(Data())
    }

    private enum ChunkParseResult {
        case complete(Data)
        case needMore
        case invalid
        case tooLarge
    }

    private func parseChunkedBody(from start: Int) -> ChunkParseResult {
        var index = start
        var body = Data()

        while true {
            guard let lineBreak = findLineBreak(from: index) else { return .needMore }
            let lineData = buffer.subdata(in: index..<lineBreak.lineEnd)
            let line = String(decoding: lineData, as: UTF8.self)
            let sizeToken = line.split(separator: ";", maxSplits: 1).first ?? ""
            guard let size = Int(sizeToken.trimmingCharacters(in: .whitespacesAndNewlines), radix: 16) else {
                return .invalid
            }

            index = lineBreak.nextIndex

            if size == 0 {
                while true {
                    guard let trailerLine = findLineBreak(from: index) else { return .needMore }
                    if trailerLine.lineEnd == index {
                        return .complete(body)
                    }
                    index = trailerLine.nextIndex
                }
            }

            let dataEnd = index + size
            guard buffer.count >= dataEnd else { return .needMore }
            body.append(buffer.subdata(in: index..<dataEnd))
            if body.count > maxBodyBytes { return .tooLarge }
            index = dataEnd

            guard let nextIndex = consumeLineBreak(from: index) else { return .needMore }
            index = nextIndex
        }
    }

    private func headerDelimiter(in data: Data) -> (headerEnd: Int, bodyStart: Int)? {
        if let range = data.range(of: Data([13, 10, 13, 10])) {
            return (range.lowerBound, range.upperBound)
        }
        if let range = data.range(of: Data([10, 10])) {
            return (range.lowerBound, range.upperBound)
        }
        return nil
    }

    private func findLineBreak(from index: Int) -> LineBreak? {
        guard index < buffer.count else { return nil }
        guard let nlIndex = buffer[index...].firstIndex(of: 0x0A) else { return nil }
        let lineEnd = nlIndex > index && buffer[nlIndex - 1] == 0x0D ? nlIndex - 1 : nlIndex
        return LineBreak(lineEnd: lineEnd, nextIndex: nlIndex + 1)
    }

    private func consumeLineBreak(from index: Int) -> Int? {
        guard index < buffer.count else { return nil }
        let byte = buffer[index]
        if byte == 0x0A {
            return index + 1
        }
        if byte == 0x0D {
            guard index + 1 < buffer.count else { return nil }
            guard buffer[index + 1] == 0x0A else { return nil }
            return index + 2
        }
        return nil
    }

    private func parsePathAndQuery(_ target: String) -> (String, [String: String]) {
        guard let components = URLComponents(string: "http://localhost\(target)") else {
            return (target, [:])
        }
        let path = components.path.isEmpty ? "/" : components.path
        var query: [String: String] = [:]
        for item in components.queryItems ?? [] {
            guard let value = item.value else { continue }
            if query[item.name] == nil {
                query[item.name] = value
            }
        }
        return (path, query)
    }

    private func sendResponse(_ response: CLIBridgeResponse) {
        guard !hasResponded else { return }
        hasResponded = true

        var headers = response.headers
        headers["Content-Length"] = "\(response.body.count)"
        headers["Connection"] = "close"

        var headerLines = "HTTP/1.1 \(response.statusCode) \(response.reason)\r\n"
        for (key, value) in headers {
            headerLines += "\(key): \(value)\r\n"
        }
        headerLines += "\r\n"

        var data = Data(headerLines.utf8)
        data.append(response.body)

        connection.send(content: data, completion: .contentProcessed { [weak self] _ in
            self?.finish()
        })
    }

    func cancel() {
        queue.async { [weak self] in
            self?.finish()
        }
    }

    private func finish() {
        guard !didFinish else { return }
        didFinish = true
        connection.cancel()
        onFinish?()
    }
}

private extension CLIBridgeService {
    enum CLIBridgeTagError: LocalizedError {
        case invalidTagId
        case emptyTag
        case unknownTag(String)

        var errorDescription: String? {
            switch self {
            case .invalidTagId:
                return "Invalid tagId"
            case .emptyTag:
                return "Tag is empty"
            case .unknownTag(let name):
                return "Unknown tag: \(name)"
            }
        }
    }

    static func handleRequest(
        _ request: CLIBridgeRequest,
        respond: @escaping @Sendable (CLIBridgeResponse) -> Void
    ) {
        let method = request.method.uppercased()
        let path = request.path

        switch method {
        case "GET":
            switch path {
            case "/health":
                respond(.ok("ok"))
            case "/last":
                Task {
                    let items = await DeckDataStore.shared.fetchRecentItems(limit: 1, types: [])
                    guard let item = items.first else {
                        respond(.noContent())
                        return
                    }
                    let text = item.searchText
                    if text.isEmpty {
                        respond(.noContent())
                    } else {
                        respond(.ok(text))
                    }
                }
            default:
                respond(.notFound())
            }
        case "POST":
            switch path {
            case "/clip", "/":
                Task {
                    let isPaused = await MainActor.run { ClipboardService.shared.isPaused }
                    if isPaused {
                        respond(.locked("Clipboard recording is paused"))
                        return
                    }

                    let text = String(decoding: request.body, as: UTF8.self)
                    guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                        respond(.badRequest("Empty body"))
                        return
                    }

                    let tagResult = resolveTagId(from: request.query)
                    switch tagResult {
                    case .failure(let error):
                        respond(.badRequest(error.localizedDescription))
                        return
                    case .success(let tagId):
                        let item = makeTextItem(text: text, tagId: tagId)
                        let applySmartRules = shouldApplySmartRules(from: request.query)
                        await MainActor.run {
                            if applySmartRules {
                                DeckDataStore.shared.addParsedItemWithRules(item)
                            } else {
                                DeckDataStore.shared.insertItem(item)
                            }
                        }
                        respond(.ok("ok"))
                    }
                }
            case "/ai/run":
                Task {
                    await handleAIRunRequest(request, respond: respond)
                }
            case "/ai/search":
                Task {
                    await handleAISearchRequest(request, respond: respond)
                }
            case "/ai/transform":
                Task {
                    await handleAITransformRequest(request, respond: respond)
                }
            case "/panel/toggle":
                Task { @MainActor in
                    DeckCLIBridgeActions.togglePanel()
                    respond(.ok("ok"))
                }
            case "/paste/quick":
                Task {
                    await handlePasteQuickRequest(request, respond: respond)
                }
            default:
                respond(.notFound())
            }
        default:
            respond(.methodNotAllowed(allowed: "GET, POST"))
        }
    }

    static func handlePasteQuickRequest(
        _ request: CLIBridgeRequest,
        respond: @escaping @Sendable (CLIBridgeResponse) -> Void
    ) async {
        let decodedBody: CLIBridgePasteQuickRequest? = {
            guard !request.body.isEmpty else { return nil }
            return try? JSONDecoder().decode(CLIBridgePasteQuickRequest.self, from: request.body)
        }()

        let indexFromQuery = request.query["index"].flatMap { Int($0) }
            ?? request.query["n"].flatMap { Int($0) }

        let index = decodedBody?.index ?? indexFromQuery
        guard let index, (1...9).contains(index) else {
            respond(.badRequest("index must be 1–9 (query ?index= or JSON body)"))
            return
        }

        let asPlainText: Bool = {
            if let v = decodedBody?.asPlainText { return v }
            if let s = request.query["asPlainText"] { return parseBoolQuery(s) ?? false }
            return false
        }()

        let pasteboardOnly: Bool = {
            if let v = decodedBody?.pasteboardOnly { return v }
            if let s = request.query["pasteboardOnly"] { return parseBoolQuery(s) ?? false }
            return false
        }()

        let targetBundleId: String? = {
            let d = decodedBody?.targetBundleId?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let d, !d.isEmpty { return d }
            let q = request.query["targetBundleId"]?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let q, !q.isEmpty { return q }
            return nil
        }()

        let selectedItemId: ClipboardItem.ID? = {
            if let id = decodedBody?.selectedItemId { return id }
            if let s = request.query["selectedItemId"], let v = Int64(s) { return v }
            return nil
        }()

        let result = await DeckCLIBridgeActions.quickPaste(
            index: index,
            selectedItemId: selectedItemId,
            asPlainText: asPlainText,
            pasteboardOnly: pasteboardOnly,
            targetBundleId: targetBundleId
        )

        switch result {
        case .success:
            respond(.ok("ok"))
        case .failure(let e):
            switch e {
            case .authenticationRequired:
                respond(.forbidden(e.localizedDescription))
            case .indexOutOfRange, .targetAppUnavailable:
                respond(.badRequest(e.localizedDescription))
            }
        }
    }

    static func parseBoolQuery(_ value: String) -> Bool? {
        switch value.lowercased() {
        case "1", "true", "yes", "on": return true
        case "0", "false", "no", "off": return false
        default: return nil
        }
    }

    static func handleAIRunRequest(
        _ request: CLIBridgeRequest,
        respond: @escaping @Sendable (CLIBridgeResponse) -> Void
    ) async {
        let decodedResult = decodeJSONBody(CLIBridgeAIRunRequest.self, from: request.body)
        guard let decoded = decodedResult.value else {
            if let response = decodedResult.response {
                respond(response)
            } else {
                respond(.badRequest("Invalid JSON body"))
            }
            return
        }

        guard let prompt = normalizedNonEmpty(decoded.prompt) else {
            respond(.badRequest("prompt 不能为空"))
            return
        }

        let userText = composeAIRunInput(
            prompt: prompt,
            text: decoded.text,
            intent: decoded.intent,
            provider: decoded.provider
        )

        do {
            let ai = try await executeAI(userText: userText, attachmentText: decoded.attachment)
            var savedItemId: Int64?

            if decoded.autoSave == true {
                guard let textToSave = normalizedNonEmpty(ai.assistantText) else {
                    respond(.badRequest("AI 返回为空，无法保存"))
                    return
                }
                let saveResult = await saveAIOutputText(
                    textToSave,
                    tagId: decoded.tagId ?? -1,
                    sourcePath: "cli://localhost/ai/run"
                )
                if let response = saveResult.response {
                    respond(response)
                    return
                }
                savedItemId = saveResult.value?.id
            }

            let payload = CLIBridgeAIResponsePayload(
                ok: true,
                endpoint: "ai/run",
                conversationId: ai.conversationId.uuidString,
                text: ai.assistantText,
                toolCalls: summarizeToolCalls(ai.toolCalls),
                searchResult: nil,
                pluginId: nil,
                pluginOutput: nil,
                templateId: nil,
                savedItemId: savedItemId,
                warning: nil
            )
            respondJSON(payload, respond: respond)
        } catch {
            respond(.internalServerError(error.localizedDescription))
        }
    }

    static func handleAISearchRequest(
        _ request: CLIBridgeRequest,
        respond: @escaping @Sendable (CLIBridgeResponse) -> Void
    ) async {
        let decodedResult = decodeJSONBody(CLIBridgeAISearchRequest.self, from: request.body)
        guard let decoded = decodedResult.value else {
            if let response = decodedResult.response {
                respond(response)
            } else {
                respond(.badRequest("Invalid JSON body"))
            }
            return
        }

        guard let prompt = normalizedNonEmpty(decoded.prompt) else {
            respond(.badRequest("prompt 不能为空"))
            return
        }
        guard let query = normalizedNonEmpty(decoded.query) else {
            respond(.badRequest("query 不能为空"))
            return
        }
        guard let mode = normalizedSearchMode(decoded.mode) else {
            respond(.badRequest("mode 无效，只支持 auto/exact/fuzzy/regex/mixed/semantic"))
            return
        }

        let limit = max(1, min(decoded.limit ?? 10, 50))
        let userText = composeAISearchInput(prompt: prompt, query: query, mode: mode, limit: limit)

        do {
            let ai = try await executeAI(userText: userText, attachmentText: nil)
            let searchResult = latestSearchResult(from: ai.toolCalls)
            let warning = searchResult == nil ? "AI 本次未返回 search_clipboard 工具结果" : nil

            let payload = CLIBridgeAIResponsePayload(
                ok: true,
                endpoint: "ai/search",
                conversationId: ai.conversationId.uuidString,
                text: ai.assistantText,
                toolCalls: summarizeToolCalls(ai.toolCalls),
                searchResult: searchResult,
                pluginId: nil,
                pluginOutput: nil,
                templateId: nil,
                savedItemId: nil,
                warning: warning
            )
            respondJSON(payload, respond: respond)
        } catch {
            respond(.internalServerError(error.localizedDescription))
        }
    }

    static func handleAITransformRequest(
        _ request: CLIBridgeRequest,
        respond: @escaping @Sendable (CLIBridgeResponse) -> Void
    ) async {
        let decodedResult = decodeJSONBody(CLIBridgeAITransformRequest.self, from: request.body)
        guard let decoded = decodedResult.value else {
            if let response = decodedResult.response {
                respond(response)
            } else {
                respond(.badRequest("Invalid JSON body"))
            }
            return
        }

        guard let prompt = normalizedNonEmpty(decoded.prompt) else {
            respond(.badRequest("prompt 不能为空"))
            return
        }
        guard let sourceText = normalizedNonEmpty(decoded.text) else {
            respond(.badRequest("text 不能为空"))
            return
        }

        let pluginId = normalizedNonEmpty(decoded.pluginId)
        let templateId = normalizedNonEmpty(decoded.templateId)

        var workingText = sourceText
        var pluginOutput: String?
        if let pluginId {
            let pluginResult = await ScriptPluginService.shared.executeTransformAsync(
                pluginId: pluginId,
                input: sourceText
            )
            guard pluginResult.success else {
                let message = pluginResult.error?.trimmingCharacters(in: .whitespacesAndNewlines)
                respond(.badRequest("插件执行失败：\(message?.isEmpty == false ? message! : "未知错误")"))
                return
            }
            guard let pluginText = normalizedNonEmpty(pluginResult.output) else {
                respond(.badRequest("插件执行成功，但输出为空"))
                return
            }
            pluginOutput = pluginText
            workingText = pluginText
        }

        let userText = composeAITransformInput(
            prompt: prompt,
            sourceText: sourceText,
            workingText: workingText,
            pluginId: pluginId,
            templateId: templateId
        )

        do {
            let ai = try await executeAI(userText: userText, attachmentText: nil)
            var savedItemId: Int64?

            if decoded.autoSave == true {
                guard let textToSave = normalizedNonEmpty(ai.assistantText) else {
                    respond(.badRequest("AI 返回为空，无法保存"))
                    return
                }
                let saveResult = await saveAIOutputText(
                    textToSave,
                    tagId: decoded.tagId ?? -1,
                    sourcePath: "cli://localhost/ai/transform"
                )
                if let response = saveResult.response {
                    respond(response)
                    return
                }
                savedItemId = saveResult.value?.id
            }

            let payload = CLIBridgeAIResponsePayload(
                ok: true,
                endpoint: "ai/transform",
                conversationId: ai.conversationId.uuidString,
                text: ai.assistantText,
                toolCalls: summarizeToolCalls(ai.toolCalls),
                searchResult: nil,
                pluginId: pluginId,
                pluginOutput: pluginOutput,
                templateId: templateId,
                savedItemId: savedItemId,
                warning: nil
            )
            respondJSON(payload, respond: respond)
        } catch {
            respond(.internalServerError(error.localizedDescription))
        }
    }

    static func decodeJSONBody<T: Decodable>(
        _ type: T.Type,
        from body: Data
    ) -> (value: T?, response: CLIBridgeResponse?) {
        guard !body.isEmpty else { return (nil, .badRequest("Empty body")) }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        do {
            return (try decoder.decode(type, from: body), nil)
        } catch {
            return (nil, .badRequest("Invalid JSON body: \(error.localizedDescription)"))
        }
    }

    static func normalizedNonEmpty(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static func normalizedSearchMode(_ rawMode: String?) -> String? {
        guard let rawMode = normalizedNonEmpty(rawMode) else { return "auto" }
        let normalized = rawMode.lowercased()
        let allowed = Set(["auto", "exact", "fuzzy", "regex", "mixed", "semantic"])
        return allowed.contains(normalized) ? normalized : nil
    }

    static func composeAIRunInput(
        prompt: String,
        text: String?,
        intent: String?,
        provider: String?
    ) -> String {
        var sections: [String] = [
            "External request prompt:\n\(prompt)"
        ]

        if let intent = normalizedNonEmpty(intent) {
            sections.append("Intent: \(intent)")
        }
        if let provider = normalizedNonEmpty(provider) {
            sections.append("Provider preference (reference only): \(provider)")
        }
        if let text = normalizedNonEmpty(text) {
            sections.append("Input text:\n\(text)")
        }
        sections.append("Please return the final actionable result directly.")

        return sections.joined(separator: "\n\n")
    }

    static func composeAISearchInput(
        prompt: String,
        query: String,
        mode: String,
        limit: Int
    ) -> String {
        """
        External request prompt:
        \(prompt)

        Complete one clipboard search and follow these rules strictly:
        1. You must call the search_clipboard tool.
        2. Use fixed tool parameters: query=\(query), mode=\(mode), limit=\(limit).
        3. Output a short conclusion first, then list key item_id values.
        """
    }

    static func composeAITransformInput(
        prompt: String,
        sourceText: String,
        workingText: String,
        pluginId: String?,
        templateId: String?
    ) -> String {
        var sections: [String] = [
            "External request prompt:\n\(prompt)",
            "Original text:\n\(sourceText)"
        ]

        if let pluginId {
            sections.append("Plugin executed before AI: \(pluginId)")
            sections.append("Plugin output:\n\(workingText)")
        } else {
            sections.append("Text to process:\n\(workingText)")
        }

        if let templateId {
            sections.append("Template ID: \(templateId)")
        }

        sections.append("Please produce the final transformed output based on the content above.")
        return sections.joined(separator: "\n\n")
    }

    static func executeAI(
        userText: String,
        attachmentText: String?
    ) async throws -> CLIBridgeAIExecutionSummary {
        let attachment: AIMessageAttachment?
        if let attachmentText = normalizedNonEmpty(attachmentText) {
            let preview = attachmentText.count > 80 ? String(attachmentText.prefix(80)) : attachmentText
            attachment = AIMessageAttachment(
                type: .text,
                displayText: preview,
                fullContent: attachmentText,
                ocrText: nil,
                sourceItemId: nil
            )
        } else {
            attachment = nil
        }

        let (conversation, stream) = try await AIService.shared.sendUserMessage(
            text: userText,
            attachment: attachment,
            in: nil
        )

        var streamedText = ""
        var doneMessage: AIMessage?
        var toolCalls: [AIToolCall] = []
        var streamError: Error?

        for try await event in stream {
            switch event {
            case .textDelta(let delta):
                streamedText.append(delta)
            case .toolCall(let call):
                toolCalls.append(call)
            case .conversationUpdated:
                continue
            case .compacting, .compactCompleted:
                continue
            case .done(let message):
                doneMessage = message
            case .error(let error):
                streamError = error
            }
        }

        let finalText: String
        if !streamedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            finalText = streamedText
        } else if let doneText = doneMessage?.content.text {
            finalText = doneText
        } else {
            finalText = ""
        }

        if let streamError,
           finalText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw streamError
        }

        return CLIBridgeAIExecutionSummary(
            conversationId: conversation.id,
            assistantText: finalText,
            toolCalls: toolCalls
        )
    }

    static func summarizeToolCalls(_ calls: [AIToolCall]) -> [CLIBridgeAIToolCallSummary] {
        calls.map {
            CLIBridgeAIToolCallSummary(
                id: $0.id,
                tool: $0.tool,
                parameters: $0.parameters,
                result: $0.result,
                approved: $0.approved
            )
        }
    }

    static func latestSearchResult(from calls: [AIToolCall]) -> AIJSONValue? {
        for call in calls.reversed() where call.tool == "search_clipboard" {
            if let result = call.result {
                return result
            }
        }
        return nil
    }

    static func respondJSON<T: Encodable>(
        _ payload: T,
        respond: @escaping @Sendable (CLIBridgeResponse) -> Void
    ) {
        let encoder = JSONEncoder()
        do {
            let data = try encoder.encode(payload)
            if data.count > CLIBridgeService.maxResponseBytes {
                respond(.payloadTooLarge())
            } else {
                respond(.okData(data))
            }
        } catch {
            respond(.internalServerError("JSON encode failed: \(error.localizedDescription)"))
        }
    }

    static func saveAIOutputText(
        _ text: String,
        tagId: Int,
        sourcePath: String
    ) async -> (value: ClipboardItem?, response: CLIBridgeResponse?) {
        let isPaused = await MainActor.run { ClipboardService.shared.isPaused }
        guard !isPaused else {
            return (nil, .locked("Clipboard recording is paused"))
        }

        let saved: ClipboardItem = await withCheckedContinuation { continuation in
            Task { @MainActor in
                let item = makeTextItem(
                    text: text,
                    tagId: tagId,
                    appPath: sourcePath,
                    appName: "CLI Bridge AI"
                )
                DeckDataStore.shared.insertItem(item) { savedItem in
                    continuation.resume(returning: savedItem)
                }
            }
        }

        return (saved, nil)
    }

    static func resolveTagId(from query: [String: String]) -> Result<Int, CLIBridgeTagError> {
        if let tagIdValue = query["tagId"] ?? query["tag_id"],
           !tagIdValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard let tagId = Int(tagIdValue) else {
                return .failure(.invalidTagId)
            }
            return .success(tagId)
        }

        if let tagValue = query["tag"] {
            let trimmed = tagValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return .failure(.emptyTag) }
            if let tagId = Int(trimmed) { return .success(tagId) }

            let allTags = DeckTag.systemTags + DeckUserDefaults.userTags
            if let tag = allTags.first(where: { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }) {
                return .success(tag.id)
            }
            return .failure(.unknownTag(trimmed))
        }

        return .success(-1)
    }

    static func shouldApplySmartRules(from query: [String: String]) -> Bool {
        if let rawMode = parseBool(query["raw"]) {
            return !rawMode
        }

        let keys = ["rules", "smartRules", "smart_rules", "applyRules", "apply_rules"]
        for key in keys {
            if let value = parseBool(query[key]) {
                return value
            }
        }

        return true
    }

    static func parseBool(_ value: String?) -> Bool? {
        guard let value else { return nil }
        let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalized.isEmpty else { return nil }
        switch normalized {
        case "1", "true", "yes", "on":
            return true
        case "0", "false", "no", "off":
            return false
        default:
            return nil
        }
    }

    static func makeTextItem(
        text: String,
        tagId: Int,
        appPath: String = "cli://localhost",
        appName: String = "CLI Bridge"
    ) -> ClipboardItem {
        let previewText = text.count > 250 ? String(text.prefix(250)) : text
        let previewData = previewText.data(using: .utf8)
        let contentLength = text.utf16.count
        let data = text.data(using: .utf8) ?? Data()

        return ClipboardItem(
            pasteboardType: .string,
            data: data,
            previewData: previewData,
            timestamp: Int64(Date().timeIntervalSince1970),
            appPath: appPath,
            appName: appName,
            searchText: text,
            contentLength: contentLength,
            tagId: tagId
        )
    }
}
