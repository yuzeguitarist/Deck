// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import os.lock
@preconcurrency import MultipeerConnectivity
import CryptoKit

// MARK: - MultipeerService

@Observable
@MainActor
final class MultipeerService: NSObject {
    static let shared = MultipeerService()

    private let serviceType = "deck-share"
    let currentProtocolVersion = LANProtocolV3.multipeerProtocolVersion
    let minimumSupportedProtocolVersion = LANProtocolV3.multipeerMinimumSupportedVersion
    /// Persistent Ed25519 identity keypair for this Mac (stored in Keychain) (N03 / D05).
    @ObservationIgnored private(set) var localIdentityPrivateKey: Curve25519.Signing.PrivateKey?
    @ObservationIgnored private var identityLoadTask: Task<Void, Never>?
    var localIdentityPublicKeyRaw: Data? {
        localIdentityPrivateKey?.publicKey.rawRepresentation
    }
    var peerID: MCPeerID?
    /// Keep the Bonjour advertiser/browser lightweight while idle. `MCSession`
    /// owns the hot gcksession send/recv workers, so create it only when an
    /// actual invitation/connection/send path needs it.
    var session: MCSession?
    var advertiser: MCNearbyServiceAdvertiser?
    var browser: MCNearbyServiceBrowser?
    var peerMetadata: [MCPeerID: PeerRuntimeMetadata] = [:]

    var discoveredPeers: [PeerDevice] = []
    var connectedPeers: [PeerDevice] = []
    var rememberedPeers: [RememberedLANPeer] = []
    private(set) var isRunning = false
    @ObservationIgnored private let menuSnapshotLock = NSLock()
    @ObservationIgnored private var connectedPeersMenuCache: [PeerDevice] = []

    var connectingPeers: Set<MCPeerID> = []
    /// Next time a manual retry is allowed after a rejection/timeout.
    var rejectedPeersRetryAt: [MCPeerID: Date] = [:]
    let rejectedRetryDelay: TimeInterval = 60.0

    /// Heavy payload encode/decode + crypto should never run on the main actor.
    nonisolated let payloadQueue = DispatchQueue(label: "deck.multipeer.payload", qos: .utility)
    @ObservationIgnored let incomingSessionEvents = LANSessionEventQueue()

    /// Prefer streaming resources for large payloads (MCSession.send is best-effort for small data).
    let inlinePayloadThresholdBytes: Int = 1_048_576  // 1MB
    /// Cap in-memory AEAD encryption/decryption of Multipeer resources (use DirectConnect streaming for >256 MiB transfers).
    nonisolated static let maxInMemoryResourcePlaintextBytes: Int64 = 256 * 1024 * 1024
    /// AES-GCM combined ciphertext overhead (12-byte nonce + 16-byte authentication tag).
    nonisolated static let multipeerAEADOverheadBytes: Int64 = 28
    nonisolated static let maxInMemoryEncryptedResourceWireBytes: Int64 = maxInMemoryResourcePlaintextBytes + multipeerAEADOverheadBytes

    struct IncomingResourceManifest: Sendable {
        enum Role: String, Sendable {
            case data
            case archive
        }

        let role: Role
        let transferId: String
        let pasteboardType: String
        let itemType: String
        let searchText: String
        let contentLength: Int
        let timestamp: Int64
        let appName: String
        let isEncrypted: Bool
        let tagName: String?
        let tagColor: String?
        let receivedAt: Date
    }

    struct PendingReceivedResource: Sendable {
        let claimedURL: URL
        let receivedAt: Date
    }

    /// Keyed by "<peerDisplayName>|<transferId>" to avoid collisions.
    var incomingResourceManifests: [String: IncomingResourceManifest] = [:]
    var pendingReceivedResources: [String: PendingReceivedResource] = [:]


    // Discovery power management (sleep/wake)
    var lifecycleObservers: [NSObjectProtocol] = []
    var isDiscoverySuspended = false
    var isNetworkingSuspendedForInactivity = false
    var isAdvertising = false
    var isBrowsing = false

    var refreshDiscoveryTask: Task<Void, Never>?
    var wakeRecoveryTask: Task<Void, Never>?
    var idleSuspensionTask: Task<Void, Never>?
    var pendingAutoReconnectTasks: [MCPeerID: Task<Void, Never>] = [:]

