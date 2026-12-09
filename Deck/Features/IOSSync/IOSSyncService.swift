// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Foundation
import Network

// MARK: - Download token

final class IOSSyncDownloadTokenBox: @unchecked Sendable {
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
let iosSyncShortcutDownloadTokenBox = IOSSyncDownloadTokenBox()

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
    var hasActiveConnections: Bool { !activeConnections.isEmpty }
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
    func applyShortcutSigningWarningForDownload(_ value: String?) {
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
        guard let host = primaryHostIPv4 ?? LANNetwork.anyPrivateIPv4Address() else {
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
        let iface = await LANNetwork.findPrimaryInterfaceAsync()
        let host = LANNetwork.ipv4Address(for: iface?.name) ?? LANNetwork.anyPrivateIPv4Address()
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

        let iface = await LANNetwork.findPrimaryInterfaceAsync()
        let host = LANNetwork.ipv4Address(for: iface?.name) ?? LANNetwork.anyPrivateIPv4Address()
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
                let msg = lastBindError?.localizedDescription ?? NSLocalizedString("无可用端口", comment: "iOS sync: no port could be opened")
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
            guard LANNetwork.isPrivateRFC1918(host: host) else {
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
