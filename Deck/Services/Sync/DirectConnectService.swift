// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Direct IP connection service using Network.framework
// Prefers LAN-direct routing and only constrains sockets to matching LAN interfaces
// Security mode: PSK authentication + AES-GCM encryption
// Normal mode: Direct connection with receive confirmation

import Foundation
import Network
import CryptoKit
import AppKit
import Security

struct PendingReceive: Identifiable {
    let id = UUID()
    let item: ClipboardItem
    let fromIP: String
    let fromName: String
    let preview: String
    let timestamp: Date
}

@Observable
@MainActor
final class DirectConnectService {
    static let shared = DirectConnectService()

    private let candidatePorts: [NWEndpoint.Port] = [
        NWEndpoint.Port(rawValue: 51234)!,
        NWEndpoint.Port(rawValue: 51235)!,
        NWEndpoint.Port(rawValue: 51236)!,
        NWEndpoint.Port(rawValue: 51237)!
    ]
    private var listeningPort: NWEndpoint.Port?

    /// Remember last successful port per peer IP (useful when 51234 is occupied on one side).
    private var lastKnownGoodPortByIP: [String: NWEndpoint.Port] = [:]
    private var listener: NWListener?
    private var connections: [String: NWConnection] = [:]  // IP -> Connection
    private var connectionIdentifiers: [String: ObjectIdentifier] = [:]
    /// When an outbound connection attempt to this IP started (for setup/waiting timeout).
    private var connectionOutboundStartedAt: [String: Date] = [:]
    private let outboundConnectingTimeoutSeconds: TimeInterval = 10
    /// Bumps on each outbound `connectToPeer` scheduling so stale `Task`s that finish `await getPhysicalInterfaceAsync()` do not call `attemptConnection` (avoids orphaned `NWConnection`).
    private var outboundConnectEpoch: [String: Int] = [:]
    private nonisolated let ioQueue = DispatchQueue(label: "deck.directconnect.io", qos: .utility)

    private(set) var isListening = false
    /// Prevents overlapping async `performStartListening` when `start()` is invoked repeatedly.
    private var isStartingListener = false
    private(set) var manualPeers: [ManualPeer] = []
    @ObservationIgnored private let menuSnapshotLock = NSLock()
    @ObservationIgnored private var connectedManualPeersMenuCache: [ManualPeer] = []

    // Receive buffer (handles TCP fragmentation)
    nonisolated private struct ReceiveBuffer {
        var data = Data()
        var readOffset = 0
    }
    
    private struct BufferProcessResult {
        let messages: [Data]
        let overflowed: Bool
        let invalidLength: Bool
    }

    nonisolated private final class ReceiveBufferStore: @unchecked Sendable {
        private let lock = NSLock()
        private var buffers: [String: ReceiveBuffer] = [:]
        private let maxMessageSize: Int
        private let maxBufferSize: Int

        init(maxMessageSize: Int, maxBufferSize: Int) {
            self.maxMessageSize = maxMessageSize
            self.maxBufferSize = maxBufferSize
        }

        func clear(for ipAddress: String) {
            lock.lock()
            buffers.removeValue(forKey: ipAddress)
            lock.unlock()
        }

        func clearAll() {
            lock.lock()
            buffers.removeAll()
            lock.unlock()
        }

        func append(_ data: Data, from ipAddress: String) -> BufferProcessResult {
            lock.lock()
            defer { lock.unlock() }

            var buffer = buffers[ipAddress] ?? ReceiveBuffer()
            let bufferedBytes = buffer.data.count - buffer.readOffset
            if data.count > maxBufferSize || bufferedBytes > maxBufferSize - data.count {
                buffers[ipAddress] = ReceiveBuffer()
                return BufferProcessResult(messages: [], overflowed: true, invalidLength: false)
            }
            buffer.data.append(data)

            var messages: [Data] = []
            messages.reserveCapacity(2)

            while buffer.data.count - buffer.readOffset >= 4 {
                let offset = buffer.readOffset
                let length = buffer.data.withUnsafeBytes { rawBuffer -> UInt32 in
                    let bytes = rawBuffer.bindMemory(to: UInt8.self)
                    return (UInt32(bytes[offset]) << 24)
                        | (UInt32(bytes[offset + 1]) << 16)
                        | (UInt32(bytes[offset + 2]) << 8)
                        | UInt32(bytes[offset + 3])
                }

                guard length > 0, length <= UInt32(maxMessageSize) else {
                    buffers[ipAddress] = ReceiveBuffer()
                    return BufferProcessResult(messages: [], overflowed: false, invalidLength: true)
                }

                guard buffer.data.count - buffer.readOffset >= 4 + Int(length) else {
                    break
                }

                let payloadStart = buffer.readOffset + 4
                let payloadEnd = payloadStart + Int(length)
                let payloadData = buffer.data.subdata(in: payloadStart..<payloadEnd)
                buffer.readOffset = payloadEnd
                messages.append(payloadData)
            }

            let compactThreshold = 64 * 1024
            if buffer.readOffset > 0 {
                if buffer.readOffset >= buffer.data.count {
                    buffer.data.removeAll(keepingCapacity: true)
                    buffer.readOffset = 0
                } else if buffer.readOffset > compactThreshold {
                    buffer.data.removeSubrange(0..<buffer.readOffset)
                    buffer.readOffset = 0
                }
            }

            buffers[ipAddress] = buffer
            return BufferProcessResult(messages: messages, overflowed: false, invalidLength: false)
        }
    }

    
    nonisolated private final class StreamStore: @unchecked Sendable {

        final class IncomingStreamState {
            let ipAddress: String
            let start: DirectStreamStartPayload
            let tempFileURL: URL
            let fileHandle: FileHandle
            let key: SymmetricKey?

            var receivedBytes: Int64 = 0
            var nextSequence: UInt32 = 0

            init(ipAddress: String, start: DirectStreamStartPayload, tempFileURL: URL, fileHandle: FileHandle, key: SymmetricKey?) {
                self.ipAddress = ipAddress
                self.start = start
                self.tempFileURL = tempFileURL
                self.fileHandle = fileHandle
                self.key = key
            }
        }

        private let lock = NSLock()
        private var streams: [String: IncomingStreamState] = [:]  // key = "ip|transferId"
        /// Transfers that failed validation; subsequent chunks for same ip|id are dropped silently.
        private var rejectedTransfers: Set<String> = []

        private func makeKey(ipAddress: String, transferId: String) -> String {
            "\(ipAddress)|\(transferId)"
        }

        func shouldSilentlyIgnoreChunk(ipAddress: String, transferId: String) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            return rejectedTransfers.contains(makeKey(ipAddress: ipAddress, transferId: transferId))
        }

        func begin(ipAddress: String, start: DirectStreamStartPayload, tempFileURL: URL, fileHandle: FileHandle, key: SymmetricKey?) {
            lock.lock()
            defer { lock.unlock() }

            let keyString = makeKey(ipAddress: ipAddress, transferId: start.transferId)
            rejectedTransfers.remove(keyString)

            if let existing = streams.removeValue(forKey: keyString) {
                try? existing.fileHandle.close()
                try? LANFileArchiver.cleanupTempArtifact(at: existing.tempFileURL)
            }

            streams[keyString] = IncomingStreamState(
                ipAddress: ipAddress,
                start: start,
                tempFileURL: tempFileURL,
                fileHandle: fileHandle,
                key: key
            )
        }

        /// Append one chunk. Returns an error message if the chunk is rejected (and the stream is dropped).
        func appendChunk(ipAddress: String, transferId: String, sequence: UInt32, isEncrypted: Bool, payload: Data) -> String? {
            lock.lock()
            defer { lock.unlock() }

            let keyString = makeKey(ipAddress: ipAddress, transferId: transferId)

            guard let state = streams[keyString] else {
                return "No active stream"
            }

            // Enforce in-order delivery.
            if sequence != state.nextSequence {
                dropStreamAndReject(keyString: keyString)
                return "Unexpected sequence (expected \(state.nextSequence), got \(sequence))"
            }

            if isEncrypted != state.start.isEncrypted {
                dropStreamAndReject(keyString: keyString)
                return "Encryption flag mismatch"
            }

            var chunk = payload
            if isEncrypted {
                guard let key = state.key else {
                    dropStreamAndReject(keyString: keyString)
                    return "Missing decryption key"
                }
                do {
                    let sealed = try AES.GCM.SealedBox(combined: payload)
                    chunk = try AES.GCM.open(sealed, using: key)
                } catch {
                    dropStreamAndReject(keyString: keyString)
                    return "Chunk decrypt failed: \(error)"
                }
            }

            state.fileHandle.write(chunk)
            state.receivedBytes += Int64(chunk.count)
            state.nextSequence &+= 1

            // Basic sanity: if we know expected bytes, don't allow runaway.
            if state.start.totalBytes > 0, state.receivedBytes > state.start.totalBytes + 1024 * 1024 {
                dropStreamAndReject(keyString: keyString)
                return "Received bytes exceed expected total"
            }

            return nil
        }

        struct FinishedStream: Sendable {
            let ipAddress: String
            let start: DirectStreamStartPayload
            let tempFileURL: URL
        }

        func finish(ipAddress: String, transferId: String) -> FinishedStream? {
            lock.lock()
            defer { lock.unlock() }

            let keyString = makeKey(ipAddress: ipAddress, transferId: transferId)
            rejectedTransfers.remove(keyString)
            guard let state = streams.removeValue(forKey: keyString) else { return nil }

            try? state.fileHandle.close()
            return FinishedStream(ipAddress: ipAddress, start: state.start, tempFileURL: state.tempFileURL)
        }

        func clear(ipAddress: String) {
            lock.lock()
            defer { lock.unlock() }

            let prefix = "\(ipAddress)|"
            let keys = streams.keys.filter { $0.hasPrefix(prefix) }
            for key in keys {
                dropStreamQuietly(keyString: key)
            }
            rejectedTransfers = Set(rejectedTransfers.filter { !$0.hasPrefix(prefix) })
        }

        func clearAll() {
            lock.lock()
            defer { lock.unlock() }

            let keys = Array(streams.keys)
            for key in keys {
                dropStreamQuietly(keyString: key)
            }
            rejectedTransfers.removeAll()
        }

        private func dropStreamQuietly(keyString: String) {
            if let state = streams.removeValue(forKey: keyString) {
                try? state.fileHandle.close()
                try? LANFileArchiver.cleanupTempArtifact(at: state.tempFileURL)
            }
        }

        private func dropStreamAndReject(keyString: String) {
            rejectedTransfers.insert(keyString)
            if let state = streams.removeValue(forKey: keyString) {
                try? state.fileHandle.close()
                try? LANFileArchiver.cleanupTempArtifact(at: state.tempFileURL)
            }
        }
    }

