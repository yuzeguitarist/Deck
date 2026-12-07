// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Foundation
import Network
import Observation

// MARK: - HTTP helpers (local mirror of CLIBridgeService subset)

private struct IOSSyncRequest: Sendable {
    let method: String
    let path: String
    let query: [String: String]
    let headers: [String: String]
    let body: Data
    /// Temp file written by the streaming receive of `POST /ios-sync/v1/binary/push` (delete after processing).
    let bodyFileURL: URL?
}

private nonisolated struct IOSSyncHTTPResponse: Sendable {
    let statusCode: Int
    let reason: String
    let headers: [String: String]
    let body: Data

    static func okJSON(_ encodable: some Encodable) -> IOSSyncHTTPResponse {
        let body = (try? JSONEncoder().encode(encodable)) ?? Data("{}".utf8)
        return IOSSyncHTTPResponse(
            statusCode: 200,
            reason: "OK",
            headers: ["Content-Type": "application/json; charset=utf-8"],
            body: body
        )
    }

    static func okPlainText(_ text: String) -> IOSSyncHTTPResponse {
        IOSSyncHTTPResponse(
            statusCode: 200,
            reason: "OK",
            headers: ["Content-Type": "text/plain; charset=utf-8"],
            body: Data(text.utf8)
        )
    }

    static func noContent() -> IOSSyncHTTPResponse {
        IOSSyncHTTPResponse(statusCode: 204, reason: "No Content", headers: [:], body: Data())
    }

    static func unauthorizedPlain(_ message: String) -> IOSSyncHTTPResponse {
        IOSSyncHTTPResponse(
            statusCode: 401,
            reason: "Unauthorized",
            headers: ["Content-Type": "text/plain; charset=utf-8"],
            body: Data(message.utf8)
        )
    }

    static func badRequestPlain(_ message: String) -> IOSSyncHTTPResponse {
        IOSSyncHTTPResponse(
            statusCode: 400,
            reason: "Bad Request",
            headers: ["Content-Type": "text/plain; charset=utf-8"],
            body: Data(message.utf8)
        )
    }

    static func lockedPlain(_ message: String) -> IOSSyncHTTPResponse {
        IOSSyncHTTPResponse(
            statusCode: 423,
            reason: "Locked",
            headers: ["Content-Type": "text/plain; charset=utf-8"],
            body: Data(message.utf8)
        )
    }

    static func notFound() -> IOSSyncHTTPResponse {
        IOSSyncHTTPResponse(
            statusCode: 404,
            reason: "Not Found",
            headers: ["Content-Type": "text/plain; charset=utf-8"],
            body: Data("Not Found".utf8)
        )
    }

    static func methodNotAllowed() -> IOSSyncHTTPResponse {
        IOSSyncHTTPResponse(
            statusCode: 405,
            reason: "Method Not Allowed",
            headers: [
                "Content-Type": "text/plain; charset=utf-8",
                "Allow": "GET, POST"
            ],
            body: Data("Method Not Allowed".utf8)
        )
    }

    static func shortcutDownload(_ data: Data) -> IOSSyncHTTPResponse {
        IOSSyncHTTPResponse(
            statusCode: 200,
            reason: "OK",
            headers: [
                "Content-Type": "application/x-shortcut",
                "Content-Disposition": "attachment; filename=\"Deck iOS Sync.shortcut\""
            ],
            body: data
        )
    }

    static func okBinary(data: Data, contentType: String, contentDisposition: String) -> IOSSyncHTTPResponse {
        IOSSyncHTTPResponse(
            statusCode: 200,
            reason: "OK",
            headers: [
                "Content-Type": contentType,
                "Content-Disposition": contentDisposition
            ],
            body: data
        )
    }

    static func gonePlain(_ message: String) -> IOSSyncHTTPResponse {
        IOSSyncHTTPResponse(
            statusCode: 410,
            reason: "Gone",
            headers: ["Content-Type": "text/plain; charset=utf-8"],
            body: Data(message.utf8)
        )
    }

}

// MARK: - JSON DTOs

private struct IOSSyncPairingBody: Decodable {
    let pairingCode: String?
}

private struct IOSSyncPushJSONBody: Decodable {
    let pairingCode: String?
    let text: String?
}

private struct IOSSyncPushJSONResponse: Encodable {
    let ok: Bool
    let itemId: Int64?
    let error: String?
}

/// JSON envelope for Pull/Push responses that are not `text/plain`; parsed by iOS Shortcuts and script clients (`nil` fields are omitted from JSON so Shortcuts can branch on whether a value exists).
/// `POST /ios-sync/v1/item/pull` response (parsed by key in Shortcuts; `nil` is omitted from JSON).
private struct IOSSyncItemPullJSONResponse: Encodable {
    let ok: Bool
    let empty: Bool
    let itemKind: String?
    let text: String?
    let fileName: String?
    let mimeType: String?
    let downloadToken: String?
    let error: String?
    let message: String?

    enum CodingKeys: String, CodingKey {
        case ok, empty, itemKind, text, fileName, mimeType, downloadToken, error, message
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(ok, forKey: .ok)
        try c.encode(empty, forKey: .empty)
        try c.encodeIfPresent(itemKind, forKey: .itemKind)
        try c.encodeIfPresent(text, forKey: .text)
        try c.encodeIfPresent(fileName, forKey: .fileName)
        try c.encodeIfPresent(mimeType, forKey: .mimeType)
        try c.encodeIfPresent(downloadToken, forKey: .downloadToken)
        try c.encodeIfPresent(error, forKey: .error)
        try c.encodeIfPresent(message, forKey: .message)
    }
}

/// `POST /ios-sync/v1/binary/push` response.
private nonisolated struct IOSSyncBinaryPushJSONResponse: Encodable {
    let ok: Bool
    let empty: Bool
    let error: String?
    let message: String?
    let itemId: Int64?
    let itemType: String?
    let fileName: String?

    enum CodingKeys: String, CodingKey {
        case ok, empty, error, message, itemId, itemType, fileName
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(ok, forKey: .ok)
        try c.encode(empty, forKey: .empty)
        try c.encodeIfPresent(error, forKey: .error)
        try c.encodeIfPresent(message, forKey: .message)
        try c.encodeIfPresent(itemId, forKey: .itemId)
        try c.encodeIfPresent(itemType, forKey: .itemType)
        try c.encodeIfPresent(fileName, forKey: .fileName)
    }
}

