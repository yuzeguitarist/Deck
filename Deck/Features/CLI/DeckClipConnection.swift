// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

final class DeckClipConnection: @unchecked Sendable {
    private nonisolated let fd: Int32
    nonisolated let pid: pid_t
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

    func nonEmpty(_ value: String?) -> String? {
        guard let v = value?.trimmingCharacters(in: .whitespacesAndNewlines), !v.isEmpty else {
            return nil
        }
        return v
    }

    // MARK: - Frame I/O

    nonisolated func sendOk(id: String, data: [String: Any]) {
        sendResponse(id: id, ok: true, data: data, error: nil)
    }

    nonisolated func sendError(id: String?, code: String, message: String) {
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

    nonisolated func sendResponse(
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
