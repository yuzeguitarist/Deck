// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Unix Domain Socket listener for the DeckClip CLI protocol.
// Replaces TCP/HTTP CLI Bridge with a more secure UDS-based approach.
//
// Protocol framing:
//   [0xDE 0xCC] [4-byte big-endian length] [JSON payload]
//
// Auth flow:
//   1. CLI connects → server validates PID binary hash
//   2. CLI sends auth frame with token → server returns session_token
//   3. All subsequent requests signed with HMAC-SHA256

import AppKit
import Foundation
import Darwin
import Observation
@preconcurrency import SQLite

// MARK: - Protocol Constants

private nonisolated enum DeckClipProtocol {
    static let magic: (UInt8, UInt8) = (0xDE, 0xCC)
    static let headerSize = 6  // 2 (magic) + 4 (length)
    static let maxPayloadSize: UInt32 = 16 * 1024 * 1024
    static let protocolVersion: UInt32 = 1
    static let sessionTTL: UInt64 = 300  // 5 minutes
    static let timestampWindow: UInt64 = 30  // ±30 seconds
    /// Upper bound on replay-tracked nonces per connection (after time-based pruning).
    static let maxTrackedNonces = 4096
}

private nonisolated enum DeckClipClipboardLimits {
    static let defaultListLimit = 20
    static let maxItemsLimit = 50
    static let itemSnippetCharacters = 2_500
    static let latestTextCharacters = 12_000
}

private nonisolated enum DeckClipScriptPluginLimits {
    static let defaultListLimit = 30
    static let maxListLimit = 100
}

private enum DeckClipChatClipboardError: LocalizedError {
    case unavailable
    case imageTextUnavailable

    var errorDescription: String? {
        switch self {
        case .unavailable:
            return NSLocalizedString("当前剪贴板没有可用于聊天的文本或图片。", comment: "DeckClip chat clipboard error: nothing usable")
        case .imageTextUnavailable:
            return NSLocalizedString("识别到了图片，但暂时无法提取其中的文字。", comment: "DeckClip chat clipboard error: OCR failed")
        }
    }
}

// MARK: - Socket Service

@Observable
final class DeckClipSocketService {
    static let shared = DeckClipSocketService()

    private(set) var isListening = false
    private(set) var lastError: String?

    @ObservationIgnored
    private nonisolated(unsafe) var serverFD: Int32 = -1
    @ObservationIgnored
    private nonisolated let ioQueue = DispatchQueue(label: "deck.deckclip.socket", qos: .utility)
    @ObservationIgnored
    private nonisolated(unsafe) var acceptSource: DispatchSourceRead?
    @ObservationIgnored
    private nonisolated(unsafe) var connections: [Int32: DeckClipConnection] = [:]
    @ObservationIgnored
    private nonisolated let connectionsLock = NSLock()

    nonisolated static var socketPath: String {
        let base = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first ?? FileManager.default.temporaryDirectory
        return base
            .appendingPathComponent("Deck", isDirectory: true)
            .appendingPathComponent("deckclip.sock")
            .path
    }

    private init() {}

    // MARK: - Lifecycle

    /// Whether an AI chat's agent is reaching Deck's tools through the socket.
    @ObservationIgnored
    private var neededByAgents = false

    func setNeededByAgents(_ needed: Bool) {
        neededByAgents = needed
        updateRunning()
    }

    /// Runs the socket while the Deck CLI is on or an AI chat's agent needs it.
    func updateRunning() {
        if DeckUserDefaults.cliBridgeEnabled || neededByAgents {
            start()
        } else {
            stop()
        }
    }

    func start() {
        guard serverFD == -1 else { return }

        let path = Self.socketPath

        let dir = (path as NSString).deletingLastPathComponent
        try? FileManager.default.createDirectory(
            atPath: dir,
            withIntermediateDirectories: true
        )

        unlink(path)

        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            updateState(false, error: "socket() failed: \(errnoString())")
            return
        }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathCString = path.utf8CString
        guard pathCString.count <= MemoryLayout.size(ofValue: addr.sun_path) else {
            Darwin.close(fd)
            updateState(false, error: "Socket path too long")
            return
        }
        withUnsafeMutableBytes(of: &addr.sun_path) { buf in
            for (i, byte) in pathCString.enumerated() {
                buf[i] = UInt8(bitPattern: byte)
            }
        }

        let bindResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.bind(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bindResult == 0 else {
            Darwin.close(fd)
            updateState(false, error: "bind() failed: \(errnoString())")
            return
        }

        // Restrict socket file to owner only (rwx------)
        Darwin.chmod(path, 0o700)

        guard Darwin.listen(fd, 5) == 0 else {
            Darwin.close(fd)
            unlink(path)
            updateState(false, error: "listen() failed: \(errnoString())")
            return
        }

        serverFD = fd

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: ioQueue)
        source.setEventHandler(handler: Self.makeAcceptEventHandler(for: self))
        source.setCancelHandler(handler: Self.makeAcceptCancelHandler(for: self, socketPath: path))
        source.resume()
        acceptSource = source

        updateState(true, error: nil)
        log.info("DeckClip socket listening at \(path)")
    }

    private nonisolated static func makeAcceptEventHandler(
        for service: DeckClipSocketService
    ) -> () -> Void {
        { [weak service] in
            service?.acceptConnection()
        }
    }

    private nonisolated static func makeAcceptCancelHandler(
        for service: DeckClipSocketService,
        socketPath path: String
    ) -> () -> Void {
        { [weak service] in
            guard let service else {
                unlink(path)
                return
            }
            if service.serverFD >= 0 {
                Darwin.close(service.serverFD)
                service.serverFD = -1
            }
            unlink(path)
        }
    }

    func stop() {
        acceptSource?.cancel()
        acceptSource = nil

        connectionsLock.lock()
        let conns = Array(connections.values)
        connections.removeAll()
        connectionsLock.unlock()

        for conn in conns { conn.close() }

        if serverFD >= 0 {
            Darwin.close(serverFD)
            serverFD = -1
        }
        unlink(Self.socketPath)

        updateState(false, error: nil)
    }

    // MARK: - Accept

    private nonisolated func acceptConnection() {
        var addr = sockaddr_un()
        var len = socklen_t(MemoryLayout<sockaddr_un>.size)
        let clientFD = withUnsafeMutablePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.accept(serverFD, sockPtr, &len)
            }
        }
        guard clientFD >= 0 else { return }

        var pid: pid_t = 0
        var pidLen = socklen_t(MemoryLayout<pid_t>.size)
        getsockopt(clientFD, 0 /* SOL_LOCAL */, 0x002 /* LOCAL_PEERPID */, &pid, &pidLen)

        if !DeckClipPeerValidator.shared.validate(pid: pid) {
            Darwin.close(clientFD)
            log.error("DeckClip: rejected PID \(pid) — binary hash mismatch")
            return
        }

        let conn = DeckClipConnection(fd: clientFD, pid: pid, queue: ioQueue) { [weak self] fd in
            self?.removeConnection(fd: fd)
        }

        connectionsLock.lock()
        connections[clientFD] = conn
        connectionsLock.unlock()

        conn.start()
    }

    private nonisolated func removeConnection(fd: Int32) {
        connectionsLock.lock()
        connections.removeValue(forKey: fd)
        connectionsLock.unlock()
    }

    private func updateState(_ listening: Bool, error: String?) {
        Task { @MainActor [weak self] in
            self?.isListening = listening
            if let error { self?.lastError = error }
            else if listening { self?.lastError = nil }
        }
    }

    private func errnoString() -> String {
        String(cString: strerror(errno))
    }
}