nonisolated private final class ActiveConnectionRegistry: @unchecked Sendable {
        private let lock = NSLock()
        private var ids: [String: ObjectIdentifier] = [:]

        func set(id: ObjectIdentifier, for ipAddress: String) {
            lock.lock()
            ids[ipAddress] = id
            lock.unlock()
        }

        func remove(for ipAddress: String) {
            lock.lock()
            ids.removeValue(forKey: ipAddress)
            lock.unlock()
        }

        func clearAll() {
            lock.lock()
            ids.removeAll()
            lock.unlock()
        }

        func isActive(id: ObjectIdentifier, for ipAddress: String) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            return ids[ipAddress] == id
        }
    }
    private let maxMessageSize = 4 * 1024 * 1024   // Max single message 4 MB (larger payloads use streaming)
    private let maxBufferSize = 64 * 1024 * 1024   // Per-connection buffer cap 64 MB
    private let inlinePayloadThresholdBytes = 512 * 1024  // Switch to streaming above 512 KB
    private let streamChunkSizeBytes = 256 * 1024         // chunk 256KB to reduce per-chunk callback overhead during large transfers
    private let directProtocolVersion = 1
    private let minimumSupportedDirectProtocolVersion = 1

    private let bufferStore: ReceiveBufferStore
    private nonisolated let streamStore: StreamStore
    private let activeConnectionRegistry: ActiveConnectionRegistry

    // Auth state (secure mode only)
    private var authenticatedConnections: Set<String> = []
    private var pendingChallenges: [String: Data] = [:]  // IP -> challenge
    private var pendingAuthSuccess: Set<String> = []

    var onDataReceived: ((ClipboardItem, ManualPeer) -> Void)?
    var onConnectionStateChanged: ((ManualPeer, Bool) -> Void)?
    /// In non-secure mode, data was received and needs user confirmation (like AirDrop).
    var onReceiveConfirmationNeeded: ((PendingReceive, @escaping (Bool) -> Void) -> Void)?

    // Cached physical interface (avoids blocking the main thread)
    private var cachedPhysicalInterface: NWInterface?
    private var interfaceCacheTime: Date?
    private var interfaceRefreshTask: Task<Void, Never>?
    private let interfaceCacheTimeout: TimeInterval = 30
    /// One-shot probe of the physical interface (`@Observable` is incompatible with `lazy var`, so a single Task is created on first `await`).
    private var interfaceWarmupTask: Task<NWInterface?, Never>?

    /// Whether secure mode (PSK authentication) is enabled.
    private var isSecurityModeEnabled: Bool {
        DeckUserDefaults.securityModeEnabled
    }

    private init() {
        bufferStore = ReceiveBufferStore(maxMessageSize: maxMessageSize, maxBufferSize: maxBufferSize)
        streamStore = StreamStore()
        activeConnectionRegistry = ActiveConnectionRegistry()
        lastKnownGoodPortByIP = Self.loadPersistedPortHints()
    }

    private func getPhysicalInterfaceAsync() async -> NWInterface? {
        let task: Task<NWInterface?, Never>
        if let existing = interfaceWarmupTask {
            task = existing
        } else {
            let newTask = Task { @MainActor [weak self] in
                guard let self else { return nil as NWInterface? }
                let interface = await self.findPhysicalInterfaceAsync()
                self.cachedPhysicalInterface = interface
                self.interfaceCacheTime = Date()
                self.interfaceRefreshTask = nil
                return interface
            }
            interfaceWarmupTask = newTask
            task = newTask
        }
        return await task.value
    }

    private func currentAppVersionString() -> String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        let trimmed = version?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? "unknown" : trimmed
    }

    private static func loadPersistedPortHints() -> [String: NWEndpoint.Port] {
        DeckUserDefaults.directConnectPortHints.reduce(into: [String: NWEndpoint.Port]()) { partialResult, entry in
            guard let port = UInt16(exactly: entry.value),
                  let endpointPort = NWEndpoint.Port(rawValue: port) else {
                return
            }
            partialResult[entry.key] = endpointPort
        }
    }

    private func persistPortHints() {
        let serialized = lastKnownGoodPortByIP.reduce(into: [String: Int]()) { partialResult, entry in
            partialResult[entry.key] = Int(entry.value.rawValue)
        }
        DeckUserDefaults.directConnectPortHints = serialized
    }

    private func updateLastKnownPort(for ipAddress: String, port: NWEndpoint.Port) {
        lastKnownGoodPortByIP[ipAddress] = port
        persistPortHints()

        guard let index = manualPeers.firstIndex(where: { $0.ipAddress == ipAddress }) else { return }
        if manualPeers[index].lastKnownPort != port.rawValue {
            manualPeers[index].lastKnownPort = port.rawValue
            saveManualPeers()
        }
    }

    private func updatePeerProtocolMetadata(
        for ipAddress: String,
        protocolVersion: Int?,
        minimumSupportedProtocolVersion: Int?,
        appVersion: String?
    ) {
        guard let index = manualPeers.firstIndex(where: { $0.ipAddress == ipAddress }) else { return }

        var didChange = false

        if let protocolVersion, manualPeers[index].protocolVersion != protocolVersion {
            manualPeers[index].protocolVersion = protocolVersion
            didChange = true
        }

        if let minimumSupportedProtocolVersion,
           manualPeers[index].minimumSupportedProtocolVersion != minimumSupportedProtocolVersion {
            manualPeers[index].minimumSupportedProtocolVersion = minimumSupportedProtocolVersion
            didChange = true
        }

        if let appVersion,
           !appVersion.isEmpty,
           manualPeers[index].appVersion != appVersion {
            manualPeers[index].appVersion = appVersion
            didChange = true
        }

        if didChange {
            saveManualPeers()
        }
    }

    // MARK: - Manual Peer Management

    struct ManualPeer: Identifiable, Codable, Equatable, Sendable {
        let id: UUID
        var ipAddress: String
        var displayName: String
        var psk: String  // Pre-Shared Key for authentication (secure mode only)
        var isConnected: Bool = false
        var lastSeen: Date?
        var protocolVersion: Int?
        var minimumSupportedProtocolVersion: Int?
        var appVersion: String?
        var lastKnownPort: UInt16?

        init(ipAddress: String, displayName: String = "", psk: String = "") {
            self.id = UUID()
            self.ipAddress = ipAddress
            self.displayName = displayName.isEmpty ? ipAddress : displayName
            self.psk = psk.isEmpty ? Self.generatePSK() : psk
        }

        static func generatePSK() -> String {
            // 16 random bytes, base64-encoded
            var data = Data(count: 16)
            let status: OSStatus = data.withUnsafeMutableBytes { buffer in
                guard let base = buffer.baseAddress else { return errSecParam }
                return SecRandomCopyBytes(kSecRandomDefault, buffer.count, base)
            }
            guard status == errSecSuccess else {
                let fallbackKey = SymmetricKey(size: .bits256)
                return fallbackKey.withUnsafeBytes { raw in
                    Data(raw).base64EncodedString()
                }
            }
            return data.base64EncodedString()
        }

        enum CodingKeys: String, CodingKey {
            case id
            case ipAddress
            case displayName
            case psk
            case isConnected
            case lastSeen
            case protocolVersion
            case minimumSupportedProtocolVersion
            case appVersion
            case lastKnownPort
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            id = try container.decode(UUID.self, forKey: .id)
            ipAddress = try container.decode(String.self, forKey: .ipAddress)
            displayName = try container.decodeIfPresent(String.self, forKey: .displayName) ?? ipAddress
            psk = try container.decodeIfPresent(String.self, forKey: .psk) ?? ""
            isConnected = try container.decodeIfPresent(Bool.self, forKey: .isConnected) ?? false
            lastSeen = try container.decodeIfPresent(Date.self, forKey: .lastSeen)
            protocolVersion = try container.decodeIfPresent(Int.self, forKey: .protocolVersion)
            minimumSupportedProtocolVersion = try container.decodeIfPresent(Int.self, forKey: .minimumSupportedProtocolVersion)
            appVersion = try container.decodeIfPresent(String.self, forKey: .appVersion)
            lastKnownPort = try container.decodeIfPresent(UInt16.self, forKey: .lastKnownPort)
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(id, forKey: .id)
            try container.encode(ipAddress, forKey: .ipAddress)
            try container.encode(displayName, forKey: .displayName)
            try container.encode(isConnected, forKey: .isConnected)
            try container.encodeIfPresent(lastSeen, forKey: .lastSeen)
            try container.encodeIfPresent(protocolVersion, forKey: .protocolVersion)
            try container.encodeIfPresent(minimumSupportedProtocolVersion, forKey: .minimumSupportedProtocolVersion)
            try container.encodeIfPresent(appVersion, forKey: .appVersion)
            try container.encodeIfPresent(lastKnownPort, forKey: .lastKnownPort)
        }
    }

    private struct PSKKeychain {
        private static let service = "com.deck.directconnect.psk"

        static func loadPSK(for peerId: UUID) -> String? {
            var query = baseQuery(for: peerId)
            query[kSecReturnData as String] = true
            query[kSecMatchLimit as String] = kSecMatchLimitOne

            var result: AnyObject?
            let status = SecItemCopyMatching(query as CFDictionary, &result)
            guard status == errSecSuccess,
                  let data = result as? Data,
                  let value = String(data: data, encoding: .utf8) else {
                return nil
            }
            return value
        }

        static func savePSK(_ psk: String, for peerId: UUID) -> Bool {
            guard let data = psk.data(using: .utf8) else { return false }
            let query = baseQuery(for: peerId)
            let updateAttributes: [String: Any] = [
                kSecValueData as String: data,
                kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            ]
            let updateStatus = SecItemUpdate(query as CFDictionary, updateAttributes as CFDictionary)
            if updateStatus == errSecSuccess {
                return true
            }
            if updateStatus != errSecItemNotFound {
                log.error("DirectConnect: Failed to update PSK in Keychain: \(updateStatus)")
                return false
            }

            var attributes = query
            attributes[kSecValueData as String] = data
            attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            let addStatus = SecItemAdd(attributes as CFDictionary, nil)
            if addStatus != errSecSuccess {
                log.error("DirectConnect: Failed to save PSK to Keychain: \(addStatus)")
                return false
            }
            return true
        }

        static func deletePSK(for peerId: UUID) {
            let query = baseQuery(for: peerId)
            SecItemDelete(query as CFDictionary)
        }

        private static func baseQuery(for peerId: UUID) -> [String: Any] {
            [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecAttrAccount as String: peerId.uuidString
            ]
        }
    }

    // MARK: - Lifecycle

    func start() {
        guard !isListening, !isStartingListener else { return }

        isStartingListener = true
        loadManualPeers()

        Task { @MainActor [weak self] in
            defer { self?.isStartingListener = false }
            await self?.performStartListening()
        }
    }

    /// Warm up the preferred LAN interface before opening the listener (D1).
    private func performStartListening() async {
        guard !isListening else { return }

        _ = await getPhysicalInterfaceAsync()

        do {
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true

            if let physicalInterface = getPhysicalInterface() {
                await log.info("DirectConnect: Preferred LAN interface \(physicalInterface.name); listener accepts all LAN interfaces")
            }

            let lanCandidates = IOSSyncLANNetwork.privateIPv4Candidates()
                .map { "\($0.interfaceName)=\($0.address)" }
                .joined(separator: ", ")
            if !lanCandidates.isEmpty {
                await log.debug("DirectConnect: LAN candidates: \(lanCandidates)")
            }

            var createdListener: NWListener?
            var boundPort: NWEndpoint.Port?
            var lastError: Error?

            for port in candidatePorts {
                do {
                    createdListener = try NWListener(using: params, on: port)
                    boundPort = port
                    break
                } catch {
                    lastError = error
                    await log.warn("DirectConnect: Port \(port) unavailable: \(error)")
                }
            }

            guard let listener = createdListener, let boundPort = boundPort else {
                throw lastError ?? NSError(domain: "DirectConnect", code: -1, userInfo: [NSLocalizedDescriptionKey: "No available port"])
            }

            self.listener = listener
            self.listeningPort = boundPort

            listener.stateUpdateHandler = Self.makeListenerStateUpdateHandler(for: self)
            listener.newConnectionHandler = Self.makeNewConnectionHandler(for: self)

            listener.start(queue: ioQueue)
            isListening = true
            await log.info("DirectConnect: Started listening on port \(boundPort)")

            for peer in manualPeers {
                connectToPeer(peer)
            }
        } catch {
            await log.error("DirectConnect: Failed to start listener: \(error)")
        }
    }

    private nonisolated static func makeListenerStateUpdateHandler(
        for service: DirectConnectService
    ) -> @Sendable (NWListener.State) -> Void {
        { [weak service] state in
            Task { @MainActor [weak service] in
                service?.handleListenerState(state)
            }
        }
    }

    private nonisolated static func makeNewConnectionHandler(
        for service: DirectConnectService
    ) -> @Sendable (NWConnection) -> Void {
        { [weak service] connection in
            Task { @MainActor [weak service] in
                service?.handleNewConnection(connection)
            }
        }
    }

    private nonisolated static func makeOutboundConnectionStateHandler(
        for service: DirectConnectService,
        peer: ManualPeer,
        ports: [NWEndpoint.Port],
        index: Int,
        port: NWEndpoint.Port,
        connectionId: ObjectIdentifier
    ) -> @Sendable (NWConnection.State) -> Void {
        { [weak service] state in
            Task { @MainActor [weak service] in
                let ipAddress = peer.ipAddress
                guard let service, service.connectionIdentifiers[ipAddress] == connectionId else { return }

                switch state {
                case .ready:
                    service.updateLastKnownPort(for: ipAddress, port: port)
                case .failed(let error):
                    log.warn("DirectConnect: Connection to \(ipAddress) failed on port \(port): \(error)")
                    service.handleConnectionState(state, for: ipAddress, connectionId: connectionId)

                    // Try next port if available.
                    if index + 1 < ports.count {
                        service.attemptConnection(to: peer, ports: ports, index: index + 1)
                    }
                    return
                case .waiting(.posix(.ETIMEDOUT)), .waiting(.posix(.ECONNREFUSED)):
                    // Network.framework can leave a failed TCP handshake waiting for a path change.
                    guard index + 1 < ports.count,
                          service.connectionOutboundStartedAt[ipAddress] != nil,
                          service.connections[ipAddress]?.state == state else { return }
                    log.warn("DirectConnect: Connection to \(ipAddress) waiting on port \(port): \(state); trying next port")
                    service.cancelAndClearOutboundConnection(ipAddress: ipAddress)
                    service.attemptConnection(to: peer, ports: ports, index: index + 1)
                    return
                default:
                    break
                }

                service.handleConnectionState(state, for: ipAddress, connectionId: connectionId)
            }
        }
    }

    private nonisolated static func makeInboundConnectionStateHandler(
        for service: DirectConnectService,
        ipAddress: String,
        connectionId: ObjectIdentifier
    ) -> @Sendable (NWConnection.State) -> Void {
        { [weak service] state in
            Task { @MainActor [weak service] in
                service?.handleConnectionState(state, for: ipAddress, connectionId: connectionId)
            }
        }
    }


    func stop() {
        listener?.cancel()
        listener = nil
        listeningPort = nil

        for (_, connection) in connections {
            connection.cancel()
        }
        connections.removeAll()
        bufferStore.clearAll()
        streamStore.clearAll()
        activeConnectionRegistry.clearAll()
        connectionIdentifiers.removeAll()
        connectionOutboundStartedAt.removeAll()
        outboundConnectEpoch.removeAll()
        authenticatedConnections.removeAll()
        pendingChallenges.removeAll()
        pendingAuthSuccess.removeAll()

        for i in manualPeers.indices {
            manualPeers[i].isConnected = false
        }
        saveManualPeers()

        isListening = false
        isStartingListener = false
        log.info("DirectConnect: Stopped")
    }

    // MARK: - Manual Peer Operations

    func addManualPeer(ipAddress: String, displayName: String = "") {
        let normalizedIP = normalizedIPv4Address(ipAddress)

        guard isValidIPAddress(normalizedIP) else {
            log.warn("DirectConnect: Invalid IP address: \(ipAddress)")
            return
        }

        guard !manualPeers.contains(where: { normalizedIPv4Address($0.ipAddress) == normalizedIP }) else {
            log.debug("DirectConnect: Peer already exists: \(normalizedIP)")
            return
        }

        let peer = ManualPeer(ipAddress: normalizedIP, displayName: displayName)
        manualPeers.append(peer)
        _ = PSKKeychain.savePSK(peer.psk, for: peer.id)
        saveManualPeers()

        if isListening {
            connectToPeer(peer)
        }

        log.info("DirectConnect: Added manual peer: \(normalizedIP) with PSK")
    }

    func removeManualPeer(_ peer: ManualPeer) {
        if let connection = connections[peer.ipAddress] {
            connection.cancel()
            connections.removeValue(forKey: peer.ipAddress)
        }
        bufferStore.clear(for: peer.ipAddress)
        streamStore.clear(ipAddress: peer.ipAddress)
        activeConnectionRegistry.remove(for: peer.ipAddress)
        connectionIdentifiers.removeValue(forKey: peer.ipAddress)
        connectionOutboundStartedAt.removeValue(forKey: peer.ipAddress)
        // Remove the entry instead of just bumping the epoch: avoids deleted peers' IPs occupying the dictionary forever; in-flight Tasks still give up because `nil != epoch`.
        outboundConnectEpoch.removeValue(forKey: peer.ipAddress)
        authenticatedConnections.remove(peer.ipAddress)
        pendingChallenges.removeValue(forKey: peer.ipAddress)
        pendingAuthSuccess.remove(peer.ipAddress)

        manualPeers.removeAll { $0.id == peer.id }
        lastKnownGoodPortByIP.removeValue(forKey: peer.ipAddress)
        PSKKeychain.deletePSK(for: peer.id)
        saveManualPeers()
        log.info("DirectConnect: Removed manual peer: \(peer.ipAddress)")
    }

    func reconnectPeer(_ peer: ManualPeer) {
        markAsDisconnected(peer.ipAddress)

        if let connection = connections[peer.ipAddress] {
            connection.cancel()
            connections.removeValue(forKey: peer.ipAddress)
        }
        bufferStore.clear(for: peer.ipAddress)
        activeConnectionRegistry.remove(for: peer.ipAddress)
        connectionIdentifiers.removeValue(forKey: peer.ipAddress)
        connectionOutboundStartedAt.removeValue(forKey: peer.ipAddress)
        authenticatedConnections.remove(peer.ipAddress)
        pendingChallenges.removeValue(forKey: peer.ipAddress)
        pendingAuthSuccess.remove(peer.ipAddress)

        connectToPeer(peer)
    }

    /// Returns the PSK for an IP (shown to the user for pairing).
    func getPSK(for ipAddress: String) -> String? {
        guard let peer = manualPeers.first(where: { $0.ipAddress == ipAddress }) else {
            return nil
        }
        return peer.psk.isEmpty ? PSKKeychain.loadPSK(for: peer.id) : peer.psk
    }

    /// Updates the PSK (the user enters the peer's PSK manually).
    func updatePSK(for ipAddress: String, psk: String) {
        guard let index = manualPeers.firstIndex(where: { $0.ipAddress == ipAddress }) else { return }

        let trimmed = psk.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let decoded = Data(base64Encoded: trimmed), [16, 24, 32].contains(decoded.count) else {
            log.error("DirectConnect: Rejected invalid PSK for \(ipAddress) (expected base64-encoded 16/24/32 bytes)")
            return
        }

        manualPeers[index].psk = trimmed
        _ = PSKKeychain.savePSK(trimmed, for: manualPeers[index].id)
        saveManualPeers()
        // Disconnect and reconnect to use the new PSK
        reconnectPeer(manualPeers[index])
    }

    // MARK: - Connection Management

    private func orderedPorts(for ipAddress: String) -> [NWEndpoint.Port] {
        if let preferred = lastKnownGoodPortByIP[ipAddress] {
            var ports = candidatePorts.filter { $0 != preferred }
            ports.insert(preferred, at: 0)
            return ports
        }
        return candidatePorts
    }

    private func connectToPeer(_ peer: ManualPeer) {
        let ip = peer.ipAddress
        if let existing = connections[ip] {
            if existing.state == .ready {
                return
            }
            if isOutboundConnectingState(existing.state) {
                if let started = connectionOutboundStartedAt[ip],
                   Date().timeIntervalSince(started) < outboundConnectingTimeoutSeconds {
                    log.debug("DirectConnect: Outbound connection in progress to \(ip), skip duplicate")
                    return
                }
                log.warn("DirectConnect: Replacing stalled outbound connection to \(ip) (state=\(existing.state))")
            }
            cancelAndClearOutboundConnection(ipAddress: ip)
        }

        let epoch = (outboundConnectEpoch[ip] ?? 0) + 1
        outboundConnectEpoch[ip] = epoch
        let ports = orderedPorts(for: ip)
        Task { @MainActor [weak self] in
            guard let self else { return }
            _ = await self.getPhysicalInterfaceAsync()
            guard self.outboundConnectEpoch[ip] == epoch else {
                await log.debug("DirectConnect: Skipping stale outbound connect after interface warmup for \(ip) (epoch mismatch)")
                return
            }
            self.attemptConnection(to: peer, ports: ports, index: 0)
        }
    }

    private func isOutboundConnectingState(_ state: NWConnection.State) -> Bool {
        switch state {
        case .setup, .preparing, .waiting:
            return true
        default:
            return false
        }
    }

    /// Cancel outbound connection and clear related state before starting a new attempt (aligns with inbound replacing old connection).
    private func cancelAndClearOutboundConnection(ipAddress: String) {
        connections[ipAddress]?.cancel()
        connections.removeValue(forKey: ipAddress)
        bufferStore.clear(for: ipAddress)
        streamStore.clear(ipAddress: ipAddress)
        activeConnectionRegistry.remove(for: ipAddress)
        connectionIdentifiers.removeValue(forKey: ipAddress)
        connectionOutboundStartedAt.removeValue(forKey: ipAddress)
        authenticatedConnections.remove(ipAddress)
        pendingChallenges.removeValue(forKey: ipAddress)
        pendingAuthSuccess.remove(ipAddress)
    }

    private func attemptConnection(to peer: ManualPeer, ports: [NWEndpoint.Port], index: Int) {
        guard index < ports.count else {
            log.error("DirectConnect: Failed to connect to \(peer.ipAddress) on all candidate ports")
            return
        }

        let host = NWEndpoint.Host(peer.ipAddress)
        let port = ports[index]

        // Prefer direct LAN routing. Only constrain to a physical interface when the target
        // is known to be on that interface's subnet; binding every outbound socket to one
        // cached interface breaks VPN / Surge enhanced mode / multi-LAN transitions.
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        if let physicalInterface = getPhysicalInterface() {
            if IOSSyncLANNetwork.shouldConstrainDirectConnection(to: peer.ipAddress, on: physicalInterface.name) {
                parameters.requiredInterface = physicalInterface
                log.debug("DirectConnect: Constraining \(peer.ipAddress):\(port) to interface \(physicalInterface.name)")
            } else {
                log.debug("DirectConnect: Using OS route for \(peer.ipAddress):\(port); cached interface \(physicalInterface.name) is not subnet-matched")
            }
        }

        let connection = NWConnection(host: host, port: port, using: parameters)

        let connectionId = ObjectIdentifier(connection)
        connectionIdentifiers[peer.ipAddress] = connectionId
        connections[peer.ipAddress] = connection
        connectionOutboundStartedAt[peer.ipAddress] = Date()

        activeConnectionRegistry.set(id: connectionId, for: peer.ipAddress)

        connection.stateUpdateHandler = Self.makeOutboundConnectionStateHandler(
            for: self,
            peer: peer,
            ports: ports,
            index: index,
            port: port,
            connectionId: connectionId
        )

        connection.start(queue: ioQueue)
        log.info("DirectConnect: Connecting to \(peer.ipAddress) on port \(port)")
    }


    private func handleListenerState(_ state: NWListener.State) {
        switch state {
        case .ready:
            log.info("DirectConnect: Listener ready on port \(listeningPort?.rawValue ?? 0)")
        case .failed(let error):
            log.error("DirectConnect: Listener failed: \(error)")
            isListening = false
        case .cancelled:
            isListening = false
        default:
            break
        }
    }

    private func handleNewConnection(_ connection: NWConnection) {
        let endpoint = connection.currentPath?.remoteEndpoint ?? connection.endpoint
        guard case .hostPort(let host, _) = endpoint else {
            connection.cancel()
            return
        }

        let ipAddress = "\(host)"
        log.info("DirectConnect: Incoming connection from \(ipAddress)")

        guard manualPeers.contains(where: { $0.ipAddress == ipAddress }) else {
            log.warn("DirectConnect: Rejected unknown connection from \(ipAddress)")
            connection.cancel()
            return
        }

        if let existing = connections[ipAddress] {
            existing.cancel()
            connections.removeValue(forKey: ipAddress)
            authenticatedConnections.remove(ipAddress)
            pendingChallenges.removeValue(forKey: ipAddress)
            pendingAuthSuccess.remove(ipAddress)
        }
        bufferStore.clear(for: ipAddress)
        streamStore.clear(ipAddress: ipAddress)
        activeConnectionRegistry.remove(for: ipAddress)
        connectionIdentifiers.removeValue(forKey: ipAddress)

        let connectionId = ObjectIdentifier(connection)

        let capturedIP = ipAddress
        connection.stateUpdateHandler = Self.makeInboundConnectionStateHandler(
            for: self,
            ipAddress: capturedIP,
            connectionId: connectionId
        )

        connections[ipAddress] = connection
        connectionIdentifiers[ipAddress] = connectionId
        activeConnectionRegistry.set(id: connectionId, for: ipAddress)
        connection.start(queue: ioQueue)

        // Secure mode: send a challenge to authenticate
        // Non-secure mode: mark as connected directly
        if isSecurityModeEnabled {
            sendChallenge(to: connection, ipAddress: ipAddress)
        } else {
            markAsConnected(ipAddress)
        }
    }

    /// Marks the connection as established (called in non-secure mode or after successful authentication).
    private func markAsConnected(_ ipAddress: String) {
        authenticatedConnections.insert(ipAddress)
        if let index = manualPeers.firstIndex(where: { $0.ipAddress == ipAddress }) {
            manualPeers[index].isConnected = true
            manualPeers[index].lastSeen = Date()
            onConnectionStateChanged?(manualPeers[index], true)
            saveManualPeers()
        }
        log.info("DirectConnect: Connected to \(ipAddress)")
    }

    private func markAsDisconnected(_ ipAddress: String) {
        if let index = manualPeers.firstIndex(where: { $0.ipAddress == ipAddress }) {
            let wasConnected = manualPeers[index].isConnected
            manualPeers[index].isConnected = false
            if wasConnected {
                onConnectionStateChanged?(manualPeers[index], false)
                saveManualPeers()
            }
        }
    }

    private func handleConnectionState(_ state: NWConnection.State, for ipAddress: String, connectionId: ObjectIdentifier) {
        guard connectionIdentifiers[ipAddress] == connectionId else {
            return
        }
        guard manualPeers.contains(where: { $0.ipAddress == ipAddress }) else {
            return
        }

        switch state {
        case .ready:
            connectionOutboundStartedAt.removeValue(forKey: ipAddress)
            if let connection = connections[ipAddress] {
                setupReceive(on: connection, from: ipAddress, connectionId: connectionId)
            }

            // Secure mode: wait for the server's challenge
            // Non-secure mode: mark as connected directly
            if isSecurityModeEnabled {
                log.info("DirectConnect: TCP ready to \(ipAddress), awaiting authentication")
            } else {
                markAsConnected(ipAddress)
            }

        case .failed(let error):
            markAsDisconnected(ipAddress)
            connections.removeValue(forKey: ipAddress)
            bufferStore.clear(for: ipAddress)
            streamStore.clear(ipAddress: ipAddress)
            activeConnectionRegistry.remove(for: ipAddress)
            connectionIdentifiers.removeValue(forKey: ipAddress)
            connectionOutboundStartedAt.removeValue(forKey: ipAddress)
            authenticatedConnections.remove(ipAddress)
            pendingChallenges.removeValue(forKey: ipAddress)
            pendingAuthSuccess.remove(ipAddress)
            log.warn("DirectConnect: Connection failed to \(ipAddress): \(error)")

        case .cancelled:
            markAsDisconnected(ipAddress)
            connections.removeValue(forKey: ipAddress)
            bufferStore.clear(for: ipAddress)
            streamStore.clear(ipAddress: ipAddress)
            activeConnectionRegistry.remove(for: ipAddress)
            connectionIdentifiers.removeValue(forKey: ipAddress)
            connectionOutboundStartedAt.removeValue(forKey: ipAddress)
            authenticatedConnections.remove(ipAddress)
            pendingChallenges.removeValue(forKey: ipAddress)
            pendingAuthSuccess.remove(ipAddress)

        default:
            break
        }
    }

    nonisolated private func setupReceive(on connection: NWConnection, from ipAddress: String, connectionId: ObjectIdentifier) {
        let capturedIP = ipAddress
        connection.receive(minimumIncompleteLength: 1, maximumLength: 512 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else { return }

            guard self.activeConnectionRegistry.isActive(id: connectionId, for: capturedIP) else {
                connection.cancel()
                return
            }

            if let data = data, !data.isEmpty {
                let result = self.bufferStore.append(data, from: capturedIP)
                if result.overflowed {
                    Task { @MainActor in
                        log.warn("DirectConnect: Buffer overflow from \(capturedIP), closing connection")
                    }
                    Task { @MainActor [weak self] in
                        self?.rejectConnection(capturedIP)
                    }
                    return
                } else if result.invalidLength {
                    Task { @MainActor in
                        log.warn("DirectConnect: Invalid payload length from \(capturedIP), closing connection")
                    }
                    Task { @MainActor [weak self] in
                        self?.rejectConnection(capturedIP)
                    }
                    return
                }

                for messageData in result.messages {
                    self.handleMessageData(messageData, from: capturedIP, connectionId: connectionId)
                }
            }

            if let error = error {
                Task { @MainActor in
                    log.error("DirectConnect: Receive error from \(capturedIP): \(error)")
                }
                connection.cancel()
                return
            }

            if isComplete {
                Task { @MainActor in
                    log.info("DirectConnect: Peer closed connection \(capturedIP)")
                }
                connection.cancel()
                return
            }

            if !isComplete {
                self.setupReceive(on: connection, from: capturedIP, connectionId: connectionId)
            }
        }
    }

    // MARK: - Authentication Protocol

    private func sendChallenge(to connection: NWConnection, ipAddress: String) {
        // Generate a 32-byte random challenge
        var challenge = Data(count: 32)
        let status: OSStatus = challenge.withUnsafeMutableBytes { buffer in
            guard let base = buffer.baseAddress else { return errSecParam }
            return SecRandomCopyBytes(kSecRandomDefault, buffer.count, base)
        }
        guard status == errSecSuccess else {
            log.error("DirectConnect: Failed to generate random challenge (\(status))")
            connection.cancel()
            return
        }

        pendingChallenges[ipAddress] = challenge
        pendingAuthSuccess.remove(ipAddress)

        let message = DirectMessage(type: .challenge, payload: challenge)
        sendMessage(message, to: connection)
        log.debug("DirectConnect: Sent challenge to \(ipAddress)")
    }

    private func handleChallenge(_ challenge: Data, from ipAddress: String) {
        guard let peer = manualPeers.first(where: { $0.ipAddress == ipAddress }),
              let connection = connections[ipAddress] else { return }

        guard let pskData = Data(base64Encoded: peer.psk) else {
            log.error("DirectConnect: Invalid PSK for \(ipAddress)")
            rejectConnection(ipAddress)
            return
        }

        let key = SymmetricKey(data: pskData)
        let signature = HMAC<SHA256>.authenticationCode(for: challenge, using: key)
        let signatureData = Data(signature)

        let response = DirectMessage(type: .challengeResponse, payload: signatureData)
        sendMessage(response, to: connection)
        pendingAuthSuccess.insert(ipAddress)
        log.debug("DirectConnect: Sent challenge response to \(ipAddress)")
    }

    private func handleChallengeResponse(_ response: Data, from ipAddress: String) {
        guard let peer = manualPeers.first(where: { $0.ipAddress == ipAddress }),
              let challenge = pendingChallenges[ipAddress],
              let connection = connections[ipAddress] else { return }

        guard let pskData = Data(base64Encoded: peer.psk) else {
            log.error("DirectConnect: Invalid PSK for \(ipAddress)")
            rejectConnection(ipAddress)
            return
        }

        let key = SymmetricKey(data: pskData)
        let expectedSignature = HMAC<SHA256>.authenticationCode(for: challenge, using: key)

        guard timingSafeCompare(response, Data(expectedSignature)) else {
            log.warn("DirectConnect: Authentication failed for \(ipAddress)")
            rejectConnection(ipAddress)
            return
        }

        pendingChallenges.removeValue(forKey: ipAddress)
        pendingAuthSuccess.remove(ipAddress)
        authenticatedConnections.insert(ipAddress)

        let successMessage = DirectMessage(type: .authSuccess, payload: Data())
        sendMessage(successMessage, to: connection)

        if let index = manualPeers.firstIndex(where: { $0.ipAddress == ipAddress }) {
            manualPeers[index].isConnected = true
            manualPeers[index].lastSeen = Date()
            onConnectionStateChanged?(manualPeers[index], true)
            saveManualPeers()
        }

        log.info("DirectConnect: Authenticated \(ipAddress)")
    }

    private func handleAuthSuccess(from ipAddress: String) {
        guard pendingAuthSuccess.remove(ipAddress) != nil else {
            log.warn("DirectConnect: Ignored unexpected authSuccess from \(ipAddress)")
            rejectConnection(ipAddress)
            return
        }
        authenticatedConnections.insert(ipAddress)

        if let index = manualPeers.firstIndex(where: { $0.ipAddress == ipAddress }) {
            manualPeers[index].isConnected = true
            manualPeers[index].lastSeen = Date()
            onConnectionStateChanged?(manualPeers[index], true)
            saveManualPeers()
        }

        log.info("DirectConnect: Authentication confirmed with \(ipAddress)")
    }

    private func rejectConnection(_ ipAddress: String) {
        markAsDisconnected(ipAddress)

        if let connection = connections[ipAddress] {
            let rejectMessage = DirectMessage(type: .authFailed, payload: Data())
            sendMessage(rejectMessage, to: connection)

            // Delay closing so the peer receives the rejection message
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                connection.cancel()
            }
        }
        connections.removeValue(forKey: ipAddress)
        bufferStore.clear(for: ipAddress)
        streamStore.clear(ipAddress: ipAddress)
        activeConnectionRegistry.remove(for: ipAddress)
        connectionIdentifiers.removeValue(forKey: ipAddress)
        authenticatedConnections.remove(ipAddress)
        pendingChallenges.removeValue(forKey: ipAddress)
        pendingAuthSuccess.remove(ipAddress)
    }

    // MARK: - Message Handling

    nonisolated private func handleMessageData(_ data: Data, from ipAddress: String, connectionId: ObjectIdentifier) {
        guard activeConnectionRegistry.isActive(id: connectionId, for: ipAddress) else { return }

        // Binary stream chunk frames are not JSON.
        if let frame = StreamChunkFrame.parse(data) {
            handleStreamChunkFrame(frame, from: ipAddress)
            return
        }

        guard let message = try? JSONDecoder().decode(DirectMessage.self, from: data) else {
            Task { @MainActor in
                log.warn("DirectConnect: Failed to decode message from \(ipAddress)")
            }
            return
        }

        Task { @MainActor [weak self] in
            self?.handleDecodedMessage(message, from: ipAddress, connectionId: connectionId)
        }
    }


    nonisolated private func handleStreamChunkFrame(_ frame: StreamChunkFrame, from ipAddress: String) {
        if streamStore.shouldSilentlyIgnoreChunk(ipAddress: ipAddress, transferId: frame.transferId) {
            return
        }
        if let errorMessage = streamStore.appendChunk(
            ipAddress: ipAddress,
            transferId: frame.transferId,
            sequence: frame.sequence,
            isEncrypted: frame.isEncrypted,
            payload: frame.payload
        ) {
            let message = "DirectConnect: Dropped stream chunk (id=\(frame.transferId) seq=\(frame.sequence)) from \(ipAddress): \(errorMessage)"
            Task { @MainActor in
                log.warn(message)
            }
        }
    }

    private func handleDecodedMessage(_ message: DirectMessage, from ipAddress: String, connectionId: ObjectIdentifier) {
        guard connectionIdentifiers[ipAddress] == connectionId else { return }

        switch message.type {
        case .challenge:
            // Secure-mode handshake: only secure mode accepts a challenge
            guard isSecurityModeEnabled else {
                log.warn("DirectConnect: Received security challenge from \(ipAddress) while security mode is disabled; closing connection.")
                rejectConnection(ipAddress)
                return
            }
            handleChallenge(message.payload, from: ipAddress)

        case .challengeResponse:
            guard isSecurityModeEnabled else {
                log.warn("DirectConnect: Received challengeResponse from \(ipAddress) while security mode is disabled; closing connection.")
                rejectConnection(ipAddress)
                return
            }
            handleChallengeResponse(message.payload, from: ipAddress)

        case .authSuccess:
            guard isSecurityModeEnabled else {
                log.warn("DirectConnect: Received authSuccess from \(ipAddress) while security mode is disabled; closing connection.")
                rejectConnection(ipAddress)
                return
            }
            handleAuthSuccess(from: ipAddress)

        case .authFailed:
            guard isSecurityModeEnabled else {
                log.warn("DirectConnect: Received authFailed from \(ipAddress) while security mode is disabled; closing connection.")
                rejectConnection(ipAddress)
                return
            }
            log.warn("DirectConnect: Authentication rejected by \(ipAddress)")
            if let connection = connections[ipAddress] {
                connection.cancel()
            }

        case .data:
            // Encrypted data: only allowed in secure mode and after authentication
            guard isSecurityModeEnabled else {
                log.warn("DirectConnect: Received encrypted data from \(ipAddress) while security mode is disabled; closing connection.")
                rejectConnection(ipAddress)
                return
            }
            guard authenticatedConnections.contains(ipAddress) else {
                log.warn("DirectConnect: Received data from unauthenticated \(ipAddress)")
                return
            }
            handleEncryptedData(message.payload, from: ipAddress)

        case .plainData:
            // Plaintext data: only allowed in non-secure mode and when connected
            guard !isSecurityModeEnabled else {
                log.warn("DirectConnect: Received plainData from \(ipAddress) while security mode is enabled; closing connection.")
                rejectConnection(ipAddress)
                return
            }
            guard authenticatedConnections.contains(ipAddress) else {
                log.warn("DirectConnect: Received plainData from unauthenticated \(ipAddress)")
                return
            }
            handlePlainData(message.payload, from: ipAddress)
        }
    }

    /// Handles plaintext data (non-secure mode); requires user confirmation.
    private func handlePlainData(_ data: Data, from ipAddress: String) {
        guard let peer = manualPeers.first(where: { $0.ipAddress == ipAddress }) else {
            log.warn("DirectConnect: Unknown peer \(ipAddress)")
            return
        }

        Self.decodePlainDataAsync(data, from: ipAddress, peer: peer, service: self)
    }

    private nonisolated static func decodePlainDataAsync(
        _ data: Data,
        from ipAddress: String,
        peer: ManualPeer,
        service: DirectConnectService
    ) {
        DispatchQueue.global(qos: .utility).async { [weak service] in
            guard let service else { return }

            // Stream control messages (plain JSON).
            if let start = try? JSONDecoder().decode(DirectStreamStartPayload.self, from: data),
               start.kind == "stream_start" {
                Task { @MainActor [weak service] in
                    service?.handleIncomingStreamStart(start, from: peer, ipAddress: ipAddress)
                }
                return
            }

            if let end = try? JSONDecoder().decode(DirectStreamEndPayload.self, from: data),
               end.kind == "stream_end" {
                Task { @MainActor [weak service] in
                    service?.handleIncomingStreamEnd(end, from: peer, ipAddress: ipAddress)
                }
                return
            }

            guard let payload = try? JSONDecoder().decode(DirectTransferPayload.self, from: data) else {
                log.warn("DirectConnect: Failed to decode plainData from \(ipAddress)")
                return
            }

            Task { @MainActor [weak service] in
                service?.handlePlainTransferPayload(payload, from: peer, ipAddress: ipAddress)
            }
        }
    }

    private func handlePlainTransferPayload(_ payload: DirectTransferPayload, from peer: ManualPeer, ipAddress: String) {
        updatePeerProtocolMetadata(
            for: ipAddress,
            protocolVersion: payload.protocolVersion,
            minimumSupportedProtocolVersion: payload.minimumSupportedProtocolVersion,
            appVersion: payload.appVersion
        )

        // Text uses character count; images/files use byte size
        let pasteboardType = PasteboardType(payload.type)
        let inferredContentLength = payload.contentLength ?? (pasteboardType.isText() ? payload.searchText.count : payload.data.count)

        let ts = payload.timestamp ?? Int64(Date().timeIntervalSince1970)
        let appName = (payload.appName?.isEmpty == false) ? payload.appName! : "Deck Share"

        let item = ClipboardItem(
            pasteboardType: pasteboardType,
            data: payload.data,
            previewData: nil,
            timestamp: ts,
            appPath: "",
            appName: appName,
            searchText: payload.searchText,
            contentLength: inferredContentLength,
            tagId: -1,
            receivedFromLAN: true
        )

        let preview = generatePreview(for: item, payload: payload)

        let pendingReceive = PendingReceive(
            item: item,
            fromIP: ipAddress,
            fromName: peer.displayName,
            preview: preview,
            timestamp: Date()
        )

        if let callback = onReceiveConfirmationNeeded {
            callback(pendingReceive) { [weak self] accepted in
                guard let self else { return }

                if accepted {
                    if let tagName = payload.tagName,
                       !tagName.isEmpty,
                       let tagColor = payload.tagColor,
                       !tagColor.isEmpty {
                        item.tagId = self.ensureTagExistsAndReturnId(name: tagName, colorHex: tagColor)
                    }

                    self.onDataReceived?(item, peer)
                    log.info("DirectConnect: Accepted item from \(peer.displayName)")
                } else {
                    log.info("DirectConnect: Rejected item from \(peer.displayName)")
                }
            }
        } else {
            log.warn("DirectConnect: Confirmation handler missing; rejecting item from \(peer.displayName)")
        }
    }


    
    // MARK: - Streaming Receive

    private struct ProcessedIncomingItem: Sendable {
        let type: String
        let itemType: String
        let data: Data
        let searchText: String
        let contentLength: Int
        let timestamp: Int64
        let appName: String
        let tagName: String?
        let tagColor: String?
        let isEncrypted: Bool
    }

    private enum ProcessCompletedStreamResult: Sendable {
        case success(ProcessedIncomingItem)
        case failure(String)
    }

    private func handleIncomingStreamStart(_ start: DirectStreamStartPayload, from peer: ManualPeer, ipAddress: String) {
        updatePeerProtocolMetadata(
            for: ipAddress,
            protocolVersion: start.protocolVersion,
            minimumSupportedProtocolVersion: start.minimumSupportedProtocolVersion,
            appVersion: start.appVersion
        )

        Self.startIncomingStreamOnIOQueue(
            queue: ioQueue,
            streamStore: streamStore,
            start: start,
            peer: peer,
            ipAddress: ipAddress
        )
    }

    private nonisolated static func startIncomingStreamOnIOQueue(
        queue: DispatchQueue,
        streamStore: StreamStore,
        start: DirectStreamStartPayload,
        peer: ManualPeer,
        ipAddress: String
    ) {
        // Initialize per-transfer temp file and register in StreamStore.
        queue.async {
            do {
                let fileName = (start.role == "archive") ? "payload.zip" : "payload.bin"
                let tempTransferId = "dc-\(start.transferId)"
                let tempURL = try LANFileArchiver.writeTempFile(Data(), transferId: tempTransferId, fileName: fileName)

                let fileHandle = try FileHandle(forWritingTo: tempURL)
                fileHandle.seekToEndOfFile()

                let key: SymmetricKey?
                if start.isEncrypted {
                    let pskData = Data(base64Encoded: peer.psk) ?? Data()
                    key = SymmetricKey(data: pskData)
                } else {
                    key = nil
                }

                streamStore.begin(
                    ipAddress: ipAddress,
                    start: start,
                    tempFileURL: tempURL,
                    fileHandle: fileHandle,
                    key: key
                )

                log.info("DirectConnect: stream_start (id=\(start.transferId), role=\(start.role), bytes=\(start.totalBytes)) from \(peer.displayName)")
            } catch {
                log.error("DirectConnect: Failed to init incoming stream \(start.transferId): \(error)")
            }
        }
    }

    private func handleIncomingStreamEnd(_ end: DirectStreamEndPayload, from peer: ManualPeer, ipAddress: String) {
        // Finish stream, then process it into a ClipboardItem.
        guard let state = streamStore.finish(ipAddress: ipAddress, transferId: end.transferId) else {
            log.warn("DirectConnect: stream_end for unknown transfer \(end.transferId) from \(peer.displayName)")
            return
        }

        let storagePath = DeckSQLManager.shared.getStorageDirectory()

        Self.processCompletedStreamAsync(
            end: end,
            peer: peer,
            ipAddress: ipAddress,
            state: state,
            storagePath: storagePath,
            service: self
        )
    }

    private nonisolated static func processCompletedStreamAsync(
        end: DirectStreamEndPayload,
        peer: ManualPeer,
        ipAddress: String,
        state: StreamStore.FinishedStream,
        storagePath: String,
        service: DirectConnectService
    ) {
        DispatchQueue.global(qos: .userInitiated).async { [weak service] in
            guard let service else { return }

            let result = Self.processCompletedStream(state: state, storagePath: storagePath)

            // Always clean up temp artifact (zip/data file).
            try? LANFileArchiver.cleanupTempArtifact(at: state.tempFileURL)

            Task { @MainActor [weak service] in
                service?.handleProcessedStreamResult(result, end: end, peer: peer, ipAddress: ipAddress)
            }
        }
    }

    private func handleProcessedStreamResult(
        _ result: ProcessCompletedStreamResult,
        end: DirectStreamEndPayload,
        peer: ManualPeer,
        ipAddress: String
    ) {
        switch result {
        case .failure(let message):
            log.error("DirectConnect: Failed to process completed stream \(end.transferId): \(message)")
            return

        case .success(let processed):
            let pasteboardType = PasteboardType(processed.type)
            let appName = processed.appName.isEmpty ? "Deck Share" : processed.appName

            let item = ClipboardItem(
                pasteboardType: pasteboardType,
                data: processed.data,
                previewData: nil,
                timestamp: processed.timestamp,
                appPath: "",
                appName: appName,
                searchText: processed.searchText,
                contentLength: processed.contentLength,
                tagId: -1,
                receivedFromLAN: true
            )

            if processed.isEncrypted {
                if let tagName = processed.tagName,
                   !tagName.isEmpty,
                   let tagColor = processed.tagColor,
                   !tagColor.isEmpty {
                    item.tagId = ensureTagExistsAndReturnId(name: tagName, colorHex: tagColor)
                }

                onDataReceived?(item, peer)
                log.info("DirectConnect: Received streamed item from \(peer.displayName)")
                return
            }

            // Plain stream -> request confirmation before inserting.
            let previewPayload = DirectTransferPayload(
                type: processed.type,
                itemType: processed.itemType,
                data: processed.data,
                searchText: processed.searchText,
                contentLength: processed.contentLength,
                timestamp: processed.timestamp,
                appName: processed.appName,
                tagName: processed.tagName,
                tagColor: processed.tagColor,
                protocolVersion: peer.protocolVersion,
                minimumSupportedProtocolVersion: peer.minimumSupportedProtocolVersion,
                appVersion: peer.appVersion
            )
            let preview = generatePreview(for: item, payload: previewPayload)

            let pendingReceive = PendingReceive(
                item: item,
                fromIP: ipAddress,
                fromName: peer.displayName,
                preview: preview,
                timestamp: Date()
            )

            if let callback = onReceiveConfirmationNeeded {
                callback(pendingReceive) { [weak self] accepted in
                    guard let self else { return }

                    if accepted {
                        if let tagName = processed.tagName,
                           !tagName.isEmpty,
                           let tagColor = processed.tagColor,
                           !tagColor.isEmpty {
                            item.tagId = self.ensureTagExistsAndReturnId(name: tagName, colorHex: tagColor)
                        }
                        self.onDataReceived?(item, peer)
                        log.info("DirectConnect: Accepted streamed item from \(peer.displayName)")
                    } else {
                        LANReceivedCleanup.removeArtifactsForDeletedClipboardItem(paths: item.normalizedFilePaths)
                        log.info("DirectConnect: Rejected streamed item from \(peer.displayName)")
                    }
                }
            } else {
                LANReceivedCleanup.removeArtifactsForDeletedClipboardItem(paths: item.normalizedFilePaths)
                log.warn("DirectConnect: Confirmation handler missing; rejecting streamed item from \(peer.displayName)")
            }
        }
    }

    nonisolated private static func processCompletedStream(
        state: StreamStore.FinishedStream,
        storagePath: String
    ) -> ProcessCompletedStreamResult {
        var archiveTransferDirForFailureCleanup: URL?

        do {
            let start = state.start

            switch start.role {
            case "archive":
                // Persist extracted files under Deck's storage directory.
                let storageURL = URL(fileURLWithPath: storagePath, isDirectory: true)

                let receivedRoot = storageURL.appendingPathComponent("LANReceived", isDirectory: true)
                try FileManager.default.createDirectory(at: receivedRoot, withIntermediateDirectories: true)

                let safeTransferId = LANFileArchiver.safeTransferComponent(start.transferId)
                let uniqueSuffix = "\(Int(Date().timeIntervalSince1970 * 1000))-\(UUID().uuidString.prefix(8))"
                let transferDir = receivedRoot.appendingPathComponent("\(safeTransferId)-\(uniqueSuffix)", isDirectory: true)
                try FileManager.default.createDirectory(at: transferDir, withIntermediateDirectories: true)
                archiveTransferDirForFailureCleanup = transferDir

                try LANFileArchiver.extractArchive(at: state.tempFileURL, to: transferDir)

                let topLevel = try FileManager.default.contentsOfDirectory(
                    at: transferDir,
                    includingPropertiesForKeys: nil,
                    options: [.skipsHiddenFiles]
                )
                let fileListString = topLevel.map { $0.absoluteString }.joined(separator: "\n")
                let fileListData = Data(fileListString.utf8)
                let previewSearchText = topLevel.first?.absoluteString ?? start.searchText
                archiveTransferDirForFailureCleanup = nil

                return .success(
                    ProcessedIncomingItem(
                        type: start.type,
                        itemType: start.itemType,
                        data: fileListData,
                        searchText: previewSearchText,
                        contentLength: max(start.contentLength, fileListData.count),
                        timestamp: start.timestamp,
                        appName: start.appName,
                        tagName: start.tagName,
                        tagColor: start.tagColor,
                        isEncrypted: start.isEncrypted
                    )
                )

            case "data":
                let data = try Data(contentsOf: state.tempFileURL, options: [.mappedIfSafe])
                let isTextLike: Bool = {
                    switch ClipItemType(rawValue: start.itemType) {
                    case .text, .richText, .code, .url, .color:
                        return true
                    default:
                        return false
                    }
                }()
                let inferredLength = isTextLike ? start.searchText.count : data.count
                let finalLength = start.contentLength > 0 ? start.contentLength : inferredLength

                return .success(
                    ProcessedIncomingItem(
                        type: start.type,
                        itemType: start.itemType,
                        data: data,
                        searchText: start.searchText,
                        contentLength: finalLength,
                        timestamp: start.timestamp,
                        appName: start.appName,
                        tagName: start.tagName,
                        tagColor: start.tagColor,
                        isEncrypted: start.isEncrypted
                    )
                )

            default:
                return .failure("Unknown stream role \(start.role)")
            }
        } catch {
            if let archiveTransferDirForFailureCleanup {
                LANFileArchiver.cleanupFailedReceiveDirectory(
                    at: archiveTransferDirForFailureCleanup,
                    context: "failed DirectConnect archive receive"
                )
            }
            return .failure(String(describing: error))
        }
    }

