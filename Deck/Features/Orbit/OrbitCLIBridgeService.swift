// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Local HTTP bridge for Orbit clipboard access
// Automation that matches the panel (paste by history index, panel switching, etc.) should use the main CLI Bridge (`CLIBridgeService`) and
// `DeckCLIBridgeActions`; this service keeps `/orbit/*` and token auth for Orbit integration.

import AppKit
import Foundation
import Network
import Security
import os.lock

@Observable
final class OrbitCLIBridgeService {
    static let shared = OrbitCLIBridgeService()

    private nonisolated static let orbitBundleIdentifier = "com.yuzeguitar.Orbit"
    private nonisolated static let orbitTeamIdentifier = "9A3Z3BZGG8"
    private static let port: NWEndpoint.Port = 53129
    private static let maxHeaderBytes = 32 * 1024
    private static let maxBodyBytes = 10 * 1024 * 1024
    private static let maxResponseBytes = 20 * 1024 * 1024
    private static let rateLimiter = OrbitCLIRateLimiter(maxRequests: 60, per: 1.0)
    private static var inFlightAuthTask: Task<Bool, Never>?
    private static var mutationRetryGrant: OrbitMutationRetryGrant?
    private nonisolated static let mutationAuthGeneration = OSAllocatedUnfairLock(initialState: UUID())
    private static var mutationAuthState = (
        DeckUserDefaults.securityModeEnabled,
        DeckUserDefaults.authEveryTime,
        SecurityService.authenticationResetGeneration
    )

    private nonisolated static var mutationAuthorization: (orbit: UUID, session: UInt64) {
        (mutationAuthGeneration.withLock { $0 }, SecurityService.authenticationResetGeneration)
    }

    @ObservationIgnored
    private let ioQueue = DispatchQueue(label: "deck.orbit.bridge", qos: .utility)

    @ObservationIgnored
    private var orbitWorkspaceObservers: [NSObjectProtocol] = []
    @ObservationIgnored
    private var isMonitoringOrbit = false
    @ObservationIgnored
    private var authSettingsObserver: NSObjectProtocol?
    @ObservationIgnored
    private var listener: NWListener?
    @ObservationIgnored
    private var activeConnections: [UUID: OrbitCLIBridgeConnection] = [:]

    private(set) var isListening = false
    private(set) var lastError: String?

    private init() {}