// MARK: - Connection Handler

private final class DeckClipConnection: @unchecked Sendable {
    private nonisolated let fd: Int32
    private nonisolated let pid: pid_t
    private nonisolated let queue: DispatchQueue
    private nonisolated let onClose: @Sendable (Int32) -> Void

    private nonisolated let stateLock = NSLock()
    private nonisolated(unsafe) var readSource: DispatchSourceRead?
    private nonisolated(unsafe) var buffer = Data()
    private nonisolated(unsafe) var sessionToken: String?
    private nonisolated(unsafe) var sessionExpiresAt: UInt64 = 0
    private nonisolated(unsafe) var authenticated = false
    private nonisolated(unsafe) var closed = false
    /// Maps nonce → request `ts`. Entries older than `timestampWindow` from `now` are pruned — replays of those requests would fail the timestamp check anyway.
    private nonisolated(unsafe) var nonceRequestTimestamps: [String: UInt64] = [:]
    // Guarded by stateLock because chat commands run on MainActor while socket close/write
    // failure/cancel paths can run on the socket queue.
    private nonisolated(unsafe) var activeChatStreamSessionID: String?

    nonisolated init(fd: Int32, pid: pid_t, queue: DispatchQueue, onClose: @escaping @Sendable (Int32) -> Void) {
        self.fd = fd
        self.pid = pid
        self.queue = queue
        self.onClose = onClose
    }

    nonisolated func start() {
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler(handler: Self.makeReadEventHandler(for: self))
        source.setCancelHandler(handler: Self.makeReadCancelHandler(for: self))
        source.resume()
        readSource = source
    }

    private nonisolated static func makeReadEventHandler(
        for connection: DeckClipConnection
    ) -> () -> Void {
        { [weak connection] in
            connection?.readAvailable()
        }
    }

    private nonisolated static func makeReadCancelHandler(
        for connection: DeckClipConnection
    ) -> () -> Void {
        { [weak connection] in
            guard let connection else { return }
            Darwin.close(connection.fd)
            connection.onClose(connection.fd)
        }
    }

    nonisolated func close() {
        guard markClosed() else { return }
        if let activeChatStreamSessionID = takeActiveChatStreamSessionID() {
            Task { @MainActor in
                DeckClipChatSessionService.shared.closeSession(sessionID: activeChatStreamSessionID)
            }
        }
        readSource?.cancel()
        readSource = nil
    }