private func generatePreview(for item: ClipboardItem, payload: DirectTransferPayload) -> String {
        switch item.itemType {
        case .text, .url, .color:
            // Text: show the first 100 characters
            let text = payload.searchText
            if text.count > 100 {
                return String(text.prefix(100)) + "..."
            }
            return text

        case .image:
            let size = payload.data.count
            if size > 1024 * 1024 {
                return String(
                    format: NSLocalizedString("图片 (%@ MB)", comment: "Direct connect preview image size in MB"),
                    String(format: "%.1f", Double(size) / 1024 / 1024)
                )
            } else if size > 1024 {
                return String(
                    format: NSLocalizedString("图片 (%@ KB)", comment: "Direct connect preview image size in KB"),
                    String(format: "%.1f", Double(size) / 1024)
                )
            } else {
                return String(
                    format: NSLocalizedString("图片 (%d 字节)", comment: "Direct connect preview image size in bytes"),
                    size
                )
            }

        case .file:
            if let url = URL(string: payload.searchText) {
                return String(
                    format: NSLocalizedString("文件: %@", comment: "Direct connect preview file name"),
                    url.lastPathComponent
                )
            }
            return NSLocalizedString("文件", comment: "Direct connect preview file")

        case .richText:
            return NSLocalizedString("富文本内容", comment: "Direct connect preview rich text")
        case .code:
            return NSLocalizedString("代码片段", comment: "Direct connect preview code snippet")
        }
    }


    // MARK: - Tag Metadata

    private struct TagMetadata: Sendable {
        let name: String
        let colorHex: String
    }

    private func exportTagMetadata(for item: ClipboardItem) -> TagMetadata? {
        guard item.tagId >= 0 else { return nil }
        let allTags = DeckTag.systemTags + DeckUserDefaults.userTags
        guard let tag = allTags.first(where: { $0.id == item.tagId }) else { return nil }
        return TagMetadata(name: tag.name, colorHex: tag.colorHex)
    }

    private func ensureTagExistsAndReturnId(name: String, colorHex: String) -> Int {
        let allTags = DeckTag.systemTags + DeckUserDefaults.userTags
        if let existing = allTags.first(where: { $0.name == name }) {
            return existing.id
        }

        var userTags = DeckUserDefaults.userTags
        let maxUserId = userTags.map(\.id).max() ?? 4
        let colorIndex = DeckTag.colorIndex(from: colorHex)
        let newTag = DeckTag(id: maxUserId + 1, name: name, colorIndex: colorIndex, isSystem: false)
        userTags.append(newTag)
        DeckUserDefaults.userTags = userTags

        var order = DeckUserDefaults.tagDisplayOrder
        if !order.contains(newTag.id) {
            order.append(newTag.id)
            DeckUserDefaults.tagDisplayOrder = order
        }

        return newTag.id
    }

    func sendItem(_ item: ClipboardItem, to peer: ManualPeer) async -> Bool {
        guard let connection = connections[peer.ipAddress] else {
            await log.error("DirectConnect: No connection to \(peer.ipAddress)")
            return false
        }

        guard authenticatedConnections.contains(peer.ipAddress) else {
            await log.error("DirectConnect: Connection not authenticated for \(peer.ipAddress)")
            return false
        }

        // Snapshot lightweight metadata on the main actor.
        let pasteboardTypeRaw = item.pasteboardType.rawValue
        let itemTypeRaw = item.itemType.rawValue
        let searchText = item.searchText
        let contentLength = item.contentLength
        let timestamp = item.timestamp
        let appName = item.appName
        let appVersion = currentAppVersionString()
        let tagMeta = exportTagMetadata(for: item)

        let useSecurityMode = isSecurityModeEnabled

        let inlineThreshold = inlinePayloadThresholdBytes
        let chunkSize = streamChunkSizeBytes
        let isFileURL = (item.pasteboardType == .fileURL)
        let filePaths: [String] = isFileURL ? (item.filePaths ?? []) : []
        let resolvedDataSnapshot = isFileURL ? Data() : (item.resolvedData() ?? item.data)
        let directProtocolVersion = directProtocolVersion
        let minimumSupportedDirectProtocolVersion = minimumSupportedDirectProtocolVersion

        return await Self.sendItemOnIOQueue(
            queue: ioQueue,
            connection: connection,
            peer: peer,
            useSecurityMode: useSecurityMode,
            pasteboardTypeRaw: pasteboardTypeRaw,
            itemTypeRaw: itemTypeRaw,
            searchText: searchText,
            contentLength: contentLength,
            timestamp: timestamp,
            appName: appName,
            appVersion: appVersion,
            tagMeta: tagMeta,
            inlineThreshold: inlineThreshold,
            chunkSize: chunkSize,
            isFileURL: isFileURL,
            filePaths: filePaths,
            resolvedDataSnapshot: resolvedDataSnapshot,
            directProtocolVersion: directProtocolVersion,
            minimumSupportedDirectProtocolVersion: minimumSupportedDirectProtocolVersion
        )
    }

    private nonisolated static func sendItemOnIOQueue(
        queue: DispatchQueue,
        connection: NWConnection,
        peer: ManualPeer,
        useSecurityMode: Bool,
        pasteboardTypeRaw: String,
        itemTypeRaw: String,
        searchText: String,
        contentLength: Int,
        timestamp: Int64,
        appName: String,
        appVersion: String,
        tagMeta: TagMetadata?,
        inlineThreshold: Int,
        chunkSize: Int,
        isFileURL: Bool,
        filePaths: [String],
        resolvedDataSnapshot: Data,
        directProtocolVersion: Int,
        minimumSupportedDirectProtocolVersion: Int
    ) async -> Bool {
        await withCheckedContinuation { continuation in
            let connectionBox = UncheckedSendable(connection)
            let continuationBox = UncheckedSendable(continuation)

            queue.async {

                // Local helper: length-prefix framing.
                func sendFramed(_ payload: Data, completion: @escaping (NWError?) -> Void) {
                    var length = UInt32(payload.count).bigEndian
                    var framed = Data(bytes: &length, count: 4)
                    framed.append(payload)
                    let completionBox = UncheckedSendable(completion)
                    connectionBox.value.send(content: framed, completion: .contentProcessed { error in
                        completionBox.value(error)
                    })
                }

                func finishOnce(_ success: Bool, didFinish: inout Bool) {
                    if didFinish { return }
                    didFinish = true
                    continuationBox.value.resume(returning: success)
                }

                do {
                    // Prepare key if security mode is enabled.
                    let useSecurity = useSecurityMode
                    let pskData = Data(base64Encoded: peer.psk) ?? Data()
                    let key = SymmetricKey(data: pskData)

                    // Resolve payload bytes (for non-file items).
                    let resolvedData = resolvedDataSnapshot
                    let shouldStream = isFileURL || resolvedData.count > inlineThreshold

                    var didFinish = false

                    // Inline (small) payloads keep old behavior.
                    if !shouldStream {
                        let payload = DirectTransferPayload(
                            type: pasteboardTypeRaw,
                            itemType: itemTypeRaw,
                            data: resolvedData,
                            searchText: searchText,
                            contentLength: contentLength,
                            timestamp: timestamp,
                            appName: appName,
                            tagName: tagMeta?.name,
                            tagColor: tagMeta?.colorHex,
                            protocolVersion: directProtocolVersion,
                            minimumSupportedProtocolVersion: minimumSupportedDirectProtocolVersion,
                            appVersion: appVersion
                        )

                        let payloadData = try JSONEncoder().encode(payload)
                        let message: DirectMessage

                        if useSecurity {
                            let sealedBox = try AES.GCM.seal(payloadData, using: key)
                            guard let encryptedData = sealedBox.combined else {
                                log.error("DirectConnect: Encryption produced empty payload for inline item")
                                finishOnce(false, didFinish: &didFinish)
                                return
                            }
                            message = DirectMessage(type: .data, payload: encryptedData)
                        } else {
                            message = DirectMessage(type: .plainData, payload: payloadData)
                        }

                        let messageData = try JSONEncoder().encode(message)
                        sendFramed(messageData) { error in
                            if let error {
                                log.error("DirectConnect: Failed to send item: \(error)")
                                finishOnce(false, didFinish: &didFinish)
                                return
                            }
                            log.info("DirectConnect: Sent item to \(peer.ipAddress)")
                            finishOnce(true, didFinish: &didFinish)
                        }
                        return
                    }

                    // Streaming path (large payloads or file URLs).
                    let transferId = UUID().uuidString
                    let role = isFileURL ? "archive" : "data"
                    let totalBytes: Int64

                    // If file URLs: create a zip archive first, then stream the zip file.
                    var archiveURL: URL?
                    var archiveFileHandle: FileHandle?

                    if isFileURL {
                        guard !filePaths.isEmpty else {
                            log.error("DirectConnect: No file paths to send to \(peer.ipAddress)")
                            finishOnce(false, didFinish: &didFinish)
                            return
                        }

                        let tempTransferId = "dc-\(transferId)"
                        let zipURL = try LANFileArchiver.createArchive(fromPaths: filePaths, transferId: tempTransferId)
                        archiveURL = zipURL

                        let attrs = try FileManager.default.attributesOfItem(atPath: zipURL.path)
                        totalBytes = (attrs[.size] as? NSNumber)?.int64Value ?? 0

                        archiveFileHandle = try FileHandle(forReadingFrom: zipURL)
                    } else {
                        totalBytes = Int64(resolvedData.count)
                    }

                    // 1) Send stream_start control message (wrapped in DirectMessage).
                    let startPayload = DirectStreamStartPayload(
                        kind: "stream_start",
                        transferId: transferId,
                        role: role,
                        type: pasteboardTypeRaw,
                        itemType: itemTypeRaw,
                        searchText: searchText,
                        contentLength: contentLength,
                        timestamp: timestamp,
                        appName: appName,
                        tagName: tagMeta?.name,
                        tagColor: tagMeta?.colorHex,
                        totalBytes: totalBytes,
                        isEncrypted: useSecurity,
                        protocolVersion: directProtocolVersion,
                        minimumSupportedProtocolVersion: minimumSupportedDirectProtocolVersion,
                        appVersion: appVersion
                    )

                    let startData = try JSONEncoder().encode(startPayload)
                    let startMessage: DirectMessage
                    if useSecurity {
                        let sealedBox = try AES.GCM.seal(startData, using: key)
                        guard let encryptedStartData = sealedBox.combined else {
                            throw NSError(
                                domain: "DirectConnect",
                                code: -31,
                                userInfo: [NSLocalizedDescriptionKey: "Encryption produced empty payload for stream_start"]
                            )
                        }
                        startMessage = DirectMessage(type: .data, payload: encryptedStartData)
                    } else {
                        startMessage = DirectMessage(type: .plainData, payload: startData)
                    }

                    let startMessageData = try JSONEncoder().encode(startMessage)

                    func cleanupAndFinish(_ success: Bool) {
                        // Close file handle and remove temp archive if needed.
                        try? archiveFileHandle?.close()
                        if let archiveURL {
                            try? LANFileArchiver.cleanupTempArtifact(at: archiveURL)
                        }
                        finishOnce(success, didFinish: &didFinish)
                    }

                    sendFramed(startMessageData) { error in
                        if let error {
                            log.error("DirectConnect: Failed to send stream_start: \(error)")
                            cleanupAndFinish(false)
                            return
                        }

                        var seq: UInt32 = 0
                        var offset: Int = 0

                        func nextPlainChunk() -> Data? {
                            // Stream from file if present, otherwise from memory.
                            if let archiveFileHandle {
                                let data = archiveFileHandle.readData(ofLength: chunkSize)
                                return data.isEmpty ? nil : data
                            } else {
                                guard offset < resolvedData.count else { return nil }
                                let end = min(offset + chunkSize, resolvedData.count)
                                let chunk = resolvedData.subdata(in: offset..<end)
                                offset = end
                                return chunk
                            }
                        }

                        func sendNextChunk() {
                            guard let plainChunk = nextPlainChunk() else {
                                // 3) All chunks sent -> send stream_end.
                                do {
                                    let endPayload = DirectStreamEndPayload(kind: "stream_end", transferId: transferId)
                                    let endData = try JSONEncoder().encode(endPayload)

                                    let endMessage: DirectMessage
                                    if useSecurity {
                                        let sealedBox = try AES.GCM.seal(endData, using: key)
                                        guard let encryptedEndData = sealedBox.combined else {
                                            throw NSError(
                                                domain: "DirectConnect",
                                                code: -32,
                                                userInfo: [NSLocalizedDescriptionKey: "Encryption produced empty payload for stream_end"]
                                            )
                                        }
                                        endMessage = DirectMessage(type: .data, payload: encryptedEndData)
                                    } else {
                                        endMessage = DirectMessage(type: .plainData, payload: endData)
                                    }

                                    let endMessageData = try JSONEncoder().encode(endMessage)
                                    sendFramed(endMessageData) { error in
                                        if let error {
                                            log.error("DirectConnect: Failed to send stream_end: \(error)")
                                            cleanupAndFinish(false)
                                            return
                                        }
                                        log.info("DirectConnect: Sent streamed item to \(peer.ipAddress)")
                                        cleanupAndFinish(true)
                                    }
                                } catch {
                                    log.error("DirectConnect: Failed to encode stream_end: \(error)")
                                    cleanupAndFinish(false)
                                }
                                return
                            }

                            do {
                                let chunkPayload: Data
                                let encryptedFlag: Bool

                                if useSecurity {
                                    let sealedBox = try AES.GCM.seal(plainChunk, using: key)
                                    guard let encryptedChunk = sealedBox.combined else {
                                        throw NSError(
                                            domain: "DirectConnect",
                                            code: -33,
                                            userInfo: [NSLocalizedDescriptionKey: "Encryption produced empty payload for stream chunk"]
                                        )
                                    }
                                    chunkPayload = encryptedChunk
                                    encryptedFlag = true
                                } else {
                                    chunkPayload = plainChunk
                                    encryptedFlag = false
                                }

                                let frame = StreamChunkFrame.build(
                                    transferId: transferId,
                                    sequence: seq,
                                    isEncrypted: encryptedFlag,
                                    payload: chunkPayload
                                )

                                sendFramed(frame) { error in
                                    if let error {
                                        log.error("DirectConnect: Failed to send stream chunk \(seq): \(error)")
                                        cleanupAndFinish(false)
                                        return
                                    }
                                    seq &+= 1
                                    sendNextChunk()
                                }
                            } catch {
                                log.error("DirectConnect: Failed to encrypt/send stream chunk \(seq): \(error)")
                                cleanupAndFinish(false)
                            }
                        }

                        // 2) Start streaming chunks.
                        sendNextChunk()
                    }
                } catch {
                    log.error("DirectConnect: Failed to send item: \(error)")
                    continuationBox.value.resume(returning: false)
                }
            }
        }
    }


    private func sendMessage(_ message: DirectMessage, to connection: NWConnection) {
        guard let messageData = try? JSONEncoder().encode(message) else { return }

        var length = UInt32(messageData.count).bigEndian
        let lengthData = Data(bytes: &length, count: 4)
        let fullData = lengthData + messageData

        connection.send(content: fullData, completion: .contentProcessed { error in
            if let error = error {
                log.error("DirectConnect: Failed to send message: \(error)")
            }
        })
    }

    private func handleEncryptedData(_ encryptedData: Data, from ipAddress: String) {
        guard let peer = manualPeers.first(where: { $0.ipAddress == ipAddress }) else {
            log.warn("DirectConnect: No peer for \(ipAddress)")
            return
        }

        Self.decodeEncryptedDataAsync(encryptedData, from: ipAddress, peer: peer, service: self)
    }

    private nonisolated static func decodeEncryptedDataAsync(
        _ encryptedData: Data,
        from ipAddress: String,
        peer: ManualPeer,
        service: DirectConnectService
    ) {
        DispatchQueue.global(qos: .utility).async { [weak service] in
            guard let service else { return }

            guard let pskData = Data(base64Encoded: peer.psk) else {
                log.warn("DirectConnect: No PSK for \(ipAddress)")
                return
            }

            // Decrypt payload (AES-GCM, combined).
            let key = SymmetricKey(data: pskData)
            guard let sealedBox = try? AES.GCM.SealedBox(combined: encryptedData),
                  let decryptedData = try? AES.GCM.open(sealedBox, using: key) else {
                log.warn("DirectConnect: Decryption failed from \(ipAddress)")
                return
            }

            // Stream control messages (JSON inside the encrypted envelope).
            if let start = try? JSONDecoder().decode(DirectStreamStartPayload.self, from: decryptedData),
               start.kind == "stream_start" {
                Task { @MainActor [weak service] in
                    service?.handleIncomingStreamStart(start, from: peer, ipAddress: ipAddress)
                }
                return
            }

            if let end = try? JSONDecoder().decode(DirectStreamEndPayload.self, from: decryptedData),
               end.kind == "stream_end" {
                Task { @MainActor [weak service] in
                    service?.handleIncomingStreamEnd(end, from: peer, ipAddress: ipAddress)
                }
                return
            }

            // Inline (non-stream) payload.
            guard let payload = try? JSONDecoder().decode(DirectTransferPayload.self, from: decryptedData) else {
                log.warn("DirectConnect: Failed to decode payload from \(ipAddress)")
                return
            }

            Task { @MainActor [weak service] in
                service?.handleEncryptedTransferPayload(payload, from: peer, ipAddress: ipAddress)
            }
        }
    }

    private func handleEncryptedTransferPayload(_ payload: DirectTransferPayload, from peer: ManualPeer, ipAddress: String) {
        updatePeerProtocolMetadata(
            for: ipAddress,
            protocolVersion: payload.protocolVersion,
            minimumSupportedProtocolVersion: payload.minimumSupportedProtocolVersion,
            appVersion: payload.appVersion
        )

        let pasteboardType = PasteboardType(payload.type)
        let inferredContentLength = payload.contentLength ?? (pasteboardType.isText() ? payload.searchText.count : payload.data.count)

        let ts = payload.timestamp ?? Int64(Date().timeIntervalSince1970)
        let appName = (payload.appName?.isEmpty == false) ? payload.appName! : "Deck Share"

        let item = ClipboardItem(
            pasteboardType: pasteboardType,
            data: payload.data,
            previewData: nil,
            timestamp: ts,
            appPath: "",
            appName: appName,
            searchText: payload.searchText,
            contentLength: inferredContentLength,
            tagId: -1,
            receivedFromLAN: true
        )

        if let tagName = payload.tagName,
           !tagName.isEmpty,
           let tagColor = payload.tagColor,
           !tagColor.isEmpty {
            item.tagId = ensureTagExistsAndReturnId(name: tagName, colorHex: tagColor)
        }

        onDataReceived?(item, peer)
        log.info("DirectConnect: Received item from \(peer.displayName)")
    }


    // MARK: - Network Interface

    /// Returns the cached physical interface (non-blocking).
    private func getPhysicalInterface() -> NWInterface? {
        let now = Date()

        let cached = cachedPhysicalInterface
        if let cacheTime = interfaceCacheTime,
           now.timeIntervalSince(cacheTime) < interfaceCacheTimeout,
           cached != nil {
            return cached
        }

        // Cache expired: refresh in the background (deduplicated, avoids repeatedly creating NWPathMonitor / queues)
        if interfaceRefreshTask == nil {
            interfaceRefreshTask = Task { [weak self] in
                guard let self else { return }
                let interface = await self.findPhysicalInterfaceAsync()
                self.cachedPhysicalInterface = interface
                self.interfaceCacheTime = Date()
                self.interfaceRefreshTask = nil
            }
        }

        return cached
    }

    /// Asynchronously finds the physical network interface (excludes VPN tunnels).
    nonisolated private func findPhysicalInterfaceAsync() async -> NWInterface? {
        await withCheckedContinuation { continuation in
            let monitor = NWPathMonitor()
            let queue = DispatchQueue(label: "deck.network.monitor")

            // Thread-safe flag so the continuation is resumed only once
            final class ResumeGuard: @unchecked Sendable {
                private var _resumed = false
                private let lock = NSLock()

                func tryResume() -> Bool {
                    lock.lock()
                    defer { lock.unlock() }
                    if _resumed { return false }
                    _resumed = true
                    return true
                }
            }
            let guard_ = ResumeGuard()

            monitor.pathUpdateHandler = { path in
                // Ensure resume happens only once
                guard guard_.tryResume() else { return }

                monitor.cancel()

                // Prefer Wi-Fi or wired interfaces that have an RFC1918 address.
                for interface in path.availableInterfaces where IOSSyncLANNetwork.hasPrivateIPv4Address(on: interface.name) {
                    switch interface.type {
                    case .wifi, .wiredEthernet:
                        continuation.resume(returning: interface)
                        return
                    default:
                        continue
                    }
                }

                // Otherwise pick any non-VPN interface with an RFC1918 address.
                if let first = path.availableInterfaces.first(where: { $0.type != .other && IOSSyncLANNetwork.hasPrivateIPv4Address(on: $0.name) }) {
                    continuation.resume(returning: first)
                    return
                }

                continuation.resume(returning: nil)
            }

            monitor.start(queue: queue)

            // Timeout guard
            queue.asyncAfter(deadline: .now() + 1.0) {
                // Ensure resume happens only once
                guard guard_.tryResume() else { return }
                monitor.cancel()
                continuation.resume(returning: nil)
            }
        }
    }

    // MARK: - Persistence

    private func loadManualPeers() {
        guard let data = UserDefaults.standard.data(forKey: "directConnectManualPeers") else {
            manualPeers = []
            refreshConnectedManualPeersMenuCache()
            return
        }

        do {
            let peers = try JSONDecoder().decode([ManualPeer].self, from: data)
            var didMigrate = false
            var hydratedPeers = peers.map { peer in
                var p = peer
                p.ipAddress = normalizedIPv4Address(p.ipAddress)
                p.isConnected = false

                if let stored = PSKKeychain.loadPSK(for: p.id) {
                    p.psk = stored
                } else if !p.psk.isEmpty {
                    _ = PSKKeychain.savePSK(p.psk, for: p.id)
                    didMigrate = true
                } else {
                    let generated = ManualPeer.generatePSK()
                    p.psk = generated
                    _ = PSKKeychain.savePSK(generated, for: p.id)
                    didMigrate = true
                }

                if p.lastKnownPort == nil,
                   let persistedPort = lastKnownGoodPortByIP[p.ipAddress]?.rawValue {
                    p.lastKnownPort = persistedPort
                    didMigrate = true
                }

                return p
            }

            let deduplication = deduplicateManualPeers(hydratedPeers)
            hydratedPeers = deduplication.peers
            if !deduplication.removedPeerIds.isEmpty || hydratedPeers.count != peers.count {
                didMigrate = true
                for peerId in deduplication.removedPeerIds {
                    PSKKeychain.deletePSK(for: peerId)
                }
                log.warn("DirectConnect: Removed \(deduplication.removedPeerIds.count) duplicate manual peer credential(s)")
            }

            let previousHintCount = lastKnownGoodPortByIP.count
            let validIPAddresses = Set(hydratedPeers.map(\.ipAddress))
            lastKnownGoodPortByIP = lastKnownGoodPortByIP.filter { validIPAddresses.contains($0.key) }
            if lastKnownGoodPortByIP.count != previousHintCount {
                didMigrate = true
            }

            for peer in hydratedPeers {
                if let storedPort = peer.lastKnownPort,
                   let endpointPort = NWEndpoint.Port(rawValue: storedPort) {
                    lastKnownGoodPortByIP[peer.ipAddress] = endpointPort
                }
            }

            manualPeers = hydratedPeers
            refreshConnectedManualPeersMenuCache()

            if didMigrate {
                saveManualPeers()
                persistPortHints()
            }
        } catch {
            log.error("DirectConnect: Failed to decode saved peers; clearing corrupted data. Error: \(error)")
            UserDefaults.standard.removeObject(forKey: "directConnectManualPeers")
            manualPeers = []
            refreshConnectedManualPeersMenuCache()
        }
    }

    private func saveManualPeers() {
        refreshConnectedManualPeersMenuCache()
        // Save all manually added peers (PSK excluded)
        if let data = try? JSONEncoder().encode(manualPeers) {
            UserDefaults.standard.set(data, forKey: "directConnectManualPeers")
        }
        persistPortHints()
    }

    func connectedManualPeersMenuSnapshot() -> [ManualPeer] {
        menuSnapshotLock.lock()
        defer { menuSnapshotLock.unlock() }
        return connectedManualPeersMenuCache
    }

    private func refreshConnectedManualPeersMenuCache() {
        let connected = manualPeers.filter(\.isConnected)
        menuSnapshotLock.lock()
        connectedManualPeersMenuCache = connected
        menuSnapshotLock.unlock()
    }


    private func normalizedIPv4Address(_ ipAddress: String) -> String {
        ipAddress.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func deduplicateManualPeers(_ peers: [ManualPeer]) -> (peers: [ManualPeer], removedPeerIds: [UUID]) {
        var grouped: [String: [ManualPeer]] = [:]
        for peer in peers {
            let key = normalizedIPv4Address(peer.ipAddress)
            guard !key.isEmpty else { continue }
            grouped[key, default: []].append(peer)
        }

        var result: [ManualPeer] = []
        var removedPeerIds: [UUID] = []

        for ipAddress in grouped.keys.sorted() {
            guard let group = grouped[ipAddress], !group.isEmpty else { continue }
            var sorted = group.sorted { lhs, rhs in
                let lhsSeen = lhs.lastSeen ?? .distantPast
                let rhsSeen = rhs.lastSeen ?? .distantPast
                if lhsSeen != rhsSeen { return lhsSeen > rhsSeen }
                if (lhs.lastKnownPort != nil) != (rhs.lastKnownPort != nil) {
                    return lhs.lastKnownPort != nil
                }
                return lhs.displayName < rhs.displayName
            }

            var keep = sorted.removeFirst()
            keep.ipAddress = ipAddress
            keep.isConnected = false

            for duplicate in sorted {
                removedPeerIds.append(duplicate.id)

                if keep.displayName == keep.ipAddress,
                   !duplicate.displayName.isEmpty,
                   duplicate.displayName != duplicate.ipAddress {
                    keep.displayName = duplicate.displayName
                }
                if keep.lastSeen == nil || (duplicate.lastSeen ?? .distantPast) > (keep.lastSeen ?? .distantPast) {
                    keep.lastSeen = duplicate.lastSeen
                }
                if keep.protocolVersion == nil {
                    keep.protocolVersion = duplicate.protocolVersion
                }
                if keep.minimumSupportedProtocolVersion == nil {
                    keep.minimumSupportedProtocolVersion = duplicate.minimumSupportedProtocolVersion
                }
                if keep.appVersion == nil {
                    keep.appVersion = duplicate.appVersion
                }
                if keep.lastKnownPort == nil {
                    keep.lastKnownPort = duplicate.lastKnownPort
                }
                if keep.psk.isEmpty, !duplicate.psk.isEmpty {
                    keep.psk = duplicate.psk
                }
            }

            result.append(keep)
        }

        result.sort { lhs, rhs in
            let lhsSeen = lhs.lastSeen ?? .distantPast
            let rhsSeen = rhs.lastSeen ?? .distantPast
            if lhsSeen != rhsSeen { return lhsSeen > rhsSeen }
            return lhs.ipAddress < rhs.ipAddress
        }

        return (result, removedPeerIds)
    }

    // MARK: - Helpers

    private func isValidIPAddress(_ ip: String) -> Bool {
        let parts = ip.split(separator: ".")
        guard parts.count == 4 else { return false }
        return parts.allSatisfy { part in
            guard let num = Int(part), num >= 0, num <= 255 else { return false }
            return true
        }
    }

    private func timingSafeCompare(_ lhs: Data, _ rhs: Data) -> Bool {
        guard lhs.count == rhs.count else { return false }
        var diff: UInt8 = 0
        lhs.withUnsafeBytes { leftBytes in
            rhs.withUnsafeBytes { rightBytes in
                let left = leftBytes.bindMemory(to: UInt8.self)
                let right = rightBytes.bindMemory(to: UInt8.self)
                for i in 0..<lhs.count {
                    diff |= left[i] ^ right[i]
                }
            }
        }
        return diff == 0
    }
}