    /// V1 hotfix: avoid frequent Multipeer/Bonjour stop-start churn.
    /// Stability first; LAN sharing is opt-in, so we accept keeping discovery alive while enabled.
    let lifecyclePowerManagementEnabled = false
    let browsingPauseWhenConnectedEnabled = false

    let wakeRecoveryDelayNanoseconds: UInt64 = 1_500_000_000
    let autoReconnectDebounceNanoseconds: UInt64 = 1_000_000_000
    let idleSuspensionCheckIntervalNanoseconds: UInt64 = 5_000_000_000
    let idleSuspensionUserIdleThreshold: TimeInterval = 8.0
    let minimumIdleSuspensionDelayNanoseconds: UInt64 = 1_000_000_000

    struct OutgoingPairingState {
        let peer: PeerDevice
        let ephemeralPrivateKey: Curve25519.KeyAgreement.PrivateKey
        let senderNonce: Data
        let senderCommit: Data
        var peerEphemeralPublicKey: Data?
        var peerNonce: Data?
        var peerIdentityPublicKey: Data?
        var expectedSASCode: String?
        var hasSubmittedLocalCode: Bool = false
        var senderConfirmTag: Data?
        var expectedReceiverTag: Data?
        var transcriptHash: Data?
        var derivedSessionKeys: LANProtocolV3.MultipeerSessionKeys?
    }

    struct IncomingPairingState {
        let peerID: MCPeerID
        let senderCommit: Data
        let senderIdentityPublicKey: Data
        let ephemeralPrivateKey: Curve25519.KeyAgreement.PrivateKey
        let receiverNonce: Data
        var senderEphemeralPublicKey: Data?
        var senderNonce: Data?
        var pairingCode: String?
        var expectedSenderTag: Data?
        var receiverConfirmTag: Data?
        var transcriptHash: Data?
        var derivedSessionKeys: LANProtocolV3.MultipeerSessionKeys?
    }

    /// Thread-safe per-session send/receive envelope sequence and resource transfer replay tracker.
    nonisolated final class ReplayTracker: @unchecked Sendable {
        private static let maxSeenResourcesPerSession = 10_000
        private let lock = NSLock()
        private var sendSequences: [Data: UInt32] = [:]
        private var lastReceivedSequences: [Data: UInt32] = [:]
        private var seenResourceTransfers: [Data: Set<String>] = [:]

        func reset(sessionId: Data) {
            lock.lock()
            sendSequences.removeValue(forKey: sessionId)
            lastReceivedSequences.removeValue(forKey: sessionId)
            seenResourceTransfers.removeValue(forKey: sessionId)
            lock.unlock()
        }

        func clearAll() {
            lock.lock()
            sendSequences.removeAll()
            lastReceivedSequences.removeAll()
            seenResourceTransfers.removeAll()
            lock.unlock()
        }

        func nextSendSequence(for sessionId: Data) -> UInt32? {
            lock.lock()
            defer { lock.unlock() }
            let current = sendSequences[sessionId] ?? 0
            guard current < UInt32.max else { return nil }
            let next = current + 1
            sendSequences[sessionId] = next
            return next
        }

        func acceptReceiveSequence(_ sequence: UInt32, for sessionId: Data) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            let last = lastReceivedSequences[sessionId] ?? 0
            guard sequence > last else { return false }
            lastReceivedSequences[sessionId] = sequence
            return true
        }