    private nonisolated func markClosed() -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard !closed else { return false }
        closed = true
        return true
    }

    private nonisolated func isClosed() -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return closed
    }

    private nonisolated func setActiveChatStreamSessionIDIfOpen(_ sessionID: String) -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard !closed else { return false }
        activeChatStreamSessionID = sessionID
        return true
    }

    private nonisolated func clearActiveChatStreamSessionIDIfMatches(_ sessionID: String) {
        stateLock.lock()
        defer { stateLock.unlock() }
        if activeChatStreamSessionID == sessionID {
            activeChatStreamSessionID = nil
        }
    }

    private nonisolated func takeActiveChatStreamSessionID() -> String? {
        stateLock.lock()
        defer { stateLock.unlock() }
        let sessionID = activeChatStreamSessionID
        activeChatStreamSessionID = nil
        return sessionID
    }

    /// Remove nonce entries that can no longer produce a timestamp-valid replay relative to `now`.
    private nonisolated func pruneStaleNonces(now: UInt64) {
        nonceRequestTimestamps = nonceRequestTimestamps.filter { _, reqTs in
            let diff = reqTs > now ? reqTs - now : now - reqTs
            return diff <= DeckClipProtocol.timestampWindow
        }
    }

    /// Under extreme load, drop the oldest requests first (smallest `ts`) — still within the skew window when called right after `pruneStaleNonces`.
    private nonisolated func enforceNonceCapacity() {
        while nonceRequestTimestamps.count > DeckClipProtocol.maxTrackedNonces {
            guard let oldestKey = nonceRequestTimestamps.min(by: { $0.value < $1.value })?.key else {
                break
            }
            nonceRequestTimestamps.removeValue(forKey: oldestKey)
        }
    }

    // MARK: - Read & Parse

    private nonisolated func readAvailable() {
        guard !isClosed() else { return }
        var tmp = [UInt8](repeating: 0, count: 64 * 1024)
        let n = Darwin.read(fd, &tmp, tmp.count)
        if n <= 0 {
            close()
            return
        }
        buffer.append(contentsOf: tmp[..<n])
        processBuffer()
    }

    private nonisolated func processBuffer() {
        while buffer.count >= DeckClipProtocol.headerSize {
            // Copy header bytes to avoid Data index issues after removeFirst
            let header = Array(buffer.prefix(DeckClipProtocol.headerSize))

            guard header[0] == DeckClipProtocol.magic.0,
                  header[1] == DeckClipProtocol.magic.1 else {
                close()
                return
            }

            let len = UInt32(header[2]) << 24
                | UInt32(header[3]) << 16
                | UInt32(header[4]) << 8
                | UInt32(header[5])
            guard len <= DeckClipProtocol.maxPayloadSize else {
                close()
                return
            }

            let totalLen = DeckClipProtocol.headerSize + Int(len)
            guard buffer.count >= totalLen else { break }  // need more data

            let payload = Data(buffer.prefix(totalLen).dropFirst(DeckClipProtocol.headerSize))
            buffer = Data(buffer.dropFirst(totalLen))

            handleFrame(payload)
        }
    }

    // MARK: - Frame Dispatch

    private nonisolated func handleFrame(_ payload: Data) {
        guard let json = try? JSONSerialization.jsonObject(with: payload) as? [String: Any] else {
            sendError(
                id: nil,
                code: "INVALID_JSON",
                message: NSLocalizedString("Cannot parse JSON", comment: "DeckClip socket error: invalid json payload")
            )
            return
        }

        if let type = json["type"] as? String, type == "auth" {
            handleAuth(json)
            return
        }

        guard authenticated else {
            sendError(
                id: nil,
                code: "NOT_AUTHENTICATED",
                message: NSLocalizedString("Authenticate first", comment: "DeckClip socket auth error: authentication required")
            )
            return
        }

        // Session expiry
        let now = UInt64(Date().timeIntervalSince1970)
        if now >= sessionExpiresAt {
            sendError(
                id: nil,
                code: "SESSION_EXPIRED",
                message: NSLocalizedString("Session expired, reconnect", comment: "DeckClip socket auth error: session expired")
            )
            close()
            return
        }

        guard let cmd = json["cmd"] as? String,
              let id = json["id"] as? String,
              let ts = (json["ts"] as? UInt64) ?? (json["ts"] as? Int).map({ UInt64($0) }),
              let nonce = json["nonce"] as? String,
              let sig = json["sig"] as? String else {
            sendError(
                id: json["id"] as? String,
                code: "INVALID_REQUEST",
                message: NSLocalizedString("Missing required fields", comment: "DeckClip socket error: missing required request fields")
            )
            return
        }

        let timeDiff = ts > now ? ts - now : now - ts
        if timeDiff > DeckClipProtocol.timestampWindow {
            sendError(
                id: id,
                code: "TIMESTAMP_EXPIRED",
                message: NSLocalizedString("Request too old or clock skew", comment: "DeckClip socket error: request timestamp expired")
            )
            return
        }

        pruneStaleNonces(now: now)

        if nonceRequestTimestamps[nonce] != nil {
            sendError(
                id: id,
                code: "NONCE_REUSED",
                message: NSLocalizedString("Nonce already used", comment: "DeckClip socket error: nonce reused")
            )
            return
        }

        let signedArgs = json["args"] ?? [:]
        guard let args = signedArgs as? [String: Any] else {
            sendError(
                id: id,
                code: "INVALID_REQUEST",
                message: NSLocalizedString("Missing required fields", comment: "DeckClip socket error: missing required request fields")
            )
            return
        }

        guard DeckClipAuth.verifySignature(
            sig: sig,
            timestamp: ts,
            nonce: nonce,
            cmd: cmd,
            args: signedArgs,
            sessionKey: sessionToken ?? ""
        ) else {
            sendError(
                id: id,
                code: "INVALID_SIGNATURE",
                message: NSLocalizedString("Signature verification failed", comment: "DeckClip socket error: invalid signature")
            )
            return
        }

        nonceRequestTimestamps[nonce] = ts
        enforceNonceCapacity()

        let argsBox = UncheckedSendable(args)
        Task { @MainActor [weak self, argsBox] in
            self?.dispatchCommand(id: id, cmd: cmd, args: argsBox.value)
        }
    }

    // MARK: - Auth Handshake

    private nonisolated func handleAuth(_ json: [String: Any]) {
        guard let token = json["token"] as? String else {
            sendAuthResponse(
                ok: false,
                error: NSLocalizedString("Missing token", comment: "DeckClip socket auth error: token missing")
            )
            return
        }

        guard DeckClipAuth.authorize(token: token) else {
            sendAuthResponse(
                ok: false,
                error: NSLocalizedString("Invalid token", comment: "DeckClip socket auth error: token invalid")
            )
            return
        }

        let session = DeckClipAuth.generateSessionToken()
        let expiresAt = UInt64(Date().timeIntervalSince1970) + DeckClipProtocol.sessionTTL

        self.sessionToken = session
        self.sessionExpiresAt = expiresAt
        self.authenticated = true

        sendAuthResponse(ok: true, sessionToken: session, expiresAt: expiresAt)
    }

    // MARK: - Command Dispatch

    private func dispatchCommand(id: String, cmd: String, args: [String: Any]) {
        if cmd.hasPrefix("ai.agent.") {
            dispatchAgentCommand(id: id, cmd: cmd, args: args)
            return
        }
        // While the Deck CLI is off, the socket serves only the agents of AI chats.
        guard DeckUserDefaults.cliBridgeEnabled else {
            sendError(
                id: id,
                code: "CLI_DISABLED",
                message: NSLocalizedString("Deck CLI is turned off in Deck's settings", comment: "DeckClip socket error: the Deck CLI is turned off")
            )
            return
        }
        switch cmd {
        case "health":
            sendOk(id: id, data: ["status": "ok"])

        case "read":
            Task {
                guard await self.authenticateClipboardHistoryAccessIfNeeded(id: id) else { return }
                let items = await DeckDataStore.shared.fetchRecentItems(limit: 1, types: [])
                if let item = items.first, !item.searchText.isEmpty {
                    self.sendOk(id: id, data: ["text": item.searchText])
                } else {
                    self.sendOk(id: id, data: ["text": NSNull()])
                }
            }

        case "clipboard.latest":
            Task {
                guard await self.authenticateClipboardHistoryAccessIfNeeded(id: id) else { return }
                await self.handleClipboardLatest(id: id)
            }

        case "clipboard.list":
            let limit = boundedLimit(
                args["limit"],
                defaultValue: DeckClipClipboardLimits.defaultListLimit
            )
            Task {
                guard await self.authenticateClipboardHistoryAccessIfNeeded(id: id) else { return }
                await self.handleClipboardList(id: id, limit: limit)
            }

        case "clipboard.search":
            guard let query = nonEmpty(args["query"] as? String) else {
                sendError(
                    id: id,
                    code: "BAD_REQUEST",
                    message: NSLocalizedString("query cannot be empty", comment: "DeckClip socket bad request: query required")
                )
                return
            }
            let mode = nonEmpty(args["mode"] as? String)
            let limit = boundedLimit(args["limit"], defaultValue: 10)
            Task {
                await self.handleClipboardSearch(id: id, query: query, mode: mode, limit: limit)
            }

        case "script.plugins.list":
            let query = nonEmpty(args["query"] as? String)
            let limit = boundedInteger(
                args["limit"],
                defaultValue: DeckClipScriptPluginLimits.defaultListLimit,
                maxValue: DeckClipScriptPluginLimits.maxListLimit
            )
            Task {
                await self.handleScriptPluginList(id: id, query: query, limit: limit)
            }

        case "script.plugin.read":
            guard let pluginId = nonEmpty(args["plugin_id"] as? String) else {
                sendError(
                    id: id,
                    code: "BAD_REQUEST",
                    message: NSLocalizedString("plugin_id 不能为空", comment: "DeckClip socket bad request: plugin id required")
                )
                return
            }
            Task {
                await self.handleScriptPluginRead(id: id, pluginId: pluginId)
            }

        case "script.transform.run":
            guard let pluginId = nonEmpty(args["plugin_id"] as? String) else {
                sendError(
                    id: id,
                    code: "BAD_REQUEST",
                    message: NSLocalizedString("plugin_id 不能为空", comment: "DeckClip socket bad request: plugin id required")
                )
                return
            }
            guard let input = args["input"] as? String else {
                sendError(
                    id: id,
                    code: "BAD_REQUEST",
                    message: NSLocalizedString("input 不能为空", comment: "DeckClip socket bad request: plugin input required")
                )
                return
            }
            Task {
                await self.handleScriptTransformRun(id: id, pluginId: pluginId, input: input)
            }

        case "write":
            guard let text = args["text"] as? String,
                  !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                sendError(
                    id: id,
                    code: "BAD_REQUEST",
                    message: NSLocalizedString("text cannot be empty", comment: "DeckClip socket bad request: text required")
                )
                return
            }

            Task { @MainActor in
                let isPaused = ClipboardService.shared.isPaused
                if isPaused {
                    self.sendError(
                        id: id,
                        code: "LOCKED",
                        message: NSLocalizedString("Clipboard recording is paused", comment: "DeckClip socket error: clipboard recording paused")
                    )
                    return
                }

                let tagId = self.resolveTagId(from: args)
                let item = ClipboardItem.makeFromCLI(
                    text: text,
                    tagId: tagId,
                    appName: "DeckClip"
                )
                let raw = (args["raw"] as? Bool) == true
                if raw {
                    DeckDataStore.shared.insertItem(item)
                } else {
                    DeckDataStore.shared.addParsedItemWithRules(item)
                }
                self.sendOk(id: id, data: ["status": "ok"])
            }

        case "panel.toggle":
            Task { @MainActor in
                DeckCLIBridgeActions.togglePanel()
                self.sendOk(id: id, data: ["status": "ok"])
            }

        case "paste":
            let index = (args["index"] as? Int) ?? 0
            guard (1...9).contains(index) else {
                sendError(
                    id: id,
                    code: "BAD_REQUEST",
                    message: NSLocalizedString("index must be 1–9", comment: "DeckClip socket bad request: paste index range")
                )
                return
            }
            let plain = (args["plain"] as? Bool) ?? false
            let target = args["target"] as? String

            Task {
                let result = await DeckCLIBridgeActions.quickPaste(
                    index: index,
                    selectedItemId: nil,
                    asPlainText: plain,
                    pasteboardOnly: false,
                    targetBundleId: target
                )
                switch result {
                case .success:
                    self.sendOk(id: id, data: ["status": "ok"])
                case .failure(let error):
                    self.sendError(id: id, code: "PASTE_FAILED", message: error.localizedDescription)
                }
            }

        case "ai.run":
            Task {
                await self.handleAIRun(id: id, args: args)
            }

        case "ai.search":
            Task {
                await self.handleAISearch(id: id, args: args)
            }

        case "ai.transform":
            Task {
                await self.handleAITransform(id: id, args: args)
            }

        case "ai.chat.bootstrap":
            Task { @MainActor in
                self.sendOk(id: id, data: DeckClipChatSessionService.shared.bootstrapPayload())
            }

        case "ai.chat.open":
            let sessionID = nonEmpty(args["sessionId"] as? String)
            let conversationID = nonEmpty(args["conversationId"] as? String)
            let createNew = (args["new"] as? Bool) == true

            Task { @MainActor in
                do {
                    let data = try await DeckClipChatSessionService.shared.openSession(
                        sessionID: sessionID,
                        conversationID: conversationID,
                        createNew: createNew
                    )
                    if let openedSessionID = data["sessionId"] as? String {
                        guard self.setActiveChatStreamSessionIDIfOpen(openedSessionID) else {
                            DeckClipChatSessionService.shared.closeSession(sessionID: openedSessionID)
                            return
                        }
                    }
                    self.sendOk(id: id, data: data)
                } catch {
                    self.sendError(id: id, code: "CHAT_ERROR", message: error.localizedDescription)
                }
            }

        case "ai.chat.clipboard.read":
            Task { @MainActor in
                await self.handleAIChatClipboardRead(id: id)
            }

        case "ai.chat.send":
            guard let sessionID = nonEmpty(args["sessionId"] as? String) else {
                sendError(
                    id: id,
                    code: "BAD_REQUEST",
                    message: NSLocalizedString("sessionId is required", comment: "DeckClip socket bad request: chat send requires session id")
                )
                return
            }

            let text = (args["text"] as? String) ?? ""
            let attachmentPayloads = ((args["attachments"] as? [[String: Any]]) ?? [])
                .compactMap(DeckClipChatAttachmentPayload.init)
            let attachments: [AIMessageAttachment]
            if !attachmentPayloads.isEmpty {
                attachments = attachmentPayloads.map(\.attachment)
            } else if let attachmentPayload = (args["attachment"] as? [String: Any])
                .flatMap({ DeckClipChatAttachmentPayload($0) }) {
                attachments = [attachmentPayload.attachment]
            } else {
                attachments = []
            }

            guard nonEmpty(text) != nil || !attachments.isEmpty else {
                sendError(
                    id: id,
                    code: "BAD_REQUEST",
                    message: NSLocalizedString("text or attachments is required", comment: "DeckClip socket bad request: chat send requires text or attachments")
                )
                return
            }

            Task { @MainActor in
                do {
                    let data = try await DeckClipChatSessionService.shared.startMessage(
                        sessionID: sessionID,
                        requestID: id,
                        text: text,
                        attachments: attachments
                    ) { requestID, event, data in
                        let dataBox = UncheckedSendable(data)
                        Task { @MainActor [dataBox] in
                            self.sendChatEvent(id: requestID, event: event, data: dataBox.value)
                        }
                    }
                    guard self.setActiveChatStreamSessionIDIfOpen(sessionID) else {
                        DeckClipChatSessionService.shared.closeSession(sessionID: sessionID)
                        return
                    }
                    self.sendOk(id: id, data: data)
                    DeckClipChatSessionService.shared.beginMessageStream(
                        sessionID: sessionID,
                        requestID: id,
                        text: text,
                        attachments: attachments
                    )
                } catch {
                    self.sendError(id: id, code: "CHAT_ERROR", message: error.localizedDescription)
                }
            }

        case "ai.chat.approval.respond":
            guard let sessionID = nonEmpty(args["sessionId"] as? String),
                  let callID = nonEmpty(args["callId"] as? String),
                  let approved = args["approved"] as? Bool else {
                sendError(
                    id: id,
                    code: "BAD_REQUEST",
                    message: NSLocalizedString("sessionId, callId, and approved are required", comment: "DeckClip socket bad request: approval response requires session id, call id, and approved")
                )
                return
            }

            Task { @MainActor in
                do {
                    let data = try DeckClipChatSessionService.shared.respondToApproval(
                        sessionID: sessionID,
                        callID: callID,
                        approved: approved
                    )
                    self.sendOk(id: id, data: data)
                } catch {
                    self.sendError(id: id, code: "CHAT_ERROR", message: error.localizedDescription)
                }
            }

        case "ai.chat.cancel":
            guard let sessionID = nonEmpty(args["sessionId"] as? String) else {
                sendError(
                    id: id,
                    code: "BAD_REQUEST",
                    message: NSLocalizedString("sessionId is required", comment: "DeckClip socket bad request: session id required")
                )
                return
            }

            Task { @MainActor in
                do {
                    let data = try DeckClipChatSessionService.shared.cancel(sessionID: sessionID)
                    self.sendOk(id: id, data: data)
                } catch {
                    self.sendError(id: id, code: "CHAT_ERROR", message: error.localizedDescription)
                }
            }

        case "ai.chat.history.list":
            let query = nonEmpty(args["query"] as? String)
            let cursor = nonEmpty(args["cursor"] as? String)
            let limit = max(1, min((args["limit"] as? Int) ?? 24, 100))

            Task { @MainActor in
                self.sendOk(
                    id: id,
                    data: await DeckClipChatSessionService.shared.listHistory(
                        query: query,
                        cursor: cursor,
                        limit: limit
                    )
                )
            }

        case "ai.chat.history.load":
            guard let sessionID = nonEmpty(args["sessionId"] as? String),
                  let conversationID = nonEmpty(args["conversationId"] as? String) else {
                sendError(
                    id: id,
                    code: "BAD_REQUEST",
                    message: NSLocalizedString("sessionId and conversationId are required", comment: "DeckClip socket bad request: history load requires session id and conversation id")
                )
                return
            }

            Task { @MainActor in
                do {
                    let data = try await DeckClipChatSessionService.shared.loadHistory(
                        sessionID: sessionID,
                        conversationID: conversationID
                    )
                    self.sendOk(id: id, data: data)
                } catch {
                    self.sendError(id: id, code: "CHAT_ERROR", message: error.localizedDescription)
                }
            }

        case "ai.chat.compact":
            guard let sessionID = nonEmpty(args["sessionId"] as? String) else {
                sendError(
                    id: id,
                    code: "BAD_REQUEST",
                    message: NSLocalizedString("sessionId is required", comment: "DeckClip socket bad request: session id required")
                )
                return
            }

            Task { @MainActor in
                do {
                    let data = try await DeckClipChatSessionService.shared.compact(sessionID: sessionID)
                    self.sendOk(id: id, data: data)
                } catch {
                    self.sendError(id: id, code: "CHAT_ERROR", message: error.localizedDescription)
                }
            }

        case "ai.chat.close":
            guard let sessionID = nonEmpty(args["sessionId"] as? String) else {
                sendError(
                    id: id,
                    code: "BAD_REQUEST",
                    message: NSLocalizedString("sessionId is required", comment: "DeckClip socket bad request: session id required")
                )
                return
            }

            Task { @MainActor in
                DeckClipChatSessionService.shared.closeSession(sessionID: sessionID)
                self.clearActiveChatStreamSessionIDIfMatches(sessionID)
                self.sendOk(id: id, data: ["status": "ok", "sessionId": sessionID])
            }

        case "login.status":
            Task { @MainActor in
                self.handleLoginStatus(id: id)
            }

        case "login.clear":
            guard let provider = nonEmpty(args["provider"] as? String) else {
                sendError(
                    id: id,
                    code: "BAD_REQUEST",
                    message: NSLocalizedString("provider cannot be empty", comment: "DeckClip socket bad request: provider required")
                )
                return
            }
            Task { @MainActor in
                self.handleLoginClear(id: id, provider: provider)
            }

        case "login.chatgpt.start":
            Task { @MainActor in
                await self.handleLoginChatGPTStart(id: id)
            }

        case "login.chatgpt.wait":
            Task { @MainActor in
                await self.handleLoginChatGPTWait(id: id)
            }

        case "login.chatgpt.cancel":
            Task { @MainActor in
                self.handleLoginChatGPTCancel(id: id)
            }

        case "login.openai.configure":
            guard let baseURL = nonEmpty(args["base_url"] as? String),
                  let model = nonEmpty(args["model"] as? String),
                  let apiKey = nonEmpty(args["api_key"] as? String) else {
                sendError(
                    id: id,
                    code: "BAD_REQUEST",
                    message: NSLocalizedString("base_url, model, and api_key are required", comment: "DeckClip socket bad request: OpenAI config requires base url, model, and api key")
                )
                return
            }
            Task { @MainActor in
                self.handleLoginOpenAIConfigure(id: id, baseURL: baseURL, model: model, apiKey: apiKey)
            }

        case "login.anthropic.configure":
            guard let baseURL = nonEmpty(args["base_url"] as? String),
                  let model = nonEmpty(args["model"] as? String),
                  let apiKey = nonEmpty(args["api_key"] as? String) else {
                sendError(
                    id: id,
                    code: "BAD_REQUEST",
                    message: NSLocalizedString("base_url, model, and api_key are required", comment: "DeckClip socket bad request: Anthropic config requires base url, model, and api key")
                )
                return
            }
            Task { @MainActor in
                self.handleLoginAnthropicConfigure(id: id, baseURL: baseURL, model: model, apiKey: apiKey)
            }

        case "login.ollama.configure":
            guard let baseURL = nonEmpty(args["base_url"] as? String),
                  let model = nonEmpty(args["model"] as? String) else {
                sendError(
                    id: id,
                    code: "BAD_REQUEST",
                    message: NSLocalizedString("base_url and model are required", comment: "DeckClip socket bad request: Ollama config requires base url and model")
                )
                return
            }
            Task { @MainActor in
                self.handleLoginOllamaConfigure(id: id, baseURL: baseURL, model: model)
            }

        default:
            sendError(
                id: id,
                code: "UNKNOWN_COMMAND",
                message: String(
                    format: NSLocalizedString("Unknown command: %@", comment: "DeckClip socket error: unknown command"),
                    cmd
                )
            )
        }
    }

    /// Calls from the MCP server an AI chat's agent started, to list and run Deck's tools for that chat.
    private func dispatchAgentCommand(id: String, cmd: String, args: [String: Any]) {
        guard let key = nonEmpty(args["session"] as? String) else {
            sendError(id: id, code: "BAD_REQUEST", message: "session is required")
            return
        }
        switch cmd {
        case "ai.agent.tools":
            Task {
                guard let tools = await AgentToolBridge.shared.tools(key: key, peer: self.pid) else {
                    self.sendError(id: id, code: "UNKNOWN_SESSION", message: "This Deck chat has ended.")
                    return
                }
                let listed = tools.map { tool -> [String: Any] in
                    ["name": tool.name, "description": tool.description, "inputSchema": tool.inputSchema.foundationObject]
                }
                self.sendOk(id: id, data: ["tools": listed])
            }
        case "ai.agent.call":
            guard let name = nonEmpty(args["name"] as? String) else {
                sendError(id: id, code: "BAD_REQUEST", message: "name is required")
                return
            }
            let arguments = (args["arguments"] as? [String: Any] ?? [:]).mapValues(AIJSONValue.from(any:))
            Task {
                let result = await AgentToolBridge.shared.call(key: key, name: name, arguments: arguments, peer: self.pid)
                self.sendOk(id: id, data: ["text": result.text, "isError": result.isError])
            }
        default:
            sendError(id: id, code: "UNKNOWN_COMMAND", message: cmd)
        }
    }

    private func authenticateClipboardHistoryAccessIfNeeded(
        id: String,
        required: Bool = DeckUserDefaults.securityModeEnabled
    ) async -> Bool {
        guard required else { return true }

        let authenticated = await SecurityService.shared.authenticate(
            reason: NSLocalizedString(
                "验证身份以允许 DeckClip 读取剪贴板历史",
                comment: "DeckClip socket authentication reason for reading clipboard history"
            )
        )
        guard authenticated else {
            sendClipboardHistoryAuthenticationRequired(id: id)
            return false
        }
        return true
    }

    private nonisolated func sendClipboardHistoryAuthenticationRequired(id: String?) {
        sendError(
            id: id,
            code: "AUTHENTICATION_REQUIRED",
            message: NSLocalizedString(
                "需要验证身份后才能读取剪贴板历史",
                comment: "DeckClip socket error: clipboard history read requires authentication"
            )
        )
    }

    private func handleClipboardLatest(id: String) async {
        let items = await fetchClipboardItems(limit: 1)
        guard let item = items.first else {
            sendOk(id: id, data: [
                "text": NSNull(),
                "item": NSNull()
            ])
            return
        }

        let itemPayload = clipboardItemPayload(
            item,
            textLimit: DeckClipClipboardLimits.latestTextCharacters
        )
        var data = itemPayload
        data["item"] = itemPayload as NSDictionary
        sendOk(id: id, data: data)
    }

    private func handleClipboardList(id: String, limit: Int) async {
        let items = await fetchClipboardItems(limit: limit)
        sendOk(id: id, data: [
            "count": items.count,
            "limit": limit,
            "items": items.map {
                clipboardItemPayload(
                    $0,
                    textLimit: DeckClipClipboardLimits.itemSnippetCharacters
                ) as NSDictionary
            } as NSArray
        ])
    }

    private nonisolated struct ClipboardSearchAuthorization: Sendable {
        let scope: UInt64?

        var isCurrent: Bool { scope == DeckSQLManager.shared.encryptedSearchScope }
    }

    private func handleClipboardSearch(
        id: String,
        query: String,
        mode: String?,
        limit: Int
    ) async {
        let sqlManager = DeckSQLManager.shared
        let authorization = ClipboardSearchAuthorization(scope: sqlManager.encryptedSearchScope)
        guard await authenticateClipboardHistoryAccessIfNeeded(id: id, required: authorization.scope != nil) else { return }
        guard authorization.isCurrent else {
            sendClipboardHistoryAuthenticationRequired(id: id)
            return
        }

        let normalizedMode = mode?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let rows: [Row]
        let usedMode: String

        if normalizedMode == "regex" {
            rows = await sqlManager.searchWithRegex(pattern: query, limit: limit)
            usedMode = "regex"
        } else {
            rows = await sqlManager.searchWithFTS(keyword: query, limit: limit)
            usedMode = "fts"
        }

        guard authorization.isCurrent else {
            sendClipboardHistoryAuthenticationRequired(id: id)
            return
        }
        let items = await sqlManager.mapRowsToClipboardItems(rows, loadFullData: false)
        guard authorization.isCurrent else {
            sendClipboardHistoryAuthenticationRequired(id: id)
            return
        }
        sendResponse(id: id, ok: true, data: [
            "query": query,
            "count": items.count,
            "limit": limit,
            "used_mode": usedMode,
            "items": items.map {
                clipboardItemPayload(
                    $0,
                    textLimit: DeckClipClipboardLimits.itemSnippetCharacters
                ) as NSDictionary
            } as NSArray
        ], error: nil, clipboardSearch: authorization)
    }

    private func fetchClipboardItems(limit: Int) async -> [ClipboardItem] {
        let safeLimit = max(1, min(limit, DeckClipClipboardLimits.maxItemsLimit))
        let rows = await DeckSQLManager.shared.fetchListPage(limit: safeLimit, cursor: nil)
        return await DeckSQLManager.shared.mapRowsToClipboardItems(rows, loadFullData: false)
    }

    private func boundedLimit(_ value: Any?, defaultValue: Int) -> Int {
        boundedInteger(
            value,
            defaultValue: defaultValue,
            maxValue: DeckClipClipboardLimits.maxItemsLimit
        )
    }

    private func boundedInteger(_ value: Any?, defaultValue: Int, maxValue: Int) -> Int {
        let rawLimit: Int
        if let intValue = value as? Int {
            rawLimit = intValue
        } else if let number = value as? NSNumber {
            rawLimit = number.intValue
        } else if let stringValue = value as? String, let intValue = Int(stringValue) {
            rawLimit = intValue
        } else {
            rawLimit = defaultValue
        }
        return max(1, min(rawLimit, maxValue))
    }

    private func clipboardItemPayload(_ item: ClipboardItem, textLimit: Int) -> [String: Any] {
        let limitedText = limitText(item.searchText, maxCharacters: textLimit)
        let snippetText = limitText(
            item.searchText.trimmingCharacters(in: .whitespacesAndNewlines),
            maxCharacters: DeckClipClipboardLimits.itemSnippetCharacters
        )

        var payload: [String: Any] = [
            "item_id": Int(item.id ?? -1),
            "unique_id": item.uniqueId,
            "type": item.itemType.rawValue,
            "text": limitedText.text,
            "snippet": snippetText.text,
            "text_truncated": limitedText.truncated,
            "app_name": item.appName,
            "timestamp": Int(item.timestamp),
            "tag_id": item.tagId,
            "content_length": item.contentLength,
            "is_temporary": item.isTemporary,
            "received_from_lan": item.receivedFromLAN
        ]

        if let title = item.customTitle, !title.isEmpty {
            payload["custom_title"] = title
        }

        return payload
    }

    private func limitText(_ text: String, maxCharacters: Int) -> (text: String, truncated: Bool) {
        guard maxCharacters > 0 else { return ("", !text.isEmpty) }
        guard text.count > maxCharacters else { return (text, false) }
        return (String(text.prefix(maxCharacters)), true)
    }

    private func handleScriptPluginList(id: String, query: String?, limit: Int) async {
        let metadata = AIPluginGeneratorService.shared.listPluginMetadata()
        let filtered: [AIScriptPluginMetadata]
        if let query, !query.isEmpty {
            let token = query.lowercased()
            filtered = metadata.filter { item in
                item.pluginId.lowercased().contains(token)
                    || item.pluginName.lowercased().contains(token)
                    || item.description.lowercased().contains(token)
            }
        } else {
            filtered = metadata
        }

        let selected = Array(filtered.prefix(limit))
        let plugins = selected.map { item in
            scriptPluginMetadataPayload(item) as NSDictionary
        } as NSArray

        var data: [String: Any] = [
            "ok": true,
            "count": selected.count,
            "limit": limit,
            "plugins": plugins
        ]
        if let query {
            data["query"] = query
        } else {
            data["query"] = NSNull()
        }
        sendOk(id: id, data: data)
    }

    private func handleScriptPluginRead(id: String, pluginId: String) async {
        do {
            let detail = try AIPluginGeneratorService.shared.readPluginDetail(pluginId: pluginId)
            let files = detail.files.map { file in
                [
                    "path": file.path,
                    "content": file.content,
                    "truncated": file.truncated
                ] as NSDictionary
            } as NSArray

            sendOk(id: id, data: [
                "ok": true,
                "plugin_id": detail.pluginId,
                "plugin_name": detail.pluginName,
                "plugin_path": detail.pluginPath,
                "manifest_json": detail.manifestJSON,
                "files": files
            ])
        } catch {
            sendError(id: id, code: "SCRIPT_PLUGIN_ERROR", message: error.localizedDescription)
        }
    }

    private func handleScriptTransformRun(id: String, pluginId: String, input: String) async {
        guard let plugin = ScriptPluginService.shared.plugin(by: pluginId) else {
            sendOk(id: id, data: [
                "ok": false,
                "plugin_id": pluginId,
                "error": NSLocalizedString("插件不存在", comment: "Script plugin does not exist")
            ])
            return
        }

        let networkAuthorized = plugin.isNetworkAuthorized
        guard !plugin.requiresNetwork || networkAuthorized else {
            sendOk(id: id, data: [
                "ok": false,
                "plugin_id": plugin.id,
                "plugin_name": plugin.name,
                "requires_network": true,
                "network_authorized": false,
                "error_code": "NETWORK_PERMISSION_REQUIRED",
                "error": String(
                    format: NSLocalizedString("插件「%@」需要网络权限。请先在脚本插件设置中授权。", comment: "DeckClip socket script plugin run: network permission required"),
                    plugin.name
                )
            ])
            return
        }

        let result = await ScriptPluginService.shared.executeTransformAsync(
            pluginId: plugin.id,
            input: input
        )
        let refreshedPlugin = ScriptPluginService.shared.plugin(by: plugin.id)
        let refreshedNetworkAuthorized = refreshedPlugin?.isNetworkAuthorized ?? networkAuthorized

        if result.success, let output = result.output {
            sendOk(id: id, data: [
                "ok": true,
                "plugin_id": plugin.id,
                "plugin_name": plugin.name,
                "requires_network": plugin.requiresNetwork,
                "network_authorized": refreshedNetworkAuthorized,
                "output": output
            ])
        } else {
            let message = result.error?.trimmingCharacters(in: .whitespacesAndNewlines)
            sendOk(id: id, data: [
                "ok": false,
                "plugin_id": plugin.id,
                "plugin_name": plugin.name,
                "requires_network": plugin.requiresNetwork,
                "network_authorized": refreshedNetworkAuthorized,
                "error": message?.isEmpty == false
                    ? message!
                    : NSLocalizedString("执行失败", comment: "Script execution failed")
            ])
        }
    }

    private func scriptPluginMetadataPayload(_ item: AIScriptPluginMetadata) -> [String: Any] {
        var payload: [String: Any] = [
            "plugin_id": item.pluginId,
            "plugin_name": item.pluginName,
            "description": item.description,
            "version": item.version,
            "main": item.mainFile,
            "requires_network": item.requiresNetwork,
            "plugin_path": item.pluginPath,
            "network_authorized": false
        ]

        if let plugin = ScriptPluginService.shared.plugin(by: item.pluginId) {
            payload["network_authorized"] = plugin.isNetworkAuthorized
            if let scriptHash = plugin.scriptHash {
                payload["script_hash"] = scriptHash
            }
            if let icon = plugin.icon {
                payload["icon"] = icon
            }
        }

        return payload
    }

    @MainActor
    private func handleAIChatClipboardRead(id: String) async {
        do {
            let payload = try await currentChatClipboardPayload()
            sendOk(id: id, data: payload)
        } catch {
            sendError(id: id, code: "CHAT_CLIPBOARD_ERROR", message: error.localizedDescription)
        }
    }

    @MainActor
    private func currentChatClipboardPayload() async throws -> [String: Any] {
        guard let item = ClipboardItem(with: NSPasteboard.general) else {
            throw DeckClipChatClipboardError.unavailable
        }

        if item.itemType == .image || item.isFileURLImage {
            let attachment = try await imageAttachmentForChat(from: item)
            let payload = DeckClipChatAttachmentPayload(attachment).dictionary
            return [
                "attachment": payload,
                "attachments": [payload]
            ]
        }

        let text = item.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            throw DeckClipChatClipboardError.unavailable
        }
        return ["text": text]
    }

    @MainActor
    private func imageAttachmentForChat(from item: ClipboardItem) async throws -> AIMessageAttachment {
        if let attachment = AIMessageAttachment.fromClipboardItem(item) {
            return attachment
        }

        let ocrText: String?
        if item.isFileURLImage,
           let path = item.filePaths?.first {
            ocrText = await withCheckedContinuation { continuation in
                OCRService.shared.recognizeText(from: URL(fileURLWithPath: path)) { result in
                    continuation.resume(returning: result)
                }
            }
        } else if let imageData = item.resolvedData() {
            ocrText = await withCheckedContinuation { continuation in
                OCRService.shared.recognizeText(from: imageData) { result in
                    continuation.resume(returning: result)
                }
            }
        } else {
            ocrText = nil
        }

        let trimmed = ocrText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !trimmed.isEmpty else {
            throw DeckClipChatClipboardError.imageTextUnavailable
        }

        return AIMessageAttachment(
            type: .imageOCR,
            displayText: chatAttachmentPreviewText(trimmed),
            fullContent: trimmed,
            ocrText: trimmed,
            sourceItemId: item.id.map(String.init) ?? item.uniqueId
        )
    }

    private func chatAttachmentPreviewText(_ text: String, maxCharacters: Int = 9) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let short = String(trimmed.prefix(maxCharacters))
        return trimmed.count > maxCharacters ? short + "..." : short
    }

    // MARK: - AI Handlers

    private func handleAIRun(id: String, args: [String: Any]) async {
        guard let prompt = nonEmpty(args["prompt"] as? String) else {
            sendError(
                id: id,
                code: "BAD_REQUEST",
                message: NSLocalizedString("prompt cannot be empty", comment: "DeckClip socket bad request: prompt required")
            )
            return
        }

        let text = nonEmpty(args["text"] as? String)
        var userMessage = "External request prompt:\n\(prompt)"
        if let t = text {
            userMessage += "\n\nInput text:\n\(t)"
        }
        userMessage += "\n\nPlease return the final actionable result directly."

        do {
            let result = try await executeAI(userText: userMessage)
            var data: [String: Any] = [
                "text": result.text,
                "conversation_id": result.conversationId
            ]

            if (args["save"] as? Bool) == true, !result.text.isEmpty {
                let tagId = resolveTagId(from: args)
                await MainActor.run {
                    let item = ClipboardItem.makeFromCLI(
                        text: result.text,
                        tagId: tagId,
                        appName: "DeckClip AI"
                    )
                    DeckDataStore.shared.insertItem(item)
                }
                data["saved"] = true
            }

            sendOk(id: id, data: data)
        } catch {
            sendError(id: id, code: "AI_ERROR", message: error.localizedDescription)
        }
    }

    private func handleAISearch(id: String, args: [String: Any]) async {
        guard let query = nonEmpty(args["query"] as? String) else {
            sendError(
                id: id,
                code: "BAD_REQUEST",
                message: NSLocalizedString("query cannot be empty", comment: "DeckClip socket bad request: query required")
            )
            return
        }

        let mode = nonEmpty(args["mode"] as? String) ?? "auto"
        let limit = min(max((args["limit"] as? Int) ?? 10, 1), 50)

        let userMessage = """
        External request prompt:
        Search the clipboard history.

        Complete one clipboard search and follow these rules strictly:
        1. You must call the search_clipboard tool.
        2. Use fixed tool parameters: query=\(query), mode=\(mode), limit=\(limit).
        3. Output a short conclusion first, then list key item_id values.
        """

        do {
            let result = try await executeAI(userText: userMessage)
            sendOk(id: id, data: [
                "text": result.text,
                "conversation_id": result.conversationId
            ])
        } catch {
            sendError(id: id, code: "AI_ERROR", message: error.localizedDescription)
        }
    }

    private func handleAITransform(id: String, args: [String: Any]) async {
        guard let prompt = nonEmpty(args["prompt"] as? String) else {
            sendError(
                id: id,
                code: "BAD_REQUEST",
                message: NSLocalizedString("prompt cannot be empty", comment: "DeckClip socket bad request: prompt required")
            )
            return
        }
        guard let text = nonEmpty(args["text"] as? String) else {
            sendError(
                id: id,
                code: "BAD_REQUEST",
                message: NSLocalizedString("text cannot be empty", comment: "DeckClip socket bad request: text required")
            )
            return
        }

        let userMessage = """
        External request prompt:
        \(prompt)

        Text to process:
        \(text)

        Please produce the final transformed output based on the content above.
        """

        do {
            let result = try await executeAI(userText: userMessage)
            sendOk(id: id, data: [
                "text": result.text,
                "conversation_id": result.conversationId
            ])
        } catch {
            sendError(id: id, code: "AI_ERROR", message: error.localizedDescription)
        }
    }

    // MARK: - Login Handlers

    @MainActor
    private func handleLoginStatus(id: String) {
        let data = DeckClipAIConfigurationService.shared.statusPayload()
        sendOk(id: id, data: data)
    }

    @MainActor
    private func handleLoginClear(id: String, provider: String) {
        do {
            let data = try DeckClipAIConfigurationService.shared.clear(providerID: provider)
            sendOk(id: id, data: data)
        } catch {
            sendError(id: id, code: "LOGIN_ERROR", message: error.localizedDescription)
        }
    }

    @MainActor
    private func handleLoginChatGPTCancel(id: String) {
        let data = DeckClipAIConfigurationService.shared.cancelChatGPTLogin()
        sendOk(id: id, data: data)
    }

    @MainActor
    private func handleLoginChatGPTStart(id: String) async {
        do {
            let data = try await DeckClipAIConfigurationService.shared.startChatGPTLogin()
            sendOk(id: id, data: data)
        } catch {
            sendError(id: id, code: "LOGIN_ERROR", message: error.localizedDescription)
        }
    }

    @MainActor
    private func handleLoginChatGPTWait(id: String) async {
        do {
            let data = try await DeckClipAIConfigurationService.shared.waitForChatGPTLogin()
            sendOk(id: id, data: data)
        } catch {
            sendError(id: id, code: "LOGIN_ERROR", message: error.localizedDescription)
        }
    }

    @MainActor
    private func handleLoginOpenAIConfigure(id: String, baseURL: String, model: String, apiKey: String) {
        do {
            let data = try DeckClipAIConfigurationService.shared.configureOpenAI(
                baseURL: baseURL,
                model: model,
                apiKey: apiKey
            )
            sendOk(id: id, data: data)
        } catch {
            sendError(id: id, code: "LOGIN_ERROR", message: error.localizedDescription)
        }
    }

    @MainActor
    private func handleLoginAnthropicConfigure(id: String, baseURL: String, model: String, apiKey: String) {
        do {
            let data = try DeckClipAIConfigurationService.shared.configureAnthropic(
                baseURL: baseURL,
                model: model,
                apiKey: apiKey
            )
            sendOk(id: id, data: data)
        } catch {
            sendError(id: id, code: "LOGIN_ERROR", message: error.localizedDescription)
        }
    }

    @MainActor
    private func handleLoginOllamaConfigure(id: String, baseURL: String, model: String) {
        do {
            let data = try DeckClipAIConfigurationService.shared.configureOllama(
                baseURL: baseURL,
                model: model
            )
            sendOk(id: id, data: data)
        } catch {
            sendError(id: id, code: "LOGIN_ERROR", message: error.localizedDescription)
        }
    }

    // MARK: - AI Execution

    private struct AIResult {
        let text: String
        let conversationId: String
    }

    private func executeAI(userText: String) async throws -> AIResult {
        let (conversation, stream) = try await AIService.shared.sendUserMessage(
            text: userText,
            attachment: nil,
            in: nil
        )

        var streamedText = ""
        var doneMessage: AIMessage?

        for try await event in stream {
            switch event {
            case .textDelta(let delta):
                streamedText.append(delta)
            case .done(let message):
                doneMessage = message
            default:
                continue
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

        return AIResult(text: finalText, conversationId: conversation.id.uuidString)
    }

    // MARK: - Helpers

    private func resolveTagId(from args: [String: Any]) -> Int {
        if let tagId = args["tagId"] as? Int { return tagId }
        if let tagIdStr = args["tagId"] as? String, let tid = Int(tagIdStr) { return tid }

        if let tagName = args["tag"] as? String {
            let trimmed = tagName.trimmingCharacters(in: .whitespacesAndNewlines)
            if let tid = Int(trimmed) { return tid }
            let allTags = DeckTag.systemTags + DeckUserDefaults.userTags
            if let tag = allTags.first(where: { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }) {
                return tag.id
            }
        }
        return -1
    }

    private func nonEmpty(_ value: String?) -> String? {
        guard let v = value?.trimmingCharacters(in: .whitespacesAndNewlines), !v.isEmpty else {
            return nil
        }
        return v
    }

    // MARK: - Frame I/O

    private nonisolated func sendOk(id: String, data: [String: Any]) {
        sendResponse(id: id, ok: true, data: data, error: nil)
    }

    private nonisolated func sendError(id: String?, code: String, message: String) {
        sendResponse(
            id: id ?? "unknown",
            ok: false,
            data: nil,
            error: ["code": code, "message": message]
        )
    }

    private nonisolated func sendAuthResponse(ok: Bool, sessionToken: String? = nil, expiresAt: UInt64? = nil, error: String? = nil) {
        var dict: [String: Any] = ["type": ok ? "auth_ok" : "auth_err"]
        if let t = sessionToken { dict["session_token"] = t }
        if let e = expiresAt { dict["expires_at"] = e }
        if let e = error { dict["error"] = e }
        sendFrame(dict: dict)
    }

    private nonisolated func sendResponse(
        id: String,
        ok: Bool,
        data: [String: Any]?,
        error: [String: Any]?,
        clipboardSearch: ClipboardSearchAuthorization? = nil
    ) {
        var dict: [String: Any] = [
            "v": DeckClipProtocol.protocolVersion,
            "id": id,
            "ok": ok
        ]
        if let d = data { dict["data"] = d }
        if let e = error { dict["error"] = e }
        sendFrame(dict: dict, clipboardSearch: clipboardSearch)
    }

    private nonisolated func sendChatEvent(id: String, event: String, data: [String: Any]) {
        sendFrame(dict: [
            "v": DeckClipProtocol.protocolVersion,
            "id": id,
            "event": event,
            "data": data
        ])
    }

    private nonisolated func sendFrame(dict: [String: Any], clipboardSearch: ClipboardSearchAuthorization? = nil) {
        let boxedDict = UncheckedSendable(dict)
        queue.async { [weak self, boxedDict] in
            guard let self else { return }
            if let clipboardSearch, !clipboardSearch.isCurrent {
                self.sendClipboardHistoryAuthenticationRequired(id: boxedDict.value["id"] as? String)
                return
            }
            self.sendFrameOnQueue(dict: boxedDict.value)
        }
    }

    private nonisolated func sendFrameOnQueue(dict: [String: Any]) {
        guard !isClosed() else { return }
        guard JSONSerialization.isValidJSONObject(dict) else {
            log.error("DeckClip: refusing to send invalid JSON frame")
            return
        }
        guard let payload = try? JSONSerialization.data(withJSONObject: dict) else {
            log.error("DeckClip: failed to serialize JSON frame")
            return
        }
        guard payload.count <= Int(DeckClipProtocol.maxPayloadSize) else {
            log.error("DeckClip: refusing to send oversized JSON frame")
            close()
            return
        }
        let len = UInt32(payload.count)

        var frame = Data(capacity: DeckClipProtocol.headerSize + payload.count)
        frame.append(DeckClipProtocol.magic.0)
        frame.append(DeckClipProtocol.magic.1)
        frame.append(UInt8((len >> 24) & 0xFF))
        frame.append(UInt8((len >> 16) & 0xFF))
        frame.append(UInt8((len >> 8) & 0xFF))
        frame.append(UInt8(len & 0xFF))
        frame.append(payload)

        frame.withUnsafeBytes { buf in
            var offset = 0
            while offset < buf.count {
                guard !isClosed() else { break }
                let n = Darwin.write(fd, buf.baseAddress! + offset, buf.count - offset)
                if n <= 0 {
                    close()
                    break
                }
                offset += n
            }
        }
    }
}

// MARK: - ClipboardItem convenience

private extension ClipboardItem {
    /// Create a text ClipboardItem from CLI input.
    static func makeFromCLI(text: String, tagId: Int, appName: String = "DeckClip") -> ClipboardItem {
        let previewText = text.count > 250 ? String(text.prefix(250)) : text
        let previewData = previewText.data(using: .utf8)
        let data = text.data(using: .utf8) ?? Data()
        return ClipboardItem(
            pasteboardType: .string,
            data: data,
            previewData: previewData,
            timestamp: Int64(Date().timeIntervalSince1970),
            appPath: "deckclip://localhost",
            appName: appName,
            searchText: text,
            contentLength: text.utf16.count,
            tagId: tagId
        )
    }
}