// MARK: - Protocol Messages

nonisolated private enum DirectMessageType: String, Codable {
    case challenge
    case challengeResponse
    case authSuccess
    case authFailed
    case data           // encrypted data (secure mode)
    case plainData      // plaintext data (non-secure mode)
}

nonisolated private struct DirectMessage: Codable {
    let type: DirectMessageType
    let payload: Data
}

// MARK: - Transfer Payload

nonisolated private struct DirectTransferPayload: Codable, Sendable {
    let type: String
    let itemType: String
    let data: Data
    let searchText: String

    // Optional metadata (backward-compatible).
    let contentLength: Int?
    let timestamp: Int64?
    let appName: String?
    let tagName: String?
    let tagColor: String?
    let protocolVersion: Int?
    let minimumSupportedProtocolVersion: Int?
    let appVersion: String?
}

nonisolated private struct DirectStreamStartPayload: Codable, Sendable {
    let kind: String            // "stream_start"
    let transferId: String      // UUID string
    let role: String            // "data" | "archive"
    let type: String            // pasteboardType
    let itemType: String        // ClipItemType
    let searchText: String
    let contentLength: Int
    let timestamp: Int64
    let appName: String
    let tagName: String?
    let tagColor: String?

    let totalBytes: Int64
    let isEncrypted: Bool
    let protocolVersion: Int?
    let minimumSupportedProtocolVersion: Int?
    let appVersion: String?
}