private struct IOSSyncShortcutJSONEnvelope: Encodable {
    let ok: Bool
    let empty: Bool
    let text: String?
    let error: String?
    let message: String?
    let itemId: Int64?

    enum CodingKeys: String, CodingKey {
        case ok, empty, text, error, message, itemId
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(ok, forKey: .ok)
        try c.encode(empty, forKey: .empty)
        try c.encodeIfPresent(text, forKey: .text)
        try c.encodeIfPresent(error, forKey: .error)
        try c.encodeIfPresent(message, forKey: .message)
        try c.encodeIfPresent(itemId, forKey: .itemId)
    }
}

// MARK: - Download token

private final class IOSSyncDownloadTokenBox: @unchecked Sendable {
    private let lock = NSLock()
    private var token: String = ""
    private var expiresAt: Date = .distantPast

    func rotate() -> String {
        lock.lock()
        defer { lock.unlock() }
        let t = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        token = t
        expiresAt = Date().addingTimeInterval(86400)
        return t
    }

    func isValid(_ t: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return !token.isEmpty && token == t && Date() < expiresAt
    }
}

/// Shared with `IOSSyncService`; HTTP routing runs off the main thread and needs the token, so it cannot rely on `@MainActor` isolation.
private let iosSyncShortcutDownloadTokenBox = IOSSyncDownloadTokenBox()

// MARK: - Service

@Observable
@MainActor
final class IOSSyncService {
    static let shared = IOSSyncService()

    private static let maxHeaderBytes = 24 * 1024
    private static let maxBodyBytes = 2 * 1024 * 1024
    /// Per-file limit for `POST /ios-sync/v1/binary/push`; requires streaming to disk so the whole body is never held in memory.
    private static let maxBinaryPushBytes = 25 * 1024 * 1024
    private static let candidatePorts: [UInt16] = [38191, 38192, 38193, 38194]

    private nonisolated let ioQueue = DispatchQueue(label: "deck.ios.sync.io", qos: .utility)
    private var listeners: [NWListener] = []
    private var activeConnections: [ObjectIdentifier: IOSSyncHTTPConnection] = [:]
    private let connectionsLock = NSLock()

    private(set) var isListening = false
    private(set) var activePorts: [Int] = []
    private(set) var primaryHostIPv4: String?
    private(set) var lastError: String?
    /// Reason recorded when the last "download shortcut" response was not successfully signed (iOS rejects unsigned .shortcut files).
    private(set) var shortcutSigningWarning: String?

    private init() {}

    func rotateDownloadToken() -> String {
        iosSyncShortcutDownloadTokenBox.rotate()
    }

    /// Updated after a successful HTTP shortcut download (must be called from the main actor; used by `iosSyncDispatchHTTPRequest`).
    fileprivate func applyShortcutSigningWarningForDownload(_ value: String?) {
        shortcutSigningWarning = value
    }

    func shortcutDownloadURL(host: String?, port: Int?, token: String) -> String? {
        guard let host, let port else { return nil }
        return "http://\(host):\(port)/ios-sync/v1/shortcut/\(token)"
    }

    enum ShortcutExportError: Error {
        case noHostAddress
    }

    /// For Settings "Save to…" and diagnostics: uses the same build and signing logic as the HTTP download (build and `shortcuts sign` run on a background actor).
    func buildIOSSyncShortcutForExport() async throws -> (data: Data, signingWarning: String?) {
        guard let host = primaryHostIPv4 ?? IOSSyncLANNetwork.anyPrivateIPv4Address() else {
            throw ShortcutExportError.noHostAddress
        }
        let ports = activePorts.isEmpty ? Self.candidatePorts.map(Int.init) : activePorts
        let workflowName = NSLocalizedString("Deck iOS 同步", comment: "iOS Sync shortcut title")
        return try await IOSSyncShortcutSigningWorker.shared.buildAndSign(
            host: host,
            ports: ports,
            workflowName: workflowName
        )
    }

    func applyUserDefaultsState() {
        if DeckUserDefaults.iosSyncEnabled {
            Task { await start() }
        } else {
            stop()
        }
    }

    /// Lets Settings refresh the QR code and host display after an IP change (does not rebind the port).
    func refreshPrimaryHostFromNetwork() async {
        let iface = await IOSSyncLANNetwork.findPrimaryInterfaceAsync()
        let host = IOSSyncLANNetwork.ipv4Address(for: iface?.name) ?? IOSSyncLANNetwork.anyPrivateIPv4Address()
        primaryHostIPv4 = host
    }

    func stop() {
        for l in listeners {
            l.cancel()
        }
        listeners.removeAll()
        let connections: [IOSSyncHTTPConnection]
        connectionsLock.lock()
        connections = Array(activeConnections.values)
        activeConnections.removeAll()
        connectionsLock.unlock()
        for c in connections {
            c.cancel()
        }
        updateUIState(listening: false, ports: [], error: nil)
    }

    func start() async {
        stop()
        guard DeckUserDefaults.iosSyncEnabled else { return }

        let iface = await IOSSyncLANNetwork.findPrimaryInterfaceAsync()
        let host = IOSSyncLANNetwork.ipv4Address(for: iface?.name) ?? IOSSyncLANNetwork.anyPrivateIPv4Address()
        await MainActor.run {
            self.primaryHostIPv4 = host
        }

        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        if let iface {
            await log.info("IOSSync: Preferred LAN interface \(iface.name); listener accepts all LAN interfaces")
        }

        var bound: [NWListener] = []
        var portInts: [Int] = []
        var lastBindError: Error?

        for p in Self.candidatePorts {
            guard let port = NWEndpoint.Port(rawValue: p) else { continue }
            do {
                let listener = try NWListener(using: parameters, on: port)
                listener.newConnectionHandler = Self.makeNewConnectionHandler(for: self)
                listener.stateUpdateHandler = Self.makeListenerStateHandler(
                    for: self,
                    listener: listener,
                    port: Int(p)
                )
                listener.start(queue: ioQueue)
                bound.append(listener)
                portInts.append(Int(p))
            } catch {
                lastBindError = error
                await log.warn("IOSSync: bind failed on \(p): \(error.localizedDescription)")
            }
        }

        await MainActor.run {
            self.listeners = bound
            if portInts.isEmpty {
                let msg = lastBindError?.localizedDescription ?? "无可用端口"
                self.updateUIState(listening: false, ports: [], error: msg)
            } else {
                DeckUserDefaults.iosSyncPortHints = portInts.map(String.init).joined(separator: ",")
                self.updateUIState(listening: true, ports: portInts, error: nil)
            }
        }
    }