        func acceptResourceTransfer(_ transferId: String, for sessionId: Data) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            var seen = seenResourceTransfers[sessionId] ?? []
            guard !seen.contains(transferId), seen.count < Self.maxSeenResourcesPerSession else {
                return false
            }
            seen.insert(transferId)
            seenResourceTransfers[sessionId] = seen
            return true
        }
    }

    var pendingVerification: PeerDevice?
    var outgoingPairing: OutgoingPairingState?
    var incomingPairing: IncomingPairingState?
    var isWaitingForCode = false
    var activeVerificationPeerID: MCPeerID?
    var waitingCodePeerID: MCPeerID?
    /// Peers whose Ed25519 identity has been cryptographically verified in the current session.
    var verifiedIdentityPublicKeys: [MCPeerID: Data] = [:]
    /// Pinned Ed25519 keys verified from an inbound invitation; enforced by post-connect identity challenge.
    var expectedPinnedIdentityKeys: [MCPeerID: Data] = [:]
    /// Pending post-connect Ed25519 identity challenges for non-security-mode or freshly accepted peers.
    var pendingIdentityChallenges: [MCPeerID: (nonce: Data, expectedPublicKey: Data?)] = [:]
    /// Recently accepted signed invitation nonces to prevent replay within the timestamp window.
    var seenInviteNonces: [Data: Date] = [:]
    /// Service-wide epoch bumped on full reset / Security Mode toggle so all stale async decodes drop cleanly.
    var globalSessionEpoch: UInt64 = 0
    /// Per-peer generation bumped on that peer's disconnect or key rotation without affecting other peers.
    var peerSessionGenerations: [MCPeerID: UInt64] = [:]
    /// Per-peer cooldown after failed/timed-out pairing commits to prevent pairing-slot DoS.
    var pairingCommitCooldownUntil: [MCPeerID: Date] = [:]
    var activeOutgoingSends = 0
    /// Counts incoming delegate payloads queued or being processed.
    nonisolated let inFlightIncomingData = OSAllocatedUnfairLock(initialState: 0)
    /// A transfer, an invitation or a verification is under way.
    var isExchanging: Bool {
        activeOutgoingSends > 0 || inFlightIncomingData.withLock { $0 > 0 }
            || !pendingReceivedResources.isEmpty || !incomingResourceManifests.isEmpty
            || pendingInvitation != nil || pendingVerification != nil || activeVerificationPeerID != nil
            || waitingCodePeerID != nil || outgoingPairing != nil || incomingPairing != nil
    }

    var currentTOTPCode: String? {
        guard isWaitingForCode else { return nil }
        return incomingPairing?.pairingCode
    }
    var verificationTimeoutTask: Task<Void, Never>?
    let verificationTimeout: TimeInterval = 60  // 60-second timeout

    var pendingInvitation: PendingInvitation?
    var invitationTimeoutTask: Task<Void, Never>?
    let invitationTimeout: TimeInterval = 30  // 30-second timeout

    var onCodeRequired: ((String) -> Void)?  // Receiver: shows the TOTP code to the user
    var onTOTPInputRequired: ((PeerDevice) -> Void)?  // Sender: needs the user to enter the peer's TOTP
    var onDataReceived: ((ClipboardItem, PeerDevice) -> Void)?
    var onGroupReceived: ((String, String, [ClipboardItem], PeerDevice) -> Void)?  // (groupName, colorHex, items, peer)
    var onVerificationSuccess: (() -> Void)?
    var onVerificationFailed: (() -> Void)?
    var onInvitationReceived: ((PendingInvitation) -> Void)?  // Incoming connection invitation awaiting user confirmation

    // Directional session keys established after Commit-then-Reveal X25519 SAS verification (N02 / D06 / N23).
    var peerSessionKeys: [MCPeerID: LANProtocolV3.MultipeerSessionKeys] = [:]
    nonisolated let replayTracker = ReplayTracker()
    @ObservationIgnored private var securityModeObserver: NSObjectProtocol?

    // Continuation waiting for verification
    var verificationContinuation: CheckedContinuation<Bool, Never>?

    private override init() {
        super.init()
        loadRememberedPeers()
        securityModeObserver = NotificationCenter.default.addObserver(
            forName: .deckSecurityModeDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleSecurityModeDidChange()
            }
        }
    }

    private func handleSecurityModeDidChange() {
        cancelVerification()
        if isRunning {
            log.info("MultipeerService: Security Mode changed; disconnecting active sessions and refreshing discovery")
            restart()
        } else {
            tearDownNetworkingStack(preservePeerIdentity: true)
            clearTransientPeerState()
        }
    }

    /// Local IP address list (only RFC1918 addresses usable as LAN endpoints are shown)
    var localIPAddresses: [String] {
        LANNetwork.displayablePrivateIPv4Addresses()
    }

    /// Detects a likely VPN / proxy virtual NIC environment
    var isLikelyOnVPN: Bool {
        LANNetwork.isLikelyVPNOrProxyPresent()
    }

    // MARK: - Lifecycle

    func start() {
        guard !isRunning else { return }
        guard localIdentityPrivateKey != nil else {
            loadIdentityAndStart()
            return
        }

        // Start discovery unless it is explicitly suspended (e.g. system sleep).
        isRunning = true
        isDiscoverySuspended = false
        isNetworkingSuspendedForInactivity = false
        isAdvertising = false
        isBrowsing = false
        if lifecyclePowerManagementEnabled {
            registerLifecycleObserversIfNeeded()
        } else {
            unregisterLifecycleObservers()
        }
        ensureNetworkingStack()
        applyDiscoveryState()
        if lifecyclePowerManagementEnabled {
            scheduleIdleSuspensionIfNeeded(reason: "service start")
        }

        log.info("MultipeerService started as '\(DeckUserDefaults.lanSharingDeviceName)'")
    }

    private func loadIdentityAndStart() {
        guard identityLoadTask == nil else { return }
        identityLoadTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                let result = await withCheckedContinuation { continuation in
                    DispatchQueue.global(qos: .utility).async {
                        continuation.resume(returning: Self.loadOrCreateIdentityKey())
                    }
                }
                guard !Task.isCancelled, self != nil else { return }
                switch result {
                case .loaded(let key):
                    self?.localIdentityPrivateKey = key
                    self?.identityLoadTask = nil
                    self?.start()
                    return
                case .temporarilyUnavailable:
                    // A temporary key would be pinned by other Macs under our persistent device ID.
                    // Keep discovery off until the actual identity can be read or saved.
                    try? await Task.sleep(for: .seconds(15))
                case .failed:
                    self?.identityLoadTask = nil
                    return
                }
            }
        }
    }

    func stop() {
        identityLoadTask?.cancel()
        identityLoadTask = nil
        wakeRecoveryTask?.cancel()
        wakeRecoveryTask = nil
        idleSuspensionTask?.cancel()
        idleSuspensionTask = nil
        refreshDiscoveryTask?.cancel()
        refreshDiscoveryTask = nil
        cancelAllPendingAutoReconnects()
        unregisterLifecycleObservers()

        // Cancel pending flows to avoid hanging continuations.
        rejectInvitation()
        cancelVerification()

        // Stop discovery & tear down networking.
        isDiscoverySuspended = true
        isNetworkingSuspendedForInactivity = false
        tearDownNetworkingStack(preservePeerIdentity: false)
        clearTransientPeerState()

        incomingResourceManifests.removeAll()
        for pending in pendingReceivedResources.values {
            try? LANFileArchiver.cleanupTempArtifact(at: pending.claimedURL)
        }
        pendingReceivedResources.removeAll()
        isRunning = false
        isAdvertising = false
        isBrowsing = false
        isDiscoverySuspended = false

        log.info("MultipeerService stopped")
    }

    func restart() {
        stop()
        // Restart after a short delay so resources are fully released
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard DeckUserDefaults.lanSharingEnabled else { return }
            self?.start()
        }
    }

    func ensureNetworkingStack() {
        guard let localIdentityPublicKeyRaw else { return }
        if peerID == nil {
            peerID = MCPeerID(displayName: DeckUserDefaults.lanSharingDeviceName)
        }

        guard let peerID else { return }

        if advertiser == nil {
            let advertiser = MCNearbyServiceAdvertiser(
                peer: peerID,
                discoveryInfo: makeDiscoveryInfo(publicKey: localIdentityPublicKeyRaw),
                serviceType: serviceType
            )
            advertiser.delegate = self
            self.advertiser = advertiser
        }

        if browser == nil {
            let browser = MCNearbyServiceBrowser(peer: peerID, serviceType: serviceType)
            browser.delegate = self
            self.browser = browser
        }
    }

    func ensureSession() -> MCSession? {
        if let session {
            return session
        }
        guard let peerID else { return nil }

        let session = MCSession(peer: peerID, securityIdentity: nil, encryptionPreference: .required)
        session.delegate = self
        self.session = session
        return session
    }

    func releaseSessionIfIdle() {
        guard connectedPeers.isEmpty,
              connectingPeers.isEmpty,
              pendingInvitation == nil,
              pendingVerification == nil,
              verificationContinuation == nil,
              !isWaitingForCode,
              waitingCodePeerID == nil else {
            return
        }

        session?.disconnect()
        session?.delegate = nil
        session = nil
    }

    #if DEBUG
    struct LifecycleDebugSnapshotForTests {
        let isRunning: Bool
        let isAdvertising: Bool
        let isBrowsing: Bool
        let lifecycleObserverCount: Int
        let advertiserID: ObjectIdentifier?
        let browserID: ObjectIdentifier?
        let sessionID: ObjectIdentifier?
    }

    func lifecycleDebugSnapshotForTests() -> LifecycleDebugSnapshotForTests {
        LifecycleDebugSnapshotForTests(
            isRunning: isRunning,
            isAdvertising: isAdvertising,
            isBrowsing: isBrowsing,
            lifecycleObserverCount: lifecycleObservers.count,
            advertiserID: advertiser.map(ObjectIdentifier.init),
            browserID: browser.map(ObjectIdentifier.init),
            sessionID: session.map(ObjectIdentifier.init)
        )
    }

    @discardableResult
    func ensureSessionForLifecycleTest() -> Bool {
        ensureSession() != nil
    }

    func releaseIdleSessionForLifecycleTest() {
        releaseSessionIfIdle()
    }

    func holdSessionForLifecycleTest() {
        let peerID = MCPeerID(displayName: "DeckLifecycleTest-\(UUID().uuidString)")
        connectingPeers.insert(peerID)
        _ = ensureSession()
    }

    func clearLifecycleTestHolds() {
        connectingPeers = Set(connectingPeers.filter { !$0.displayName.hasPrefix("DeckLifecycleTest-") })
    }
    #endif

    func tearDownNetworkingStack(preservePeerIdentity: Bool) {
        if isAdvertising {
            advertiser?.stopAdvertisingPeer()
        }
        if isBrowsing {
            browser?.stopBrowsingForPeers()
        }

        session?.disconnect()
        advertiser?.delegate = nil
        browser?.delegate = nil
        session?.delegate = nil
        advertiser = nil
        browser = nil
        session = nil
        isAdvertising = false
        isBrowsing = false

        if !preservePeerIdentity {
            peerID = nil
        }
    }

    func clearTransientPeerState() {
        globalSessionEpoch &+= 1
        peerSessionGenerations.removeAll()
        discoveredPeers.removeAll()
        connectedPeers.removeAll()
        refreshConnectedPeersMenuCache()
        peerMetadata.removeAll()
        connectingPeers.removeAll()
        rejectedPeersRetryAt.removeAll()
        peerSessionKeys.removeAll()
        replayTracker.clearAll()
        verifiedIdentityPublicKeys.removeAll()
        expectedPinnedIdentityKeys.removeAll()
        pendingIdentityChallenges.removeAll()
        seenInviteNonces.removeAll()
        pairingCommitCooldownUntil.removeAll()
    }

    func connectedPeersMenuSnapshot() -> [PeerDevice] {
        menuSnapshotLock.lock()
        defer { menuSnapshotLock.unlock() }
        return connectedPeersMenuCache
    }

    func refreshConnectedPeersMenuCache() {
        menuSnapshotLock.lock()
        connectedPeersMenuCache = connectedPeers
        menuSnapshotLock.unlock()
    }

    // MARK: - Tag & Resource Helpers

    func resourceManifestKey(peerID: MCPeerID, transferId: String) -> String {
        "\(peerID.displayName)|\(transferId)"
    }

    func currentAppVersionString() -> String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        let trimmed = version?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? "unknown" : trimmed
    }

    func cleanupStaleResourceManifests(olderThan seconds: TimeInterval = 600) {
        guard !incomingResourceManifests.isEmpty else { return }
        let cutoff = Date().addingTimeInterval(-seconds)
        incomingResourceManifests = incomingResourceManifests.filter { $0.value.receivedAt >= cutoff }
    }

    func cleanupStalePendingReceivedResources(olderThan seconds: TimeInterval = 600) {
        guard !pendingReceivedResources.isEmpty else { return }
        let cutoff = Date().addingTimeInterval(-seconds)
        let staleKeys = pendingReceivedResources.compactMap { key, pending in
            pending.receivedAt < cutoff ? key : nil
        }
        guard !staleKeys.isEmpty else { return }

        for key in staleKeys {
            if let pending = pendingReceivedResources.removeValue(forKey: key) {
                try? LANFileArchiver.cleanupTempArtifact(at: pending.claimedURL)
            }
        }
    }

    /// Ensure the tag exists locally and return its id.
    /// This mirrors DeckDataStore.receiveGroup’s tag-create logic but is safe to call from sharing services.
    func ensureTagExistsAndReturnId(name: String, colorHex: String) -> Int {
        // System + user tags. (User tags are stored in UserDefaults.)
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

        // Refresh the tab bar immediately, avoiding "a new tab arrived but the UI doesn't show it".
        DeckViewModel.shared.reloadTags()

        return newTag.id
    }
}