nonisolated private struct DirectStreamEndPayload: Codable, Sendable {
    let kind: String            // "stream_end"
    let transferId: String      // UUID string
}


// MARK: - Stream Chunk Frame (binary)

nonisolated private struct StreamChunkFrame: Sendable {

    // "DCK2" (Deck Chunk v2)
    private static let magic: [UInt8] = [0x44, 0x43, 0x4B, 0x32]
    private static let version: UInt8 = 1

    private static let headerSize = 32

    let transferId: String      // UUID string
    let sequence: UInt32
    let isEncrypted: Bool
    let payload: Data

    static func parse(_ data: Data) -> StreamChunkFrame? {
        guard data.count >= headerSize else { return nil }

        // Magic
        guard data[0] == magic[0],
              data[1] == magic[1],
              data[2] == magic[2],
              data[3] == magic[3] else { return nil }

        // Version: accept current and any newer compatible frame that still keeps the same base header.
        let receivedVersion = data[4]
        guard receivedVersion >= version else { return nil }

        let flags = data[5]
        let encrypted = (flags & 0x01) != 0

        // Reserved: data[6], data[7]
        let uuidOffset = 8

        // UUID bytes (16)
        let uuidTuple: uuid_t = (
            data[uuidOffset + 0],
            data[uuidOffset + 1],
            data[uuidOffset + 2],
            data[uuidOffset + 3],
            data[uuidOffset + 4],
            data[uuidOffset + 5],
            data[uuidOffset + 6],
            data[uuidOffset + 7],
            data[uuidOffset + 8],
            data[uuidOffset + 9],
            data[uuidOffset + 10],
            data[uuidOffset + 11],
            data[uuidOffset + 12],
            data[uuidOffset + 13],
            data[uuidOffset + 14],
            data[uuidOffset + 15]
        )
        let transferId = UUID(uuid: uuidTuple).uuidString

        let seqOffset = 24
        let lenOffset = 28

        let sequence = readUInt32BE(data, at: seqOffset)
        let payloadLength = Int(readUInt32BE(data, at: lenOffset))

        guard payloadLength >= 0, data.count == headerSize + payloadLength else { return nil }

        let payload = data.subdata(in: headerSize..<(headerSize + payloadLength))

        return StreamChunkFrame(
            transferId: transferId,
            sequence: sequence,
            isEncrypted: encrypted,
            payload: payload
        )
    }

    static func build(transferId: String, sequence: UInt32, isEncrypted: Bool, payload: Data) -> Data {
        var data = Data(capacity: headerSize + payload.count)

        // Magic + version
        data.append(contentsOf: magic)
        data.append(version)

        // Flags
        data.append(isEncrypted ? 0x01 : 0x00)

        // Reserved
        data.append(0x00)
        data.append(0x00)

        // UUID (16 bytes)
        let uuid = UUID(uuidString: transferId) ?? UUID()
        var uuidBytes = uuid.uuid
        withUnsafeBytes(of: &uuidBytes) { raw in
            data.append(contentsOf: raw)
        }

        // Sequence + length
        appendUInt32BE(&data, sequence)
        appendUInt32BE(&data, UInt32(payload.count))

        // Payload
        data.append(payload)
        return data
    }

    // MARK: - Binary helpers

    private static func readUInt32BE(_ data: Data, at offset: Int) -> UInt32 {
        let b0 = UInt32(data[offset + 0]) << 24
        let b1 = UInt32(data[offset + 1]) << 16
        let b2 = UInt32(data[offset + 2]) << 8
        let b3 = UInt32(data[offset + 3])
        return b0 | b1 | b2 | b3
    }

    private static func appendUInt32BE(_ data: inout Data, _ value: UInt32) {
        var v = value.bigEndian
        withUnsafeBytes(of: &v) { raw in
            data.append(contentsOf: raw)
        }
    }
}