    private nonisolated static func makeNewConnectionHandler(
        for service: IOSSyncService
    ) -> @Sendable (NWConnection) -> Void {
        { [weak service] connection in
            let connectionBox = UncheckedSendable(connection)
            Task { @MainActor [weak service, connectionBox] in
                service?.handleConnection(connectionBox.value)
            }
        }
    }

    private nonisolated static func makeListenerStateHandler(
        for service: IOSSyncService,
        listener: NWListener,
        port: Int
    ) -> @Sendable (NWListener.State) -> Void {
        let listenerBox = UncheckedSendable(listener)
        return { [weak service, listenerBox] state in
            Task { @MainActor [weak service, listenerBox] in
                service?.handleListenerState(listener: listenerBox.value, state: state, port: port)
            }
        }
    }

    private func handleListenerState(listener: NWListener, state: NWListener.State, port: Int) {
        switch state {
        case .failed(let err):
            log.error("IOSSync: listener \(port) failed: \(err)")
            listener.cancel()
            Task { @MainActor in
                self.listeners.removeAll { $0 === listener }
                if self.listeners.isEmpty {
                    self.updateUIState(listening: false, ports: [], error: err.localizedDescription)
                }
            }
        default:
            break
        }
    }

    private func updateUIState(listening: Bool, ports: [Int], error: String?) {
        isListening = listening
        activePorts = ports
        lastError = error
        if !listening {
            DeckUserDefaults.iosSyncPortHints = ""
            shortcutSigningWarning = nil
        }
    }

    private func handleConnection(_ connection: NWConnection) {
        guard DeckUserDefaults.iosSyncEnabled else {
            connection.cancel()
            return
        }

        if case let .hostPort(host, _) = connection.endpoint {
            guard IOSSyncLANNetwork.isPrivateRFC1918(host: host) else {
                connection.cancel()
                return
            }
        } else {
            connection.cancel()
            return
        }

        let oid = ObjectIdentifier(connection)
        let handler =         IOSSyncHTTPConnection(
            connection: connection,
            queue: ioQueue,
            maxHeaderBytes: Self.maxHeaderBytes,
            maxBodyBytes: Self.maxBodyBytes,
            maxBinaryPushBytes: Self.maxBinaryPushBytes
        ) { req, respond in
            Task {
                let res = await iosSyncDispatchHTTPRequest(req)
                respond(res)
            }
        } onFinish: { [weak self] in
            self?.removeConnection(id: oid)
        }

        connectionsLock.lock()
        activeConnections[oid] = handler
        connectionsLock.unlock()
        handler.startReceiving()
    }

    private func removeConnection(id: ObjectIdentifier) {
        connectionsLock.lock()
        activeConnections.removeValue(forKey: id)
        connectionsLock.unlock()
    }

    static func firstPullableItem(in items: [ClipboardItem]) -> ClipboardItem? {
        for item in items {
            if isPullableItem(item) { return item }
        }
        return nil
    }

    static func isPullableItem(_ item: ClipboardItem) -> Bool {
        switch item.itemType {
        case .text, .code:
            return !item.searchText.isEmpty
        case .url, .color:
            return !item.searchText.isEmpty
        case .richText:
            return !item.searchText.isEmpty
        case .image, .file:
            return false
        }
    }

    /// Latest deliverable item: text takes priority over images/single files hit in the time-ordered scan (matches the batch order of `fetchLatestIOSSyncUnifiedPullableItemFromSQL`).
    static func firstUnifiedPullableItem(in items: [ClipboardItem]) -> ClipboardItem? {
        for item in items {
            if isUnifiedPullableItem(item) { return item }
        }
        return nil
    }

    static func isUnifiedPullableItem(_ item: ClipboardItem) -> Bool {
        switch item.itemType {
        case .text, .code, .url, .color, .richText:
            let t = item.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
            return !t.isEmpty
        case .image, .file:
            return Self.isIOSSyncUnifiedBinaryPullable(item)
        }
    }

    private static func isIOSSyncUnifiedBinaryPullable(_ item: ClipboardItem) -> Bool {
        if item.pasteboardType == .fileURL {
            let paths = item.normalizedFilePaths
            guard paths.count == 1 else { return false }
            return FileManager.default.fileExists(atPath: paths[0])
        }
        if item.itemType == .image {
            if let d = item.resolvedData(), !d.isEmpty { return true }
            return false
        }
        return false
    }
}

// MARK: - HTTP routing (dispatched via `Task{}` on the NWConnection queue, never preempting MainActor; pull SQL and push INSERT run on the serial DB queue)

private enum IOSSyncHTTPConfig {
    static let candidatePorts: [UInt16] = [38191, 38192, 38193, 38194]
}

nonisolated fileprivate func iosSyncShortcutUserMessage(for errorCode: String) -> String {
    switch errorCode {
    case "invalid_pairing":
        return NSLocalizedString(
            "配对码无效。请在快捷指令中输入与 Mac 端 Deck 设置一致的配对码。",
            comment: "iOS sync shortcut error invalid_pairing"
        )
    case "paused":
        return NSLocalizedString(
            "Mac 端剪贴板监听已暂停，请先在 Deck 中恢复后再试。",
            comment: "iOS sync shortcut error paused"
        )
    case "empty":
        return NSLocalizedString(
            "没有可上传的文本（剪贴板为空或只有非文本内容）。",
            comment: "iOS sync shortcut error empty"
        )
    case "download_token_invalid":
        return NSLocalizedString(
            "下载令牌无效或已过期，请重新在 Mac 端拉取。",
            comment: "iOS sync shortcut error download_token_invalid"
        )
    case "payload_too_large":
        return NSLocalizedString(
            "单个文件过大，超过 iOS 同步当前限制。",
            comment: "iOS sync shortcut error payload_too_large"
        )
    default:
        return NSLocalizedString(
            "同步失败，请检查网络与 Mac 端 iOS 同步开关。",
            comment: "iOS sync shortcut error generic"
        )
    }
}