    func startMonitoringOrbit() {
        guard !isMonitoringOrbit else { return }
        isMonitoringOrbit = true
        let center = NSWorkspace.shared.notificationCenter
        let handler: @Sendable (Notification) -> Void = { [weak self] notification in
            guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.bundleIdentifier == Self.orbitBundleIdentifier else { return }
            MainActor.assumeIsolated { self?.updateListenerForOrbit() }
        }
        orbitWorkspaceObservers = [
            center.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main, using: handler),
            center.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main, using: handler)
        ]
        updateListenerForOrbit()
    }

    func stopMonitoringOrbit() {
        isMonitoringOrbit = false
        let center = NSWorkspace.shared.notificationCenter
        orbitWorkspaceObservers.forEach(center.removeObserver)
        orbitWorkspaceObservers.removeAll()
        removeAuthSettingsObserver()
        stop()
    }

    private func installAuthSettingsObserverIfNeeded() {
        guard authSettingsObserver == nil else { return }
        authSettingsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: UserDefaults.standard,
            queue: .main
        ) { _ in MainActor.assumeIsolated { Self.refreshMutationAuthState() } }
    }

    private func removeAuthSettingsObserver() {
        if let authSettingsObserver {
            NotificationCenter.default.removeObserver(authSettingsObserver)
            self.authSettingsObserver = nil
        }
    }

    private func updateListenerForOrbit() {
        guard isMonitoringOrbit else { return }
        let isOrbitRunning = NSRunningApplication.runningApplications(withBundleIdentifier: Self.orbitBundleIdentifier)
            .contains { !$0.isTerminated && Self.isTrustedOrbitApplication($0) }
        if isOrbitRunning {
            installAuthSettingsObserverIfNeeded()
            start()
        } else {
            removeAuthSettingsObserver()
            stop()
        }
    }

    private static func isTrustedOrbitApplication(_ app: NSRunningApplication) -> Bool {
        #if DEBUG
        return true
        #else
        var code: SecCode?
        let attrs: [CFString: Any] = [kSecGuestAttributePid: app.processIdentifier]
        guard SecCodeCopyGuestWithAttributes(nil, attrs as CFDictionary, SecCSFlags(), &code) == errSecSuccess,
              let code else {
            return false
        }
        var requirement: SecRequirement?
        let reqString = "anchor apple generic and identifier \"\(orbitBundleIdentifier)\" and certificate leaf[subject.OU] = \"\(orbitTeamIdentifier)\""
        guard SecRequirementCreateWithString(reqString as CFString, SecCSFlags(), &requirement) == errSecSuccess,
              let requirement else {
            return false
        }
        return SecCodeCheckValidity(code, SecCSFlags(), requirement) == errSecSuccess
        #endif
    }

    private func start() {
        guard listener == nil else { return }

        do {
            let parameters = NWParameters.tcp
            parameters.allowLocalEndpointReuse = true
            parameters.requiredInterfaceType = .loopback
            parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: Self.port)

            let listener = try NWListener(using: parameters)
            listener.newConnectionHandler = Self.makeNewConnectionHandler(for: self, listener: listener)
            listener.stateUpdateHandler = Self.makeStateUpdateHandler(for: self, listener: listener)
            OrbitBridgeAuth.ensureTokenReady()
            self.listener = listener
            listener.start(queue: ioQueue)
        } catch {
            log.error("Orbit CLI bridge failed to start: \(error)")
            lastError = error.localizedDescription
        }
    }

    private func stop() {
        let previousListener = listener
        listener = nil
        isListening = false
        previousListener?.cancel()
        for connection in activeConnections.values {
            connection.cancel()
        }
        activeConnections.removeAll()
        Self.resetMutationAuthorization()
    }

    private static func refreshMutationAuthState() {
        let state = (
            DeckUserDefaults.securityModeEnabled,
            DeckUserDefaults.authEveryTime,
            SecurityService.authenticationResetGeneration
        )
        guard state != mutationAuthState else { return }
        mutationAuthState = state
        resetMutationAuthorization()
    }

    private static func resetMutationAuthorization() {
        mutationRetryGrant = nil
        mutationAuthGeneration.withLock { $0 = UUID() }
    }

    private nonisolated static func makeNewConnectionHandler(
        for service: OrbitCLIBridgeService,
        listener: NWListener
    ) -> @Sendable (NWConnection) -> Void {
        { [weak service, weak listener] connection in
            let lifetime = OrbitRequestLifetime(acceptedAt: .now)
            Task { @MainActor in
                guard let service, let listener, service.listener === listener else {
                    connection.cancel()
                    return
                }
                service.handleConnection(connection, lifetime: lifetime)
            }
        }
    }

    private nonisolated static func makeStateUpdateHandler(
        for service: OrbitCLIBridgeService,
        listener: NWListener
    ) -> @Sendable (NWListener.State) -> Void {
        { [weak service, weak listener] state in
            Task { @MainActor in
                guard let service, let listener, service.listener === listener else { return }
                service.handleListenerState(state)
            }
        }
    }

    private func handleListenerState(_ state: NWListener.State) {
        switch state {
        case .ready:
            log.info("Orbit CLI bridge listening on 127.0.0.1:\(Self.port.rawValue)")
            isListening = true
            lastError = nil
        case .failed(let error):
            log.error("Orbit CLI bridge listener failed: \(error)")
            lastError = error.localizedDescription
            stop()
        case .cancelled:
            stop()
        default:
            break
        }
    }

    private func handleConnection(_ connection: NWConnection, lifetime: OrbitRequestLifetime) {
        guard case let .hostPort(host, _) = connection.endpoint,
              Self.isLoopbackHost(host) else {
            connection.cancel()
            return
        }

        let connectionId = UUID()
        let handler = OrbitCLIBridgeConnection(
            connection: connection,
            queue: ioQueue,
            lifetime: lifetime,
            maxHeaderBytes: Self.maxHeaderBytes,
            maxBodyBytes: Self.maxBodyBytes,
            requestHandler: { [weak self] request, respond in
                Task { @MainActor in
                    guard self?.activeConnections[connectionId] != nil else { return }
                    Self.handleRequest(request, lifetime: lifetime, respond: respond)
                }
            },
            onFinish: { [weak self] in
                Task { @MainActor in
                    self?.activeConnections.removeValue(forKey: connectionId)
                }
            }
        )
        activeConnections[connectionId] = handler
        handler.start()
    }

    private static func isLoopbackHost(_ host: NWEndpoint.Host) -> Bool {
        let value = host.debugDescription.lowercased()
        return value == "127.0.0.1" || value == "::1" || value == "localhost"
    }
}