fileprivate func iosSyncParsePairingCode(from request: IOSSyncRequest) -> String? {
    if let json = try? JSONDecoder().decode(IOSSyncPairingBody.self, from: request.body),
       let code = json.pairingCode?.trimmingCharacters(in: .whitespacesAndNewlines),
       !code.isEmpty {
        return code
    }
    let ct = request.headers["content-type"]?.lowercased() ?? ""
    if ct.contains("application/x-www-form-urlencoded"),
       let s = String(data: request.body, encoding: .utf8) {
        let parts = s.split(separator: "&")
        for part in parts {
            let kv = part.split(separator: "=", maxSplits: 1).map(String.init)
            if kv.count == 2, kv[0] == "pairingCode" {
                return kv[1].removingPercentEncoding?.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
    }
    return nil
}

fileprivate func iosSyncAuthenticate(_ request: IOSSyncRequest) -> Bool {
    guard let code = iosSyncParsePairingCode(from: request) else { return false }
    return IOSSyncPairingStore.verify(code)
}

/// When `Accept` contains both `text/plain` and `application/json`, the JSON envelope wins (matches current Shortcuts).
fileprivate func iosSyncHttpPrefersPlainText(_ request: IOSSyncRequest) -> Bool {
    let accept = request.headers["accept"]?.lowercased() ?? ""
    return accept.contains("text/plain") && !accept.contains("application/json")
}

fileprivate func iosSyncMakeTextItem(text: String) -> ClipboardItem {
    let previewText = text.count > 250 ? String(text.prefix(250)) : text
    let previewData = previewText.data(using: .utf8)
    let contentLength = text.utf16.count
    let data = text.data(using: .utf8) ?? Data()
    return ClipboardItem(
        pasteboardType: .string,
        data: data,
        previewData: previewData,
        timestamp: Int64(Date().timeIntervalSince1970),
        appPath: "ios-sync://iphone",
        appName: NSLocalizedString("iOS 同步", comment: "App name for iOS sync clipboard item"),
        searchText: text,
        contentLength: contentLength,
        tagId: -1
    )
}

fileprivate func iosSyncExtractPushText(from request: IOSSyncRequest) -> String? {
    if let j = try? JSONDecoder().decode(IOSSyncPushJSONBody.self, from: request.body),
       let t = j.text {
        return t
    }
    let ct = request.headers["content-type"]?.lowercased() ?? ""
    if ct.contains("application/x-www-form-urlencoded"),
       let s = String(data: request.body, encoding: .utf8) {
        let parts = s.split(separator: "&")
        for part in parts {
            let kv = part.split(separator: "=", maxSplits: 1).map(String.init)
            if kv.count == 2, kv[0] == "text" {
                return kv[1].removingPercentEncoding
            }
        }
    }
    return nil
}

fileprivate func iosSyncHandlePairVerify(_ request: IOSSyncRequest) async -> IOSSyncHTTPResponse {
    guard iosSyncAuthenticate(request) else {
        return .okJSON(IOSSyncPushJSONResponse(ok: false, itemId: nil, error: "invalid_pairing"))
    }
    return .okJSON(IOSSyncPushJSONResponse(ok: true, itemId: nil, error: nil))
}

fileprivate func iosSyncHandlePullPlainText(_ request: IOSSyncRequest) async -> IOSSyncHTTPResponse {
    guard iosSyncAuthenticate(request) else {
        return .unauthorizedPlain("invalid_pairing")
    }
    let item = await DeckDataStore.fetchLatestIOSSyncPullableItemFromSQL()
    guard let item else {
        return .noContent()
    }
    let text = item.searchText
    return text.isEmpty ? .noContent() : .okPlainText(text)
}

fileprivate func iosSyncHandlePullJSONEnvelope(_ request: IOSSyncRequest) async -> IOSSyncHTTPResponse {
    guard iosSyncAuthenticate(request) else {
        return .okJSON(IOSSyncShortcutJSONEnvelope(
            ok: false,
            empty: true,
            text: nil,
            error: "invalid_pairing",
            message: iosSyncShortcutUserMessage(for: "invalid_pairing"),
            itemId: nil
        ))
    }

    let item = await DeckDataStore.fetchLatestIOSSyncPullableItemFromSQL()
    guard let item else {
        return .okJSON(IOSSyncShortcutJSONEnvelope(
            ok: true,
            empty: true,
            text: nil,
            error: nil,
            message: nil,
            itemId: nil
        ))
    }

    let text = item.searchText
    if text.isEmpty {
        return .okJSON(IOSSyncShortcutJSONEnvelope(
            ok: true,
            empty: true,
            text: nil,
            error: nil,
            message: nil,
            itemId: nil
        ))
    }
    return .okJSON(IOSSyncShortcutJSONEnvelope(
        ok: true,
        empty: false,
        text: text,
        error: nil,
        message: nil,
        itemId: nil
    ))
}

fileprivate func iosSyncFinalizePush(saved: ClipboardItem) {
    Task { @MainActor in
        await DeckDataStore.shared.applyIOSSyncInsertAfterSave(savedItem: saved, shouldSyncToCloud: true)
        DeckUserDefaults.iosSyncLastSyncAt = Date()
        // `paste` must still run on the main thread (NSPasteboard). Deferred to the next runloop turn so it does not pile onto the same synchronous main-thread work as finishing the HTTP response.
        let item = saved
        DispatchQueue.main.async {
            ClipboardService.shared.paste(item, asPlainText: true)
        }
    }
}

fileprivate func iosSyncFinalizeBinaryPush(saved: ClipboardItem) {
    Task { @MainActor in
        await DeckDataStore.shared.applyIOSSyncInsertAfterSave(savedItem: saved, shouldSyncToCloud: true)
        DeckUserDefaults.iosSyncLastSyncAt = Date()
        let item = saved
        DispatchQueue.main.async {
            ClipboardService.shared.paste(item, asPlainText: false)
        }
    }
}

fileprivate func iosSyncHandlePushPlainText(_ request: IOSSyncRequest) async -> IOSSyncHTTPResponse {
    if ClipboardService.shared.isPaused {
        return .lockedPlain("paused")
    }
    guard iosSyncAuthenticate(request) else {
        return .unauthorizedPlain("invalid_pairing")
    }
    guard let text = iosSyncExtractPushText(from: request),
          !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
        return .badRequestPlain("empty")
    }
    let item = iosSyncMakeTextItem(text: text)
    let itemId = await DeckSQLManager.shared.insert(item: item)
    let saved = item
    saved.id = itemId
    iosSyncFinalizePush(saved: saved)
    return .okPlainText("OK")
}

fileprivate func iosSyncHandlePushJSONEnvelope(_ request: IOSSyncRequest) async -> IOSSyncHTTPResponse {
    if ClipboardService.shared.isPaused {
        return .okJSON(IOSSyncShortcutJSONEnvelope(
            ok: false,
            empty: false,
            text: nil,
            error: "paused",
            message: iosSyncShortcutUserMessage(for: "paused"),
            itemId: nil
        ))
    }
    guard iosSyncAuthenticate(request) else {
        return .okJSON(IOSSyncShortcutJSONEnvelope(
            ok: false,
            empty: false,
            text: nil,
            error: "invalid_pairing",
            message: iosSyncShortcutUserMessage(for: "invalid_pairing"),
            itemId: nil
        ))
    }
    guard let text = iosSyncExtractPushText(from: request),
          !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
        return .okJSON(IOSSyncShortcutJSONEnvelope(
            ok: false,
            empty: false,
            text: nil,
            error: "empty",
            message: iosSyncShortcutUserMessage(for: "empty"),
            itemId: nil
        ))
    }
    let item = iosSyncMakeTextItem(text: text)
    let itemId = await DeckSQLManager.shared.insert(item: item)
    let saved = item
    saved.id = itemId
    iosSyncFinalizePush(saved: saved)
    return .okJSON(IOSSyncShortcutJSONEnvelope(
        ok: true,
        empty: false,
        text: nil,
        error: nil,
        message: nil,
        itemId: itemId
    ))
}

private struct IOSSyncItemPullBinaryMeta: Sendable {
    let fileName: String
    let mime: String
}

fileprivate func iosSyncItemPullBinaryMeta(item: ClipboardItem) -> IOSSyncItemPullBinaryMeta? {
    if item.pasteboardType == .fileURL {
        let paths = item.normalizedFilePaths
        guard paths.count == 1 else { return nil }
        let path = paths[0]
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        let name = (path as NSString).lastPathComponent
        let safe = LANFileArchiver.safeFileName(name, defaultName: "attachment.bin")
        let mime = iosSyncMimeTypeForDownload(fileName: safe, item: item)
        return IOSSyncItemPullBinaryMeta(fileName: safe, mime: mime)
    }
    if item.itemType == .image {
        return IOSSyncItemPullBinaryMeta(fileName: "image.png", mime: "image/png")
    }
    return nil
}

fileprivate func iosSyncHandleItemPull(_ request: IOSSyncRequest) async -> IOSSyncHTTPResponse {
    guard iosSyncAuthenticate(request) else {
        return .okJSON(IOSSyncItemPullJSONResponse(
            ok: false,
            empty: true,
            itemKind: nil,
            text: nil,
            fileName: nil,
            mimeType: nil,
            downloadToken: nil,
            error: "invalid_pairing",
            message: iosSyncShortcutUserMessage(for: "invalid_pairing")
        ))
    }

    let emptyOk = IOSSyncItemPullJSONResponse(
        ok: true,
        empty: true,
        itemKind: nil,
        text: nil,
        fileName: nil,
        mimeType: nil,
        downloadToken: nil,
        error: nil,
        message: nil
    )

    guard let item = await DeckDataStore.fetchLatestIOSSyncUnifiedPullableItemFromSQL() else {
        return .okJSON(emptyOk)
    }

    switch item.itemType {
    case .text, .code, .url, .color, .richText:
        let text = item.searchText
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .okJSON(emptyOk)
        }
        return .okJSON(IOSSyncItemPullJSONResponse(
            ok: true,
            empty: false,
            itemKind: "text",
            text: text,
            fileName: nil,
            mimeType: nil,
            downloadToken: nil,
            error: nil,
            message: nil
        ))
    case .image, .file:
        guard let id = item.id, id > 0, let meta = iosSyncItemPullBinaryMeta(item: item) else {
            return .okJSON(emptyOk)
        }
        let token = IOSSyncItemDownloadTokenStore.shared.mintToken(itemId: id)
        let kind = item.itemType == .image ? "image" : "file"
        return .okJSON(IOSSyncItemPullJSONResponse(
            ok: true,
            empty: false,
            itemKind: kind,
            text: nil,
            fileName: meta.fileName,
            mimeType: meta.mime,
            downloadToken: token,
            error: nil,
            message: nil
        ))
    }
}

fileprivate func iosSyncHandleItemDownload(_ request: IOSSyncRequest) async -> IOSSyncHTTPResponse {
    let prefix = "/ios-sync/v1/item/download/"
    guard request.path.hasPrefix(prefix) else { return .notFound() }
    let rest = String(request.path.dropFirst(prefix.count))
    let token = rest.split(separator: "/").first.map(String.init) ?? rest
    guard let itemId = IOSSyncItemDownloadTokenStore.shared.consumeToken(token),
          let row = await DeckSQLManager.shared.fetch(id: itemId),
          let item = DeckSQLManager.shared.rowToClipboardItem(row, loadFullData: true),
          let payload = iosSyncExportPayloadForDownload(item: item) else {
        return .gonePlain(iosSyncShortcutUserMessage(for: "download_token_invalid"))
    }
    let disp = iosSyncRFC5987DispositionFileName(payload.fileName)
    return .okBinary(data: payload.data, contentType: payload.mime, contentDisposition: disp)
}