nonisolated private struct OrbitCLIBridgeRequest: Sendable {
    let method: String
    let path: String
    let query: [String: String]
    let headers: [String: String]
    let body: Data
}

nonisolated private struct OrbitCLIBridgeResponse: Sendable {
    let statusCode: Int
    let reason: String
    let headers: [String: String]
    let body: Data

    static func ok(_ body: String, contentType: String = "text/plain; charset=utf-8") -> OrbitCLIBridgeResponse {
        OrbitCLIBridgeResponse(
            statusCode: 200,
            reason: "OK",
            headers: ["Content-Type": contentType],
            body: Data(body.utf8)
        )
    }

    static func okData(_ body: Data, contentType: String = "application/json; charset=utf-8") -> OrbitCLIBridgeResponse {
        OrbitCLIBridgeResponse(
            statusCode: 200,
            reason: "OK",
            headers: ["Content-Type": contentType],
            body: body
        )
    }

    static func badRequest(_ message: String) -> OrbitCLIBridgeResponse {
        OrbitCLIBridgeResponse(
            statusCode: 400,
            reason: "Bad Request",
            headers: ["Content-Type": "text/plain; charset=utf-8"],
            body: Data(message.utf8)
        )
    }

    static func unauthorized(_ message: String) -> OrbitCLIBridgeResponse {
        OrbitCLIBridgeResponse(
            statusCode: 401,
            reason: "Unauthorized",
            headers: [
                "Content-Type": "text/plain; charset=utf-8",
                "WWW-Authenticate": #"OrbitToken realm="Deck""#
            ],
            body: Data(message.utf8)
        )
    }

    static func expiredMutation() -> OrbitCLIBridgeResponse {
        forbidden("Orbit's request expired. Retry the action after authenticating in Deck.")
    }

    static func forbidden(_ message: String) -> OrbitCLIBridgeResponse {
        OrbitCLIBridgeResponse(
            statusCode: 403,
            reason: "Forbidden",
            headers: ["Content-Type": "text/plain; charset=utf-8"],
            body: Data(message.utf8)
        )
    }

    static func notFound() -> OrbitCLIBridgeResponse {
        OrbitCLIBridgeResponse(
            statusCode: 404,
            reason: "Not Found",
            headers: ["Content-Type": "text/plain; charset=utf-8"],
            body: Data("Not Found".utf8)
        )
    }

    static func methodNotAllowed(allowed: String) -> OrbitCLIBridgeResponse {
        OrbitCLIBridgeResponse(
            statusCode: 405,
            reason: "Method Not Allowed",
            headers: [
                "Content-Type": "text/plain; charset=utf-8",
                "Allow": allowed
            ],
            body: Data("Method Not Allowed".utf8)
        )
    }

    static func payloadTooLarge() -> OrbitCLIBridgeResponse {
        OrbitCLIBridgeResponse(
            statusCode: 413,
            reason: "Payload Too Large",
            headers: ["Content-Type": "text/plain; charset=utf-8"],
            body: Data("Payload Too Large".utf8)
        )
    }

    static func tooManyRequests() -> OrbitCLIBridgeResponse {
        OrbitCLIBridgeResponse(
            statusCode: 429,
            reason: "Too Many Requests",
            headers: ["Content-Type": "text/plain; charset=utf-8"],
            body: Data("Too Many Requests".utf8)
        )
    }
}