fileprivate func iosSyncHandleBinaryPush(_ request: IOSSyncRequest) async -> IOSSyncHTTPResponse {
    if ClipboardService.shared.isPaused {
        return .okJSON(IOSSyncBinaryPushJSONResponse(
            ok: false,
            empty: false,
            error: "paused",
            message: iosSyncShortcutUserMessage(for: "paused"),
            itemId: nil,
            itemType: nil,
            fileName: nil
        ))
    }
    guard iosSyncAuthenticateHeaders(request.headers) else {
        return .okJSON(IOSSyncBinaryPushJSONResponse(
            ok: false,
            empty: false,
            error: "invalid_pairing",
            message: iosSyncShortcutUserMessage(for: "invalid_pairing"),
            itemId: nil,
            itemType: nil,
            fileName: nil
        ))
    }
    guard let srcURL = request.bodyFileURL else {
        return .okJSON(IOSSyncBinaryPushJSONResponse(
            ok: false,
            empty: false,
            error: "empty",
            message: NSLocalizedString("未收到文件内容。", comment: "iOS sync binary push empty body"),
            itemId: nil,
            itemType: nil,
            fileName: nil
        ))
    }
    var didMoveUploadSource = false
    defer {
        if !didMoveUploadSource, FileManager.default.fileExists(atPath: srcURL.path) {
            try? FileManager.default.removeItem(at: srcURL)
        }
    }

    let contentType = request.headers["content-type"]
    let rawKind = request.headers[IOSSyncBinaryHTTPHeaders.itemKind]
    let headerName = request.headers[IOSSyncBinaryHTTPHeaders.filename]

    guard let uploadBytes = try? Data(contentsOf: srcURL, options: [.mappedIfSafe]), !uploadBytes.isEmpty else {
        return .okJSON(IOSSyncBinaryPushJSONResponse(
            ok: false,
            empty: false,
            error: "empty",
            message: NSLocalizedString("未收到文件内容。", comment: "iOS sync binary push empty body"),
            itemId: nil,
            itemType: nil,
            fileName: nil
        ))
    }

    let lowerContentType = contentType?.lowercased() ?? ""
    let baseContentType = lowerContentType
        .split(separator: ";", maxSplits: 1, omittingEmptySubsequences: true)
        .first
        .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
    let isMultipartUpload = baseContentType == "multipart/form-data"
        && iosSyncMultipartBoundary(fromLowercasedContentType: lowerContentType) != nil
    let normalized = iosSyncNormalizeBinaryPushUpload(contentType: contentType, headerFileName: headerName, data: uploadBytes)
    await log.debug("IOSSync binary/push Content-Type=\(contentType ?? "") rawBytes=\(uploadBytes.count) normalizedBytes=\(normalized.payload.count) mime=\(normalized.mimeForHeuristic)")

    /// A clipboard coerced to a "file" is usually `text/plain` / `application/octet-stream` / multipart; saving it as a file would show a meaningless .txt item in Deck, so treat it as a plain-text item like text/push instead.
    if let text = iosSyncBinaryPushPromotedPlainText(normalized: normalized, itemKindHeader: rawKind),
       !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        let item = iosSyncMakeTextItem(text: text)
        let itemId = await DeckSQLManager.shared.insert(item: item)
        let saved = item
        saved.id = itemId
        iosSyncFinalizePush(saved: saved)
        return .okJSON(IOSSyncBinaryPushJSONResponse(
            ok: true,
            empty: false,
            error: nil,
            message: nil,
            itemId: itemId,
            itemType: "text",
            fileName: nil
        ))
    }

    let effectiveHeaderName = normalized.filenameForExtensionGuard ?? headerName
    let defaultName = iosSyncDefaultFileName(contentType: normalized.mimeForHeuristic, declaredKind: rawKind)
    let safeOriginal = iosSyncSanitizedOriginalFileName(headerName: effectiveHeaderName)
    let ext = (safeOriginal as NSString).pathExtension.lowercased()
    let finalBaseName: String = (!ext.isEmpty && ext != "bin") ? safeOriginal : LANFileArchiver.safeFileName(defaultName, defaultName: defaultName)

    let storage = DeckSQLManager.shared.getStorageDirectory()
    let root = URL(fileURLWithPath: storage, isDirectory: true)
        .appendingPathComponent("LANReceived", isDirectory: true)
        .appendingPathComponent("IOSSync", isDirectory: true)
    let unique = "\(LANFileArchiver.safeTransferComponent(UUID().uuidString))-\(Int(Date().timeIntervalSince1970 * 1000))"
    let dir = root.appendingPathComponent(unique, isDirectory: true)
    do {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let destName = LANFileArchiver.safeFileName(finalBaseName, defaultName: defaultName)
        let dest = dir.appendingPathComponent(destName)
        if !isMultipartUpload, normalized.payload.count == uploadBytes.count {
            try FileManager.default.moveItem(at: srcURL, to: dest)
            didMoveUploadSource = true
        } else {
            try normalized.payload.write(to: dest, options: .atomic)
        }

        guard let item = iosSyncMakeFileURLClipboardItem(fileURL: dest) else {
            return .okJSON(IOSSyncBinaryPushJSONResponse(
                ok: false,
                empty: false,
                error: "save_failed",
                message: NSLocalizedString("无法生成剪贴板条目。", comment: "iOS sync binary push item failed"),
                itemId: nil,
                itemType: nil,
                fileName: nil
            ))
        }
        let itemId = await DeckSQLManager.shared.insert(item: item)
        let saved = item
        saved.id = itemId
        let responseType = saved.itemType == .image ? "image" : "file"
        let outName = (dest.path as NSString).lastPathComponent
        iosSyncFinalizeBinaryPush(saved: saved)
        return .okJSON(IOSSyncBinaryPushJSONResponse(
            ok: true,
            empty: false,
            error: nil,
            message: nil,
            itemId: itemId,
            itemType: responseType,
            fileName: outName
        ))
    } catch {
        return .okJSON(IOSSyncBinaryPushJSONResponse(
            ok: false,
            empty: false,
            error: "save_failed",
            message: error.localizedDescription,
            itemId: nil,
            itemType: nil,
            fileName: nil
        ))
    }
}

fileprivate func iosSyncDispatchHTTPRequest(_ request: IOSSyncRequest) async -> IOSSyncHTTPResponse {
    let method = request.method.uppercased()
    let path = request.path

    if method == "GET", path == "/ios-sync/v1/health" {
        return .okPlainText("ok")
    }

    if method == "GET", path.hasPrefix("/ios-sync/v1/shortcut/") {
        let rest = String(path.dropFirst("/ios-sync/v1/shortcut/".count))
        let token = rest.split(separator: "/").first.map(String.init) ?? rest
        guard iosSyncShortcutDownloadTokenBox.isValid(token) else {
            return .notFound()
        }
        let (host, ports) = await MainActor.run {
            let svc = IOSSyncService.shared
            let h = svc.primaryHostIPv4 ?? IOSSyncLANNetwork.anyPrivateIPv4Address()
            let p = svc.activePorts.isEmpty ? IOSSyncHTTPConfig.candidatePorts.map(Int.init) : svc.activePorts
            return (h, p)
        }
        guard let host else {
            return .badRequestPlain("no_lan_ip")
        }
        let workflowName = NSLocalizedString("Deck iOS 同步", comment: "iOS Sync shortcut title")
        do {
            let (data, warn) = try await IOSSyncShortcutSigningWorker.shared.buildAndSign(
                host: host,
                ports: ports,
                workflowName: workflowName
            )
            await MainActor.run {
                IOSSyncService.shared.applyShortcutSigningWarningForDownload(warn)
            }
            return .shortcutDownload(data)
        } catch {
            return .badRequestPlain("shortcut_build_failed")
        }
    }

    if method == "GET", path.hasPrefix("/ios-sync/v1/item/download/") {
        return await iosSyncHandleItemDownload(request)
    }

    if method != "POST" {
        return .methodNotAllowed()
    }

    switch path {
    case "/ios-sync/v1/text/pull":
        if iosSyncHttpPrefersPlainText(request) {
            return await iosSyncHandlePullPlainText(request)
        }
        return await iosSyncHandlePullJSONEnvelope(request)
    case "/ios-sync/v1/text/push":
        if iosSyncHttpPrefersPlainText(request) {
            return await iosSyncHandlePushPlainText(request)
        }
        return await iosSyncHandlePushJSONEnvelope(request)
    case "/ios-sync/v1/item/pull":
        return await iosSyncHandleItemPull(request)
    case "/ios-sync/v1/binary/push":
        return await iosSyncHandleBinaryPush(request)
    case "/ios-sync/v1/pair/verify":
        return await iosSyncHandlePairVerify(request)
    default:
        return .notFound()
    }
}

// MARK: - HTTP connection