private final class OrbitCLIRateLimiter: @unchecked Sendable {
    private let maxRequests: Int
    private let window: TimeInterval
    private let lock = NSLock()
    private var windowStart = Date()
    private var count = 0

    init(maxRequests: Int, per window: TimeInterval) {
        self.maxRequests = maxRequests
        self.window = window
    }

    func allow() -> Bool {
        let now = Date()
        lock.lock()
        defer { lock.unlock() }
        if now.timeIntervalSince(windowStart) >= window {
            windowStart = now
            count = 0
        }
        if count >= maxRequests {
            return false
        }
        count += 1
        return true
    }
}

nonisolated private final class OrbitCLIBridgeConnection: @unchecked Sendable {
    private enum ParseResult {
        case needMore
        case request(OrbitCLIBridgeRequest)
        case invalid(OrbitCLIBridgeResponse)
    }

    private struct LineBreak {
        let lineEnd: Int
        let nextIndex: Int
    }

    private let connection: NWConnection
    private let queue: DispatchQueue
    private let lifetime: OrbitRequestLifetime
    private let maxHeaderBytes: Int
    private let maxBodyBytes: Int
    private let requestHandler: @Sendable (OrbitCLIBridgeRequest, @escaping @Sendable (OrbitCLIBridgeResponse) -> Void) -> Void
    private let onFinish: (@Sendable () -> Void)?
    private var buffer = Data()
    private var hasResponded = false
    private var didFinish = false

    init(
        connection: NWConnection,
        queue: DispatchQueue,
        lifetime: OrbitRequestLifetime,
        maxHeaderBytes: Int,
        maxBodyBytes: Int,
        requestHandler: @escaping @Sendable (OrbitCLIBridgeRequest, @escaping @Sendable (OrbitCLIBridgeResponse) -> Void) -> Void,
        onFinish: (@Sendable () -> Void)? = nil
    ) {
        self.connection = connection
        self.queue = queue
        self.lifetime = lifetime
        self.maxHeaderBytes = maxHeaderBytes
        self.maxBodyBytes = maxBodyBytes
        self.requestHandler = requestHandler
        self.onFinish = onFinish
    }

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled:
                self?.finish()
            default:
                break
            }
        }
        connection.start(queue: queue)
        receive()
    }

    func cancel() {
        lifetime.close()
        connection.cancel()
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else { return }

            if let data {
                buffer.append(data)
            }

            if let error {
                log.debug("Orbit CLI bridge connection error: \(error)")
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
                if isComplete {
                    lifetime.close()
                } else if request.method.uppercased() == "POST" {
                    observePeerWhileHandlingRequest()
                }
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

    private func observePeerWhileHandlingRequest() {
        // Keep a receive pending after parsing so an abandoned POST invalidates its write permission.
        // This bridge handles one HTTP request per connection.
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1) { [weak self] _, _, _, _ in
            self?.lifetime.close()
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
            let request = OrbitCLIBridgeRequest(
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
        case invalid(OrbitCLIBridgeResponse)
    }

    private func parseBody(from bodyStart: Int, headers: [String: String]) -> BodyParseResult {
        let contentLength = headers["content-length"].flatMap { Int($0) } ?? 0
        if contentLength < 0 || contentLength > maxBodyBytes {
            return .invalid(.payloadTooLarge())
        }

        let expectedLength = bodyStart + contentLength
        guard buffer.count >= expectedLength else {
            return .needMore
        }
        let body = buffer.subdata(in: bodyStart..<expectedLength)
        buffer.removeSubrange(0..<expectedLength)
        return .body(body)
    }

    private func headerDelimiter(in data: Data) -> (headerEnd: Int, bodyStart: Int)? {
        let pattern = [UInt8]("\r\n\r\n".utf8)
        guard let range = data.range(of: Data(pattern)) else { return nil }
        let headerEnd = range.lowerBound
        let bodyStart = range.upperBound
        return (headerEnd, bodyStart)
    }

    private func parsePathAndQuery(_ target: String) -> (String, [String: String]) {
        guard let url = URL(string: target, relativeTo: nil) else {
            return (target, [:])
        }
        let path = url.path.isEmpty ? "/" : url.path
        var query: [String: String] = [:]
        if let components = URLComponents(string: target),
           let items = components.queryItems {
            for item in items {
                if let value = item.value {
                    query[item.name] = value
                }
            }
        }
        return (path, query)
    }

    private func sendResponse(_ response: OrbitCLIBridgeResponse) {
        guard !didFinish, !hasResponded else { return }
        hasResponded = true

        let headerLines = [
            "HTTP/1.1 \(response.statusCode) \(response.reason)",
            "Connection: close",
            "Content-Length: \(response.body.count)"
        ] + response.headers.map { "\($0): \($1)" } + ["", ""]

        var data = Data(headerLines.joined(separator: "\r\n").utf8)
        data.append(response.body)

        connection.send(content: data, completion: .contentProcessed { [weak self] _ in
            self?.finish()
        })
    }

    private func finish() {
        guard !didFinish else { return }
        didFinish = true
        lifetime.close()
        connection.cancel()
        onFinish?()
    }
}

private struct OrbitClipboardSummary: Codable {
    let uniqueId: String
    let itemType: String
    let pasteboardType: String
    let title: String
    let subtitle: String?
    let previewText: String?
    let previewImageData: Data?
    let timestamp: Int64
    let appName: String
    let appPath: String
    let filePaths: [String]?
    let urlString: String?
    let isTemporary: Bool
}

private struct OrbitClipboardPayload: Codable {
    let uniqueId: String
    let itemType: String
    let pasteboardType: String
    let text: String?
    let urlString: String?
    let filePaths: [String]?
    let imageData: Data?
}

private struct OrbitDeleteRequest: Codable {
    let uniqueIds: [String]
}

private struct OrbitCopyRequest: Codable {
    let uniqueId: String
}

private extension OrbitCLIBridgeService {
    /// Enforces Security Mode authentication for Orbit history/mutation routes (CLI-01).
    /// Deduplicates concurrent auth prompts while each mutation checks its own request lifetime.
    private static func requireOrbitAccess() async -> Bool {
        guard DeckUserDefaults.securityModeEnabled else { return true }
        if SecurityService.shared.isRecentlyAuthenticated { return true }
        let generation = SecurityService.authenticationResetGeneration
        let task: Task<Bool, Never>
        if let existing = inFlightAuthTask {
            task = existing
        } else {
            task = Task { @MainActor in
                defer { inFlightAuthTask = nil }
                guard generation == SecurityService.authenticationResetGeneration else { return false }
                let approved = await SecurityService.shared.authenticate(
                    reason: NSLocalizedString(
                        "验证身份以允许 Orbit 访问剪贴板历史",
                        comment: "Orbit bridge authentication reason"
                    )
                )
                return approved && generation == SecurityService.authenticationResetGeneration
            }
            inFlightAuthTask = task
        }
        let approved = await task.value
        return approved && generation == SecurityService.authenticationResetGeneration
    }

    private static func authorizeOrbitMutation(
        _ action: OrbitMutationRetryGrant.Action,
        lifetime: OrbitRequestLifetime,
        respond: @escaping @Sendable (OrbitCLIBridgeResponse) -> Void
    ) async -> (orbit: UUID, session: UInt64)? {
        guard lifetime.isOpen() else {
            respond(.expiredMutation())
            return nil
        }

        refreshMutationAuthState()
        let generation = mutationAuthorization
        let requiresFreshAuth = DeckUserDefaults.securityModeEnabled && DeckUserDefaults.authEveryTime
        if requiresFreshAuth {
            if mutationRetryGrant?.consume(for: action, request: lifetime) == true {
                mutationRetryGrant = nil
                return generation
            }
            // Only the mutation that started a fresh prompt can earn permission to retry.
            guard inFlightAuthTask == nil else {
                respond(.forbidden("Complete authentication in Deck, then retry the action in Orbit."))
                return nil
            }
            mutationRetryGrant = nil
        }

        guard await requireOrbitAccess() else {
            respond(.unauthorized("Authentication required"))
            return nil
        }
        refreshMutationAuthState()
        guard generation == mutationAuthorization else {
            respond(.expiredMutation())
            return nil
        }
        guard lifetime.isOpen() else {
            if requiresFreshAuth {
                mutationRetryGrant = OrbitMutationRetryGrant(for: action, expiredRequest: lifetime)
            }
            respond(.expiredMutation())
            return nil
        }
        return generation
    }

    static func handleRequest(
        _ request: OrbitCLIBridgeRequest,
        lifetime: OrbitRequestLifetime,
        respond: @escaping @Sendable (OrbitCLIBridgeResponse) -> Void
    ) {
        guard OrbitBridgeAuth.authorize(headers: request.headers) else {
            respond(.unauthorized("Unauthorized"))
            return
        }
        guard OrbitCLIBridgeService.rateLimiter.allow() else {
            respond(.tooManyRequests())
            return
        }

        let method = request.method.uppercased()
        let path = request.path

        switch method {
        case "GET":
            switch path {
            case "/orbit/health":
                respond(.ok("ok"))
            case "/orbit/recent":
                let limit = request.query["limit"].flatMap { Int($0) } ?? 9
                let clamped = max(1, min(limit, 50))
                Task {
                    guard await requireOrbitAccess() else {
                        respond(.unauthorized("Authentication required"))
                        return
                    }
                    let items = await DeckDataStore.shared.fetchRecentItems(limit: clamped, types: [])
                    let summaries = items.map { summarize(item: $0) }
                    respondJSON(summaries, respond: respond)
                }
            case "/orbit/item":
                guard let uniqueId = request.query["uniqueId"] ?? request.query["id"] else {
                    respond(.badRequest("Missing uniqueId"))
                    return
                }
                let trimmed = uniqueId.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else {
                    respond(.badRequest("Empty uniqueId"))
                    return
                }
                Task {
                    guard await requireOrbitAccess() else {
                        respond(.unauthorized("Authentication required"))
                        return
                    }
                    guard let item = await DeckDataStore.shared.fetchItem(uniqueId: trimmed, loadFullData: true) else {
                        respond(.badRequest("Item not found"))
                        return
                    }
                    let payload = payload(from: item)
                    respondJSON(payload, respond: respond)
                }
            default:
                respond(.notFound())
            }
        case "POST":
            switch path {
            case "/orbit/delete":
                let ids = decodeDeleteIds(from: request.body)
                guard !ids.isEmpty else {
                    respond(.badRequest("Empty uniqueIds"))
                    return
                }
                Task {
                    guard let generation = await authorizeOrbitMutation(.delete(ids), lifetime: lifetime, respond: respond) else {
                        return
                    }
                    let canBeginDeletion: @Sendable () -> Bool = {
                        lifetime.isOpen() && generation == Self.mutationAuthorization
                    }
                    for id in ids {
                        refreshMutationAuthState()
                        guard canBeginDeletion() else {
                            respond(.expiredMutation())
                            return
                        }
                        let deleted = await DeckDataStore.shared.deleteItemByUniqueId(
                            id,
                            canBeginDeletion: canBeginDeletion
                        )
                        if !deleted, !canBeginDeletion() {
                            respond(.expiredMutation())
                            return
                        }
                    }
                    respond(.ok("{\"success\":true}", contentType: "application/json; charset=utf-8"))
                }
            case "/orbit/copy":
                guard let uniqueId = decodeCopyId(from: request.body) else {
                    respond(.badRequest("Empty uniqueId"))
                    return
                }
                let trimmed = uniqueId.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else {
                    respond(.badRequest("Empty uniqueId"))
                    return
                }
                Task {
                    guard let generation = await authorizeOrbitMutation(.copy(trimmed), lifetime: lifetime, respond: respond) else {
                        return
                    }
                    guard let item = await DeckDataStore.shared.fetchItem(uniqueId: trimmed, loadFullData: true) else {
                        respond(.badRequest("Item not found"))
                        return
                    }
                    refreshMutationAuthState()
                    guard lifetime.isOpen(), generation == mutationAuthorization else {
                        respond(.expiredMutation())
                        return
                    }
                    _ = ClipboardService.shared.paste(item, asPlainText: false)
                    respond(.ok("{\"success\":true}", contentType: "application/json; charset=utf-8"))
                }
            default:
                respond(.notFound())
            }
        default:
            respond(.methodNotAllowed(allowed: "GET, POST"))
        }
    }

    static func decodeDeleteIds(from body: Data) -> [String] {
        guard !body.isEmpty else { return [] }
        if let request = try? JSONDecoder().decode(OrbitDeleteRequest.self, from: body) {
            return request.uniqueIds
        }
        if let ids = try? JSONDecoder().decode([String].self, from: body) {
            return ids
        }
        return []
    }

    static func decodeCopyId(from body: Data) -> String? {
        guard !body.isEmpty else { return nil }
        if let request = try? JSONDecoder().decode(OrbitCopyRequest.self, from: body) {
            return request.uniqueId
        }
        if let id = String(data: body, encoding: .utf8) {
            return id
        }
        return nil
    }

    static func respondJSON<T: Encodable>(
        _ payload: T,
        respond: @escaping @Sendable (OrbitCLIBridgeResponse) -> Void
    ) {
        do {
            let data = try JSONEncoder().encode(payload)
            if data.count > OrbitCLIBridgeService.maxResponseBytes {
                respond(.payloadTooLarge())
            } else {
                respond(.okData(data))
            }
        } catch {
            respond(.badRequest(error.localizedDescription))
        }
    }

    static func summarize(item: ClipboardItem) -> OrbitClipboardSummary {
        let itemType = item.itemType
        let preview = item.previewText(maxCharacters: 120)
        let customTitle = item.displayTitle
        let title = customTitle ?? summaryTitle(for: item, preview: preview.text)
        let subtitle = item.displayDescription()
        let previewImageData = summaryImageData(for: item)
        let filePaths = item.pasteboardType == .fileURL ? item.filePaths : nil
        let urlString = item.url?.absoluteString

        return OrbitClipboardSummary(
            uniqueId: item.uniqueId,
            itemType: itemType.rawValue,
            pasteboardType: item.pasteboardType.rawValue,
            title: title,
            subtitle: subtitle,
            previewText: (customTitle == nil && (itemType == .text || itemType == .richText || itemType == .code))
                ? preview.text
                : nil,
            previewImageData: previewImageData,
            timestamp: item.timestamp,
            appName: item.appName,
            appPath: item.appPath,
            filePaths: filePaths,
            urlString: urlString,
            isTemporary: item.isTemporary
        )
    }

    static func summaryTitle(for item: ClipboardItem, preview: String) -> String {
        if let title = item.displayTitle {
            return title
        }
        switch item.itemType {
        case .text, .richText, .code:
            return preview.isEmpty ? item.displayDescription() : preview
        case .url:
            return item.url?.absoluteString ?? item.displayDescription()
        case .image, .file, .color:
            return item.displayDescription()
        }
    }

    static func summaryImageData(for item: ClipboardItem) -> Data? {
        guard item.itemType == .image else { return nil }

        if let previewData = item.previewData, !previewData.isEmpty {
            return previewData
        }

        guard item.pasteboardType.isImage(), item.hasFullData else { return nil }
        let data = item.data
        let maxInlineBytes = 5 * 1024 * 1024
        guard data.count <= maxInlineBytes else { return nil }
        return ClipboardItem.generatePreviewThumbnailData(from: data)
    }

    static func payload(from item: ClipboardItem) -> OrbitClipboardPayload {
        var text: String?
        var urlString: String?
        var filePaths: [String]?
        var imageData: Data?

        switch item.itemType {
        case .text, .richText, .code, .color:
            text = item.searchText
        case .url:
            urlString = item.url?.absoluteString ?? item.searchText
        case .file:
            filePaths = item.filePaths
        case .image:
            if item.pasteboardType == .fileURL {
                filePaths = item.filePaths
            } else {
                imageData = item.resolvedData()
            }
        }

        return OrbitClipboardPayload(
            uniqueId: item.uniqueId,
            itemType: item.itemType.rawValue,
            pasteboardType: item.pasteboardType.rawValue,
            text: text,
            urlString: urlString,
            filePaths: filePaths,
            imageData: imageData
        )
    }
}