private nonisolated final class IOSSyncHTTPConnection: @unchecked Sendable {
    private enum ParseResult {
        case needMore
        case request(IOSSyncRequest)
        case invalid(IOSSyncHTTPResponse)
    }

    private struct BinaryPushStream {
        let method: String
        let path: String
        let query: [String: String]
        let headers: [String: String]
        let totalLen: Int
        let tempURL: URL
        let fileHandle: FileHandle
        var written: Int
    }

    private let connection: NWConnection
    private let queue: DispatchQueue
    private let maxHeaderBytes: Int
    private let maxBodyBytes: Int
    private let maxBinaryPushBytes: Int
    private let handler: @Sendable (IOSSyncRequest, @escaping @Sendable (IOSSyncHTTPResponse) -> Void) -> Void
    private let onFinish: (() -> Void)?
    private var buffer = Data()
    private var binaryStream: BinaryPushStream?
    private var hasResponded = false
    private var didFinish = false

    private var maxBufferedBytes: Int { maxHeaderBytes + max(maxBodyBytes, maxBinaryPushBytes) }

    init(
        connection: NWConnection,
        queue: DispatchQueue,
        maxHeaderBytes: Int,
        maxBodyBytes: Int,
        maxBinaryPushBytes: Int,
        handler: @escaping @Sendable (IOSSyncRequest, @escaping @Sendable (IOSSyncHTTPResponse) -> Void) -> Void,
        onFinish: (() -> Void)? = nil
    ) {
        self.connection = connection
        self.queue = queue
        self.maxHeaderBytes = maxHeaderBytes
        self.maxBodyBytes = maxBodyBytes
        self.maxBinaryPushBytes = maxBinaryPushBytes
        self.handler = handler
        self.onFinish = onFinish
    }

    func startReceiving() {
        connection.start(queue: queue)
        receive()
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if error != nil {
                self.abortBinaryStreamDeletingFile()
                self.finish()
                return
            }

            if var stream = self.binaryStream {
                let chunk = data ?? Data()
                if chunk.isEmpty {
                    if isComplete {
                        if stream.written == stream.totalLen {
                            try? stream.fileHandle.close()
                            self.binaryStream = nil
                            let req = IOSSyncRequest(
                                method: stream.method,
                                path: stream.path,
                                query: stream.query,
                                headers: stream.headers,
                                body: Data(),
                                bodyFileURL: stream.tempURL
                            )
                            self.deliver(req)
                        } else {
                            self.abortBinaryStreamDeletingFile()
                            self.sendResponse(.badRequestPlain("Incomplete request"))
                        }
                    } else {
                        self.receive()
                    }
                    return
                }
                do {
                    try stream.fileHandle.write(contentsOf: chunk)
                } catch {
                    self.abortBinaryStreamDeletingFile()
                    self.sendResponse(.badRequestPlain("Write failed"))
                    return
                }
                stream.written += chunk.count
                if stream.written > stream.totalLen {
                    self.abortBinaryStreamDeletingFile()
                    self.sendResponse(.badRequestPlain("Bad content length"))
                    return
                }
                if stream.written == stream.totalLen {
                    try? stream.fileHandle.close()
                    self.binaryStream = nil
                    let req = IOSSyncRequest(
                        method: stream.method,
                        path: stream.path,
                        query: stream.query,
                        headers: stream.headers,
                        body: Data(),
                        bodyFileURL: stream.tempURL
                    )
                    self.deliver(req)
                    return
                }
                self.binaryStream = stream
                if isComplete {
                    self.abortBinaryStreamDeletingFile()
                    self.sendResponse(.badRequestPlain("Incomplete request"))
                } else {
                    self.receive()
                }
                return
            }

            if let data, !data.isEmpty { buffer.append(data) }

            switch parseRequest() {
            case .needMore:
                if isComplete {
                    sendResponse(.badRequestPlain("Incomplete request"))
                } else {
                    receive()
                }
            case .request(let req):
                deliver(req)
            case .invalid(let res):
                sendResponse(res)
            }
        }
    }

    private func deliver(_ req: IOSSyncRequest) {
        handler(req) { [weak self] res in
            guard let self else { return }
            self.queue.async { [weak self] in
                self?.sendResponse(res)
            }
        }
    }

    private func abortBinaryStreamDeletingFile() {
        if let s = binaryStream {
            try? s.fileHandle.close()
            if FileManager.default.fileExists(atPath: s.tempURL.path) {
                try? FileManager.default.removeItem(at: s.tempURL)
            }
        }
        binaryStream = nil
    }

    private func parseRequest() -> ParseResult {
        if buffer.count > maxBufferedBytes {
            return .invalid(.badRequestPlain("Payload too large"))
        }
        guard let headerEnd = findHeaderEnd(buffer) else {
            return buffer.count > maxHeaderBytes ? .invalid(.badRequestPlain("Headers too large")) : .needMore
        }
        let headerData = buffer.subdata(in: 0..<headerEnd.headerEnd)
        let headerText = String(decoding: headerData, as: UTF8.self)
        let lines = headerText.split(whereSeparator: \.isNewline)
        guard let first = lines.first else { return .invalid(.badRequestPlain("Bad request")) }
        let parts = first.split(separator: " ")
        guard parts.count >= 2 else { return .invalid(.badRequestPlain("Bad request")) }
        let method = String(parts[0])
        let target = String(parts[1])

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let idx = line.firstIndex(of: ":") else { continue }
            let key = line[..<idx].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let val = line[line.index(after: idx)...].trimmingCharacters(in: .whitespacesAndNewlines)
            if headers[key] == nil { headers[key] = val }
        }

        let (path, query) = parsePathAndQuery(target)
        let bodyStart = headerEnd.bodyStart

        if method.uppercased() == "POST", path == "/ios-sync/v1/binary/push" {
            guard let lengthStr = headers["content-length"],
                  let len = Int(lengthStr),
                  len > 0,
                  len <= maxBinaryPushBytes else {
                return .invalid(.badRequestPlain("Bad content length"))
            }
            guard iosSyncAuthenticateHeaders(headers) else {
                let body = IOSSyncBinaryPushJSONResponse(
                    ok: false,
                    empty: false,
                    error: "invalid_pairing",
                    message: iosSyncShortcutUserMessage(for: "invalid_pairing"),
                    itemId: nil,
                    itemType: nil,
                    fileName: nil
                )
                return .invalid(.okJSON(body))
            }

            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("deck-ios-binary-\(UUID().uuidString).upload", isDirectory: false)
            guard FileManager.default.createFile(atPath: tmp.path, contents: nil) else {
                return .invalid(.badRequestPlain("Cannot create temp file"))
            }
            guard let fh = try? FileHandle(forWritingTo: tmp) else {
                try? FileManager.default.removeItem(at: tmp)
                return .invalid(.badRequestPlain("Cannot open temp file"))
            }

            let available = max(0, buffer.count - bodyStart)
            let toWrite = min(len, available)
            if toWrite > 0 {
                let chunk = buffer.subdata(in: bodyStart..<(bodyStart + toWrite))
                do {
                    try fh.write(contentsOf: chunk)
                } catch {
                    try? fh.close()
                    try? FileManager.default.removeItem(at: tmp)
                    return .invalid(.badRequestPlain("Write failed"))
                }
            }

            buffer.removeAll(keepingCapacity: false)

            if toWrite == len {
                try? fh.close()
                return .request(IOSSyncRequest(
                    method: method,
                    path: path,
                    query: query,
                    headers: headers,
                    body: Data(),
                    bodyFileURL: tmp
                ))
            }

            binaryStream = BinaryPushStream(
                method: method,
                path: path,
                query: query,
                headers: headers,
                totalLen: len,
                tempURL: tmp,
                fileHandle: fh,
                written: toWrite
            )
            return .needMore
        }

        if headers["content-length"] == nil {
            return .request(IOSSyncRequest(
                method: method,
                path: path,
                query: query,
                headers: headers,
                body: Data(),
                bodyFileURL: nil
            ))
        }
        guard let lengthStr = headers["content-length"],
              let len = Int(lengthStr),
              len >= 0,
              len <= maxBodyBytes else {
            return .invalid(.badRequestPlain("Bad content length"))
        }
        let end = bodyStart + len
        guard buffer.count >= end else { return .needMore }
        let body = buffer.subdata(in: bodyStart..<end)
        return .request(IOSSyncRequest(
            method: method,
            path: path,
            query: query,
            headers: headers,
            body: body,
            bodyFileURL: nil
        ))
    }

    private struct HeaderDelim {
        let headerEnd: Int
        let bodyStart: Int
    }

    private func findHeaderEnd(_ data: Data) -> HeaderDelim? {
        if let r = data.range(of: Data([13, 10, 13, 10])) {
            return HeaderDelim(headerEnd: r.lowerBound, bodyStart: r.upperBound)
        }
        if let r = data.range(of: Data([10, 10])) {
            return HeaderDelim(headerEnd: r.lowerBound, bodyStart: r.upperBound)
        }
        return nil
    }

    private func parsePathAndQuery(_ target: String) -> (String, [String: String]) {
        guard let c = URLComponents(string: "http://stub\(target)") else { return (target, [:]) }
        let path = c.path.isEmpty ? "/" : c.path
        var q: [String: String] = [:]
        for item in c.queryItems ?? [] {
            if let v = item.value, q[item.name] == nil { q[item.name] = v }
        }
        return (path, q)
    }

    private func sendResponse(_ response: IOSSyncHTTPResponse) {
        guard !hasResponded else { return }
        hasResponded = true
        abortBinaryStreamDeletingFile()
        var headers = response.headers
        headers["Content-Length"] = "\(response.body.count)"
        headers["Connection"] = "close"
        var lines = "HTTP/1.1 \(response.statusCode) \(response.reason)\r\n"
        for (k, v) in headers {
            lines += "\(k): \(v)\r\n"
        }
        lines += "\r\n"
        var data = Data(lines.utf8)
        data.append(response.body)
        connection.send(content: data, completion: .contentProcessed { [weak self] _ in
            self?.finish()
        })
    }

    func cancel() { finish() }

    private func finish() {
        guard !didFinish else { return }
        didFinish = true
        abortBinaryStreamDeletingFile()
        connection.cancel()
        onFinish?()
    }
}
