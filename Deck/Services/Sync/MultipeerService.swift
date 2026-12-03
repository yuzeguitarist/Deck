// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
@preconcurrency import MultipeerConnectivity
import CryptoKit
#if os(macOS)
import AppKit
import CoreGraphics
#endif
import Darwin

// MARK: - Models

struct PeerDevice: Identifiable, Hashable {
    let id: MCPeerID
    var displayName: String { id.displayName }
    var isSecurityModeEnabled: Bool = false

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }

    static func == (lhs: PeerDevice, rhs: PeerDevice) -> Bool {
        lhs.id == rhs.id
    }
}

nonisolated struct TransferPayload: Codable, Sendable {
    let type: String           // pasteboardType
    let itemType: String       // ClipItemType
    let data: Data             // Actual data (may be encrypted)
    let searchText: String
    let isEncrypted: Bool

    // Optional metadata (backward-compatible).
    let contentLength: Int?
    let timestamp: Int64?
    let appName: String?
    let tagName: String?
    let tagColor: String?
}


nonisolated struct GroupItemPayload: Codable, Sendable {
    let type: String           // pasteboardType
    let itemType: String       // ClipItemType
    let data: Data
    let searchText: String
    let contentLength: Int
    let timestamp: Int64
    let appName: String
}

nonisolated struct GroupTransferPayload: Codable, Sendable {
    let groupName: String
    let groupColor: String     // Group color (hex)
    let items: [GroupItemPayload]
    let isEncrypted: Bool
}

// MARK: - TOTP Generator

final class TOTPGenerator {
    private let secret: Data
    private let period: TimeInterval = 20  // Valid for 20 seconds

    init() {
        self.secret = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
    }

    init(secret: Data) {
        self.secret = secret
    }

    var currentCode: String {
        let counter = UInt64(Date().timeIntervalSince1970 / period)
        return generateCode(counter: counter)
    }

    var secretBase64: String {
        secret.base64EncodedString()
    }

    func verify(_ code: String) -> Bool {
        let counter = UInt64(Date().timeIntervalSince1970 / period)
        // Allow ±1 time step to tolerate small clock skew between devices.
        if code == generateCode(counter: counter) { return true }
        if counter > 0, code == generateCode(counter: counter - 1) { return true }
        return code == generateCode(counter: counter + 1)
    }

    private func generateCode(counter: UInt64) -> String {
        var counter = counter.bigEndian
        let counterData = withUnsafeBytes(of: &counter) { Data($0) }
        let key = SymmetricKey(data: secret)
        let hmac = HMAC<SHA256>.authenticationCode(for: counterData, using: key)
        let hmacData = Data(hmac)

        // Dynamic truncation
        guard let lastByte = hmacData.last else { return "000000" }
        let offset = Int(lastByte & 0x0f)
        guard offset + 4 <= hmacData.count else { return "000000" }
        let truncated = hmacData.subdata(in: offset..<(offset + 4))
        let bytes = [UInt8](truncated)
        guard bytes.count == 4 else { return "000000" }
        var number = (UInt32(bytes[0]) << 24)
            | (UInt32(bytes[1]) << 16)
            | (UInt32(bytes[2]) << 8)
            | UInt32(bytes[3])
        number &= 0x7fffffff
        number %= 1_000_000

        return String(format: "%06d", number)
    }
}

// MARK: - Pending Invitation

struct PendingInvitation {
    let peerID: MCPeerID
    let peerName: String
    let handler: (Bool, MCSession?) -> Void
    let timestamp: Date
}

private struct PeerRuntimeMetadata: Sendable {
    var deviceId: String?
    var isSecurityModeEnabled: Bool
    var protocolVersion: Int?
    var minimumSupportedProtocolVersion: Int?
    var appVersion: String?
}

private struct PeerCompatibility: Sendable {
    let remoteProtocolVersion: Int
    let remoteMinimumSupportedProtocolVersion: Int
    let isCompatible: Bool
    let usesLegacyFallback: Bool
}

// MARK: - MultipeerService

@Observable
@MainActor
final class MultipeerService: NSObject {
    static let shared = MultipeerService()

    private let serviceType = "deck-share"
    private let currentProtocolVersion = 2
    private let minimumSupportedProtocolVersion = 1
    private var peerID: MCPeerID?
    /// Keep the Bonjour advertiser/browser lightweight while idle. `MCSession`
    /// owns the hot gcksession send/recv workers, so create it only when an
    /// actual invitation/connection/send path needs it.
    private var session: MCSession?
    private var advertiser: MCNearbyServiceAdvertiser?
    private var browser: MCNearbyServiceBrowser?
    private var peerMetadata: [MCPeerID: PeerRuntimeMetadata] = [:]

    private(set) var discoveredPeers: [PeerDevice] = []
    private(set) var connectedPeers: [PeerDevice] = []
    private(set) var rememberedPeers: [RememberedLANPeer] = []
    private(set) var isRunning = false
    @ObservationIgnored private let menuSnapshotLock = NSLock()
    @ObservationIgnored private var connectedPeersMenuCache: [PeerDevice] = []

    private(set) var connectingPeers: Set<MCPeerID> = []
    /// Next time a manual retry is allowed after a rejection/timeout.
    private(set) var rejectedPeersRetryAt: [MCPeerID: Date] = [:]
    private let rejectedRetryDelay: TimeInterval = 60.0

    /// Heavy payload encode/decode + crypto should never run on the main actor.
    private nonisolated let payloadQueue = DispatchQueue(label: "deck.multipeer.payload", qos: .utility)

    /// Prefer streaming resources for large payloads (MCSession.send is best-effort for small data).
    private let inlinePayloadThresholdBytes: Int = 1_048_576  // 1MB

    private struct IncomingResourceManifest: Sendable {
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

    private struct PendingReceivedResource: Sendable {
        let claimedURL: URL
        let receivedAt: Date
    }

    /// Keyed by "<peerDisplayName>|<transferId>" to avoid collisions.
    private var incomingResourceManifests: [String: IncomingResourceManifest] = [:]
    private var pendingReceivedResources: [String: PendingReceivedResource] = [:]


    // Discovery power management (sleep/wake)
    private var lifecycleObservers: [NSObjectProtocol] = []
    private var isDiscoverySuspended = false
    private var isNetworkingSuspendedForInactivity = false
    private var isAdvertising = false
    private var isBrowsing = false

    private var refreshDiscoveryTask: Task<Void, Never>?
    private var wakeRecoveryTask: Task<Void, Never>?
    private var idleSuspensionTask: Task<Void, Never>?
    private var pendingAutoReconnectTasks: [MCPeerID: Task<Void, Never>] = [:]

    /// V1 hotfix: avoid frequent Multipeer/Bonjour stop-start churn.
    /// Stability first; LAN sharing is opt-in, so we accept keeping discovery alive while enabled.
    private let lifecyclePowerManagementEnabled = false
    private let browsingPauseWhenConnectedEnabled = false

    private let wakeRecoveryDelayNanoseconds: UInt64 = 1_500_000_000
    private let autoReconnectDebounceNanoseconds: UInt64 = 1_000_000_000
    private let idleSuspensionCheckIntervalNanoseconds: UInt64 = 5_000_000_000
    private let idleSuspensionUserIdleThreshold: TimeInterval = 8.0
    private let minimumIdleSuspensionDelayNanoseconds: UInt64 = 1_000_000_000

    private(set) var pendingVerification: PeerDevice?
    private(set) var totpGenerator: TOTPGenerator?
    private(set) var isWaitingForCode = false
    private var activeVerificationPeerID: MCPeerID?
    private var waitingCodePeerID: MCPeerID?
    var currentTOTPCode: String? {
        guard isWaitingForCode, let generator = totpGenerator else { return nil }
        return generator.currentCode
    }
    private var verificationTimeoutTask: Task<Void, Never>?
    private let verificationTimeout: TimeInterval = 60  // 60-second timeout

    private(set) var pendingInvitation: PendingInvitation?
    private var invitationTimeoutTask: Task<Void, Never>?
    private let invitationTimeout: TimeInterval = 30  // 30-second timeout

    var onCodeRequired: ((String) -> Void)?  // Receiver: shows the TOTP code to the user
    var onTOTPInputRequired: ((PeerDevice) -> Void)?  // Sender: needs the user to enter the peer's TOTP
    var onDataReceived: ((ClipboardItem, PeerDevice) -> Void)?
    var onGroupReceived: ((String, String, [ClipboardItem], PeerDevice) -> Void)?  // (groupName, colorHex, items, peer)
    var onVerificationSuccess: (() -> Void)?
    var onVerificationFailed: (() -> Void)?
    var onInvitationReceived: ((PendingInvitation) -> Void)?  // Incoming connection invitation awaiting user confirmation

    // Shared key (established after TOTP verification)
    private var sharedKeys: [MCPeerID: SymmetricKey] = [:]

    // Continuation waiting for verification
    private var verificationContinuation: CheckedContinuation<Bool, Never>?

    private override init() {
        super.init()
        loadRememberedPeers()
    }

    /// Local IP address list (only RFC1918 addresses usable as LAN endpoints are shown)
    var localIPAddresses: [String] {
        IOSSyncLANNetwork.displayablePrivateIPv4Addresses()
    }

    /// Detects a likely VPN / proxy virtual NIC environment
    var isLikelyOnVPN: Bool {
        IOSSyncLANNetwork.isLikelyVPNOrProxyPresent()
    }

    // MARK: - Lifecycle

    func start() {
        guard !isRunning else { return }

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

    func stop() {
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
            self?.start()
        }
    }

    // MARK: - Discovery Power Management

    private func registerLifecycleObserversIfNeeded() {
        guard lifecycleObservers.isEmpty else { return }

        #if os(macOS)
        let center = NSWorkspace.shared.notificationCenter
        let appCenter = NotificationCenter.default
        lifecycleObservers.append(center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.suspendDiscoveryForSleep(reason: "system sleep")
            }
        })
        lifecycleObservers.append(center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.resumeDiscoveryAfterWake(reason: "system wake")
            }
        })
        lifecycleObservers.append(center.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.suspendDiscoveryForSleep(reason: "display sleep")
            }
        })
        lifecycleObservers.append(center.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.resumeDiscoveryAfterWake(reason: "display wake")
            }
        })
        lifecycleObservers.append(appCenter.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.resumeNetworkingFromInactivityIfNeeded(reason: "app became active", force: true)
            }
        })
        lifecycleObservers.append(appCenter.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.scheduleIdleSuspensionIfNeeded(reason: "app resigned active")
            }
        })
        lifecycleObservers.append(appCenter.addObserver(forName: NSWindow.didBecomeMainNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.resumeNetworkingFromInactivityIfNeeded(reason: "window became main", force: true)
            }
        })
        lifecycleObservers.append(appCenter.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.resumeNetworkingFromInactivityIfNeeded(reason: "window became key", force: true)
            }
        })
        lifecycleObservers.append(appCenter.addObserver(forName: NSWindow.didDeminiaturizeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.resumeNetworkingFromInactivityIfNeeded(reason: "window restored", force: true)
            }
        })
        lifecycleObservers.append(appCenter.addObserver(forName: NSWindow.didMiniaturizeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.scheduleIdleSuspensionIfNeeded(reason: "window miniaturized")
            }
        })
        lifecycleObservers.append(appCenter.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.scheduleIdleSuspensionIfNeeded(reason: "window closed")
            }
        })
        #endif
    }

    private func unregisterLifecycleObservers() {
        #if os(macOS)
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        let appCenter = NotificationCenter.default
        for token in lifecycleObservers {
            workspaceCenter.removeObserver(token)
            appCenter.removeObserver(token)
        }
        #endif
        lifecycleObservers.removeAll()
    }

    private func suspendDiscoveryForSleep(reason: String) {
        guard isRunning else { return }

        wakeRecoveryTask?.cancel()
        wakeRecoveryTask = nil
        idleSuspensionTask?.cancel()
        idleSuspensionTask = nil

        isDiscoverySuspended = true

        refreshDiscoveryTask?.cancel()
        refreshDiscoveryTask = nil
        cancelAllPendingAutoReconnects()

        applyDiscoveryState()
        log.debug("MultipeerService discovery suspended (\(reason))")
    }

    private func resumeDiscoveryAfterWake(reason: String) {
        guard isRunning else { return }

        wakeRecoveryTask?.cancel()
        wakeRecoveryTask = nil
        cancelAllPendingAutoReconnects()

        isDiscoverySuspended = true
        applyDiscoveryState()
        log.debug("MultipeerService discovery resume scheduled (\(reason))")

        wakeRecoveryTask = Task { @MainActor [weak self] in
            let delay = self?.wakeRecoveryDelayNanoseconds ?? 1_500_000_000
            try? await Task.sleep(nanoseconds: delay)
            guard !Task.isCancelled, let self, self.isRunning else { return }

            self.wakeRecoveryTask = nil
            self.isDiscoverySuspended = false
            if self.isNetworkingSuspendedForInactivity {
                self.scheduleIdleSuspensionIfNeeded(reason: reason)
                return
            }
            self.applyDiscoveryState()
            self.scheduleIdleSuspensionIfNeeded(reason: reason)
            await log.debug("MultipeerService discovery resumed (\(reason))")
        }
    }

    private func applyDiscoveryState() {
        guard isRunning else { return }

        if isDiscoverySuspended {
            if isAdvertising {
                advertiser?.stopAdvertisingPeer()
                isAdvertising = false
            }
            if isBrowsing {
                browser?.stopBrowsingForPeers()
                isBrowsing = false
            }
            return
        }

        // Advertising is cheap-ish and enables inbound invitations.
        if !isAdvertising, let advertiser {
            advertiser.startAdvertisingPeer()
            isAdvertising = true
        }

        // V1 hotfix: keep the browser alive while LAN sharing is enabled to avoid repeatedly
        // canceling/recreating the Bonjour browser across sleep/wake, idle, and peer state changes.
        let shouldKeepBrowsingActive = connectedPeers.isEmpty || !browsingPauseWhenConnectedEnabled
        if shouldKeepBrowsingActive {
            if !isBrowsing, let browser {
                browser.startBrowsingForPeers()
                isBrowsing = true
            }
        } else if isBrowsing {
            browser?.stopBrowsingForPeers()
            isBrowsing = false
        }
    }

    private func ensureNetworkingStack() {
        if peerID == nil {
            peerID = MCPeerID(displayName: DeckUserDefaults.lanSharingDeviceName)
        }

        guard let peerID else { return }

        if advertiser == nil {
            let advertiser = MCNearbyServiceAdvertiser(
                peer: peerID,
                discoveryInfo: makeDiscoveryInfo(),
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

    private func ensureSession() -> MCSession? {
        if let session {
            return session
        }
        guard let peerID else { return nil }

        let session = MCSession(peer: peerID, securityIdentity: nil, encryptionPreference: .required)
        session.delegate = self
        self.session = session
        return session
    }

    private func releaseSessionIfIdle() {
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

    private func tearDownNetworkingStack(preservePeerIdentity: Bool) {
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

    private func clearTransientPeerState() {
        discoveredPeers.removeAll()
        connectedPeers.removeAll()
        refreshConnectedPeersMenuCache()
        peerMetadata.removeAll()
        connectingPeers.removeAll()
        rejectedPeersRetryAt.removeAll()
        sharedKeys.removeAll()
    }

    func connectedPeersMenuSnapshot() -> [PeerDevice] {
        menuSnapshotLock.lock()
        defer { menuSnapshotLock.unlock() }
        return connectedPeersMenuCache
    }

    private func refreshConnectedPeersMenuCache() {
        menuSnapshotLock.lock()
        connectedPeersMenuCache = connectedPeers
        menuSnapshotLock.unlock()
    }

    #if os(macOS)
    private var shouldMonitorForIdleSuspension: Bool {
        guard isRunning, !isDiscoverySuspended, !isNetworkingSuspendedForInactivity else { return false }
        guard connectedPeers.isEmpty, connectingPeers.isEmpty else { return false }
        guard pendingInvitation == nil, pendingVerification == nil, !isWaitingForCode else { return false }
        return !NSApp.isActive && !hasVisibleInterface()
    }

    private var shouldSuspendNetworkingForInactivity: Bool {
        shouldMonitorForIdleSuspension && secondsSinceUserInteraction() >= idleSuspensionUserIdleThreshold
    }

    private func hasVisibleInterface() -> Bool {
        NSApp.windows.contains { window in
            window.isVisible && !window.isMiniaturized && window.alphaValue > 0.01
        }
    }

    private func secondsSinceUserInteraction() -> TimeInterval {
        let keyIdle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown)
        let mouseIdle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .leftMouseDown)
        return min(keyIdle, mouseIdle)
    }

    private func scheduleIdleSuspensionIfNeeded(reason: String) {
        idleSuspensionTask?.cancel()
        idleSuspensionTask = nil

        guard shouldMonitorForIdleSuspension else { return }

        if shouldSuspendNetworkingForInactivity {
            suspendNetworkingForInactivity(reason: reason)
            return
        }

        idleSuspensionTask = Task { @MainActor [weak self] in
            while let self, !Task.isCancelled {
                let delay = self.nextIdleSuspensionDelayNanoseconds()
                try? await Task.sleep(nanoseconds: delay)
                guard !Task.isCancelled else { return }

                if self.shouldSuspendNetworkingForInactivity {
                    self.suspendNetworkingForInactivity(reason: reason)
                    return
                }

                guard self.shouldMonitorForIdleSuspension else { return }
            }
        }
    }

    private func nextIdleSuspensionDelayNanoseconds() -> UInt64 {
        let idleSeconds = secondsSinceUserInteraction()
        let remaining = max(0, idleSuspensionUserIdleThreshold - idleSeconds)
        if remaining <= 0 {
            return minimumIdleSuspensionDelayNanoseconds
        }

        let remainingNs = UInt64(remaining * 1_000_000_000)
        return max(
            minimumIdleSuspensionDelayNanoseconds,
            min(idleSuspensionCheckIntervalNanoseconds, remainingNs)
        )
    }

    private func suspendNetworkingForInactivity(reason: String) {
        guard !isNetworkingSuspendedForInactivity else { return }

        idleSuspensionTask?.cancel()
        idleSuspensionTask = nil
        refreshDiscoveryTask?.cancel()
        refreshDiscoveryTask = nil
        wakeRecoveryTask?.cancel()
        wakeRecoveryTask = nil
        cancelAllPendingAutoReconnects()

        isNetworkingSuspendedForInactivity = true
        tearDownNetworkingStack(preservePeerIdentity: true)
        clearTransientPeerState()

        log.info("MultipeerService networking suspended (\(reason), idle/background)")
    }

    private func resumeNetworkingFromInactivityIfNeeded(reason: String, force: Bool = false) {
        idleSuspensionTask?.cancel()
        idleSuspensionTask = nil

        guard isRunning else { return }

        let shouldResumeNow = force || !shouldMonitorForIdleSuspension
        if isNetworkingSuspendedForInactivity, shouldResumeNow {
            ensureNetworkingStack()
            isNetworkingSuspendedForInactivity = false
            if !isDiscoverySuspended {
                applyDiscoveryState()
            }
            log.info("MultipeerService networking resumed (\(reason))")
        }

        scheduleIdleSuspensionIfNeeded(reason: reason)
    }
    #endif

    private func cancelPendingAutoReconnect(for peerID: MCPeerID) {
        pendingAutoReconnectTasks[peerID]?.cancel()
        pendingAutoReconnectTasks.removeValue(forKey: peerID)
    }

    private func cancelAllPendingAutoReconnects() {
        for task in pendingAutoReconnectTasks.values {
            task.cancel()
        }
        pendingAutoReconnectTasks.removeAll()
    }

    private func scheduleAutoReconnectIfNeeded(for device: PeerDevice, metadata: PeerRuntimeMetadata?) {
        let peerID = device.id

        guard shouldAutoReconnect(to: peerID, metadata: metadata),
              shouldInitiateAutoConnection(to: peerID, metadata: metadata) else {
            cancelPendingAutoReconnect(for: peerID)
            return
        }

        guard isRunning, !isDiscoverySuspended else {
            cancelPendingAutoReconnect(for: peerID)
            return
        }

        guard !connectedPeers.contains(where: { $0.id == peerID }) else {
            cancelPendingAutoReconnect(for: peerID)
            return
        }

        guard !connectingPeers.contains(peerID) else {
            cancelPendingAutoReconnect(for: peerID)
            log.debug("Skipping auto-reconnect to \(device.displayName): connection already in progress")
            return
        }

        if let retryAt = rejectedPeersRetryAt[peerID], retryAt > Date() {
            cancelPendingAutoReconnect(for: peerID)
            let remaining = Int(ceil(retryAt.timeIntervalSinceNow))
            log.debug("Skipping auto-reconnect to \(device.displayName): retry cooldown active (\(remaining)s remaining)")
            return
        }

        cancelPendingAutoReconnect(for: peerID)
        pendingAutoReconnectTasks[peerID] = Task { @MainActor [weak self] in
            let delay = self?.autoReconnectDebounceNanoseconds ?? 1_000_000_000
            try? await Task.sleep(nanoseconds: delay)
            guard !Task.isCancelled, let self, self.isRunning, !self.isDiscoverySuspended else { return }

            self.pendingAutoReconnectTasks.removeValue(forKey: peerID)

            guard self.discoveredPeers.contains(where: { $0.id == peerID }) else {
                await log.debug("Skipping auto-reconnect to \(device.displayName): peer is no longer discovered")
                return
            }

            guard !self.connectedPeers.contains(where: { $0.id == peerID }) else { return }
            guard !self.connectingPeers.contains(peerID) else { return }

            let latestMetadata = self.peerMetadata[peerID]
            guard self.shouldAutoReconnect(to: peerID, metadata: latestMetadata),
                  self.shouldInitiateAutoConnection(to: peerID, metadata: latestMetadata) else {
                return
            }

            if let retryAt = self.rejectedPeersRetryAt[peerID], retryAt > Date() {
                let remaining = Int(ceil(retryAt.timeIntervalSinceNow))
                await log.debug("Skipping auto-reconnect to \(device.displayName): retry cooldown active (\(remaining)s remaining)")
                return
            }

            let currentDevice = self.discoveredPeers.first(where: { $0.id == peerID }) ?? device
            await log.info("Auto-reconnecting remembered peer \(currentDevice.displayName)")
            self.connectToPeer(currentDevice)
        }
    }

    /// Refreshes device discovery (without dropping existing connections)
    func refreshDiscovery() {
        #if os(macOS)
        if lifecyclePowerManagementEnabled {
            resumeNetworkingFromInactivityIfNeeded(reason: "manual refresh", force: true)
        }
        #endif
        guard isRunning else { return }
        guard !isDiscoverySuspended else {
            log.debug("Skipping peer discovery refresh because discovery is suspended")
            return
        }

        log.info("Refreshing peer discovery (soft refresh, preserving browser/session)")

        refreshDiscoveryTask?.cancel()
        refreshDiscoveryTask = nil
        cancelAllPendingAutoReconnects()

        // V1 hotfix: only clear transient UI state. Do not cancel/recreate the underlying
        // Bonjour browser here; keep the same MCNearbyServiceBrowser instance alive.
        discoveredPeers.removeAll { peer in
            !connectedPeers.contains(where: { $0.id == peer.id })
        }

        if !isBrowsing, let browser {
            browser.startBrowsingForPeers()
            isBrowsing = true
        }
    }

    /// Manually starts a connection to a discovered device.
    /// Called when the user clicks a device in Settings.
    func connectToPeer(_ peer: PeerDevice) {
        #if os(macOS)
        if lifecyclePowerManagementEnabled {
            resumeNetworkingFromInactivityIfNeeded(reason: "manual connect", force: true)
        }
        #endif
        guard isRunning, let browser = browser else { return }
        guard !isDiscoverySuspended else {
            log.debug("Skipping connection to \(peer.displayName): discovery is suspended")
            return
        }

        guard !connectedPeers.contains(where: { $0.id == peer.id }) else {
            log.debug("Already connected to \(peer.displayName)")
            return
        }
        guard !connectingPeers.contains(peer.id) else {
            log.debug("Already connecting to \(peer.displayName)")
            return
        }
        if let retryAt = rejectedPeersRetryAt[peer.id], retryAt > Date() {
            let remaining = Int(ceil(retryAt.timeIntervalSinceNow))
            log.debug("Retry cooldown active for \(peer.displayName), \(remaining)s remaining")
            return
        }

        log.info("Initiating connection to \(peer.displayName)")

        cancelPendingAutoReconnect(for: peer.id)
        rejectedPeersRetryAt.removeValue(forKey: peer.id)
        connectingPeers.insert(peer.id)

        guard let session = ensureSession() else {
            connectingPeers.remove(peer.id)
            return
        }
        browser.invitePeer(peer.id, to: session, withContext: makeInvitationContext(), timeout: 30)
    }

    /// Manually retries connecting to a specific device
    func retryConnection(to peer: PeerDevice) {
        #if os(macOS)
        if lifecyclePowerManagementEnabled {
            resumeNetworkingFromInactivityIfNeeded(reason: "manual retry", force: true)
        }
        #endif
        guard isRunning, let browser = browser else { return }
        guard !isDiscoverySuspended else {
            log.debug("Skipping retry to \(peer.displayName): discovery is suspended")
            return
        }
        guard !connectingPeers.contains(peer.id) else {
            log.debug("Already connecting to \(peer.displayName)")
            return
        }
        if let retryAt = rejectedPeersRetryAt[peer.id], retryAt > Date() {
            let remaining = Int(ceil(retryAt.timeIntervalSinceNow))
            log.debug("Retry cooldown active for \(peer.displayName), \(remaining)s remaining")
            return
        }

        log.info("Retrying connection to \(peer.displayName)")

        cancelPendingAutoReconnect(for: peer.id)
        rejectedPeersRetryAt.removeValue(forKey: peer.id)
        connectingPeers.insert(peer.id)

        guard let session = ensureSession() else {
            connectingPeers.remove(peer.id)
            return
        }
        browser.invitePeer(peer.id, to: session, withContext: makeInvitationContext(), timeout: 30)
    }

    // MARK: - Tag & Resource Helpers

    private func resourceManifestKey(peerID: MCPeerID, transferId: String) -> String {
        "\(peerID.displayName)|\(transferId)"
    }

    private func currentAppVersionString() -> String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        let trimmed = version?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? "unknown" : trimmed
    }

    private func normalizedMetadataValue(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func parseProtocolNumber(_ value: String?) -> Int? {
        guard let normalized = normalizedMetadataValue(value),
              let number = Int(normalized),
              number > 0 else {
            return nil
        }
        return number
    }

    private func parsePeerMetadata(from values: [String: String]?) -> PeerRuntimeMetadata? {
        guard let values else { return nil }

        let rawSecurityMode = (values["securityMode"] ?? values["sm"] ?? "").lowercased()
        let securityModeEnabled = rawSecurityMode == "1" || rawSecurityMode == "true"

        return PeerRuntimeMetadata(
            deviceId: normalizedMetadataValue(values["deviceId"] ?? values["did"]),
            isSecurityModeEnabled: securityModeEnabled,
            protocolVersion: parseProtocolNumber(values["protocolVersion"] ?? values["pv"]),
            minimumSupportedProtocolVersion: parseProtocolNumber(values["minimumSupportedProtocolVersion"] ?? values["mpv"]),
            appVersion: normalizedMetadataValue(values["appVersion"] ?? values["av"])
        )
    }

    private func parsePeerMetadata(from context: Data?) -> PeerRuntimeMetadata? {
        guard let context,
              let payload = try? JSONDecoder().decode([String: String].self, from: context) else {
            return nil
        }
        return parsePeerMetadata(from: payload)
    }

    private func mergedMetadata(_ current: PeerRuntimeMetadata?, with incoming: PeerRuntimeMetadata?) -> PeerRuntimeMetadata? {
        guard let incoming else { return current }
        guard let current else { return incoming }

        return PeerRuntimeMetadata(
            deviceId: normalizedMetadataValue(incoming.deviceId) ?? normalizedMetadataValue(current.deviceId),
            isSecurityModeEnabled: incoming.isSecurityModeEnabled || current.isSecurityModeEnabled,
            protocolVersion: incoming.protocolVersion ?? current.protocolVersion,
            minimumSupportedProtocolVersion: incoming.minimumSupportedProtocolVersion ?? current.minimumSupportedProtocolVersion,
            appVersion: incoming.appVersion ?? current.appVersion
        )
    }

    private func makeDiscoveryInfo() -> [String: String] {
        [
            "securityMode": DeckUserDefaults.securityModeEnabled ? "1" : "0",
            "sm": DeckUserDefaults.securityModeEnabled ? "1" : "0",
            "did": DeckUserDefaults.lanSharingDeviceIdentifier,
            "pv": "\(currentProtocolVersion)",
            "mpv": "\(minimumSupportedProtocolVersion)",
            "av": currentAppVersionString()
        ]
    }

    private func makeInvitationContext() -> Data? {
        let payload = [
            "securityMode": DeckUserDefaults.securityModeEnabled ? "1" : "0",
            "sm": DeckUserDefaults.securityModeEnabled ? "1" : "0",
            "did": DeckUserDefaults.lanSharingDeviceIdentifier,
            "pv": "\(currentProtocolVersion)",
            "mpv": "\(minimumSupportedProtocolVersion)",
            "av": currentAppVersionString()
        ]
        return try? JSONEncoder().encode(payload)
    }

    private func compatibility(for metadata: PeerRuntimeMetadata?) -> PeerCompatibility {
        let remoteProtocolVersion = metadata?.protocolVersion ?? minimumSupportedProtocolVersion
        let remoteMinimumSupportedProtocolVersion = metadata?.minimumSupportedProtocolVersion ?? minimumSupportedProtocolVersion
        let isCompatible = remoteMinimumSupportedProtocolVersion <= currentProtocolVersion
            && remoteProtocolVersion >= minimumSupportedProtocolVersion

        return PeerCompatibility(
            remoteProtocolVersion: remoteProtocolVersion,
            remoteMinimumSupportedProtocolVersion: remoteMinimumSupportedProtocolVersion,
            isCompatible: isCompatible,
            usesLegacyFallback: metadata?.protocolVersion == nil || metadata?.deviceId == nil
        )
    }

    private func rememberedPeerIndex(for peerID: MCPeerID, metadata: PeerRuntimeMetadata?) -> Int? {
        if let deviceId = normalizedMetadataValue(metadata?.deviceId),
           let exactMatch = rememberedPeers.firstIndex(where: { $0.id == deviceId || normalizedMetadataValue($0.deviceId) == deviceId }) {
            return exactMatch
        }

        let legacyDisplayName = peerID.displayName
        return rememberedPeers.firstIndex { record in
            let candidate = record.legacyDisplayName ?? record.displayName
            if normalizedMetadataValue(metadata?.deviceId) != nil {
                return normalizedMetadataValue(record.deviceId) == nil && candidate == legacyDisplayName
            }
            return candidate == legacyDisplayName
        }
    }

    private func rememberedPeer(for peerID: MCPeerID, metadata: PeerRuntimeMetadata?) -> RememberedLANPeer? {
        guard let index = rememberedPeerIndex(for: peerID, metadata: metadata) else { return nil }
        return rememberedPeers[index]
    }

    private func rememberedPeerNames(_ record: RememberedLANPeer) -> Set<String> {
        Set([record.legacyDisplayName, record.displayName]
            .compactMap { normalizedMetadataValue($0) })
    }

    private func rememberedRecordsReferToSamePeer(_ lhs: RememberedLANPeer, _ rhs: RememberedLANPeer) -> Bool {
        let lhsDeviceId = normalizedMetadataValue(lhs.deviceId) ?? (lhs.id.hasPrefix("legacy:") ? nil : normalizedMetadataValue(lhs.id))
        let rhsDeviceId = normalizedMetadataValue(rhs.deviceId) ?? (rhs.id.hasPrefix("legacy:") ? nil : normalizedMetadataValue(rhs.id))

        if let lhsDeviceId, let rhsDeviceId, lhsDeviceId == rhsDeviceId {
            return true
        }
        if let lhsDeviceId, normalizedMetadataValue(rhs.id) == lhsDeviceId {
            return true
        }
        if let rhsDeviceId, normalizedMetadataValue(lhs.id) == rhsDeviceId {
            return true
        }

        let lhsNames = rememberedPeerNames(lhs)
        let rhsNames = rememberedPeerNames(rhs)
        if !lhsNames.isDisjoint(with: rhsNames), (lhsDeviceId == nil || rhsDeviceId == nil) {
            return true
        }

        return lhs.id == rhs.id
    }

    private func maxDate(_ lhs: Date?, _ rhs: Date?) -> Date? {
        switch (lhs, rhs) {
        case (.some(let l), .some(let r)):
            return max(l, r)
        case (.some(let l), .none):
            return l
        case (.none, .some(let r)):
            return r
        case (.none, .none):
            return nil
        }
    }

    private func mergeRememberedPeerRecords(_ newer: RememberedLANPeer, _ older: RememberedLANPeer) -> RememberedLANPeer {
        let mergedDeviceId = normalizedMetadataValue(newer.deviceId)
            ?? (newer.id.hasPrefix("legacy:") ? nil : normalizedMetadataValue(newer.id))
            ?? normalizedMetadataValue(older.deviceId)
            ?? (older.id.hasPrefix("legacy:") ? nil : normalizedMetadataValue(older.id))
        let mergedId = mergedDeviceId ?? newer.id
        let mergedDisplayName = normalizedMetadataValue(newer.displayName) ?? normalizedMetadataValue(older.displayName) ?? newer.displayName

        return RememberedLANPeer(
            id: mergedId,
            deviceId: mergedDeviceId,
            legacyDisplayName: newer.legacyDisplayName ?? older.legacyDisplayName,
            displayName: mergedDisplayName,
            isSecurityModeEnabled: newer.isSecurityModeEnabled || older.isSecurityModeEnabled,
            isTrusted: newer.isTrusted || older.isTrusted,
            lastSeenAt: maxDate(newer.lastSeenAt, older.lastSeenAt),
            lastConnectedAt: maxDate(newer.lastConnectedAt, older.lastConnectedAt),
            protocolVersion: newer.protocolVersion ?? older.protocolVersion,
            minimumSupportedProtocolVersion: newer.minimumSupportedProtocolVersion ?? older.minimumSupportedProtocolVersion,
            appVersion: newer.appVersion ?? older.appVersion,
            updatedAt: max(newer.updatedAt, older.updatedAt)
        )
    }

    private func deduplicatedRememberedPeers(_ peers: [RememberedLANPeer]) -> [RememberedLANPeer] {
        var result: [RememberedLANPeer] = []
        let sorted = peers.sorted { $0.updatedAt > $1.updatedAt }

        for record in sorted {
            if let index = result.firstIndex(where: { rememberedRecordsReferToSamePeer($0, record) }) {
                result[index] = mergeRememberedPeerRecords(result[index], record)
            } else {
                result.append(record)
            }
        }

        return result.sorted { $0.updatedAt > $1.updatedAt }
    }

    private func loadRememberedPeers() {
        let saved = DeckUserDefaults.lanSharingRememberedPeers
        let deduplicated = deduplicatedRememberedPeers(saved)
        rememberedPeers = deduplicated

        if deduplicated != saved.sorted(by: { $0.updatedAt > $1.updatedAt }) {
            DeckUserDefaults.lanSharingRememberedPeers = deduplicated
            log.warn("LAN sharing: Normalized duplicate remembered peer records")
        }
    }

    private func persistRememberedPeers() {
        rememberedPeers = deduplicatedRememberedPeers(rememberedPeers)
        rememberedPeers.sort { $0.updatedAt > $1.updatedAt }
        DeckUserDefaults.lanSharingRememberedPeers = rememberedPeers
    }

    private func rememberTrustedPeer(_ peerID: MCPeerID) {
        let metadata = peerMetadata[peerID]
        let now = Date()
        let resolvedSecurityMode = metadata?.isSecurityModeEnabled
            ?? connectedPeers.first(where: { $0.id == peerID })?.isSecurityModeEnabled
            ?? discoveredPeers.first(where: { $0.id == peerID })?.isSecurityModeEnabled
            ?? false

        let fallbackId = "legacy:\(peerID.displayName)"
        let targetId = normalizedMetadataValue(metadata?.deviceId) ?? fallbackId
        let existingIndex = rememberedPeerIndex(for: peerID, metadata: metadata)

        var record = existingIndex.map { rememberedPeers[$0] } ?? RememberedLANPeer(
            id: targetId,
            deviceId: normalizedMetadataValue(metadata?.deviceId),
            legacyDisplayName: peerID.displayName,
            displayName: peerID.displayName,
            isSecurityModeEnabled: resolvedSecurityMode,
            isTrusted: true,
            lastSeenAt: now,
            lastConnectedAt: now,
            protocolVersion: metadata?.protocolVersion,
            minimumSupportedProtocolVersion: metadata?.minimumSupportedProtocolVersion,
            appVersion: metadata?.appVersion,
            updatedAt: now
        )

        record = RememberedLANPeer(
            id: targetId,
            deviceId: normalizedMetadataValue(metadata?.deviceId) ?? record.deviceId,
            legacyDisplayName: record.legacyDisplayName ?? peerID.displayName,
            displayName: peerID.displayName,
            isSecurityModeEnabled: metadata?.isSecurityModeEnabled ?? resolvedSecurityMode,
            isTrusted: true,
            lastSeenAt: now,
            lastConnectedAt: now,
            protocolVersion: metadata?.protocolVersion ?? record.protocolVersion,
            minimumSupportedProtocolVersion: metadata?.minimumSupportedProtocolVersion ?? record.minimumSupportedProtocolVersion,
            appVersion: metadata?.appVersion ?? record.appVersion,
            updatedAt: now
        )

        if let existingIndex {
            rememberedPeers[existingIndex] = record
        } else {
            rememberedPeers.append(record)
        }

        persistRememberedPeers()
    }

    private func shouldAutoReconnect(to peerID: MCPeerID, metadata: PeerRuntimeMetadata?) -> Bool {
        guard let rememberedPeer = rememberedPeer(for: peerID, metadata: metadata),
              rememberedPeer.isTrusted else {
            return false
        }
        return compatibility(for: metadata).isCompatible
    }

    private func shouldInitiateAutoConnection(to peerID: MCPeerID, metadata: PeerRuntimeMetadata?) -> Bool {
        if let remoteDeviceId = normalizedMetadataValue(metadata?.deviceId) {
            return DeckUserDefaults.lanSharingDeviceIdentifier < remoteDeviceId
        }

        let localDisplayName = self.peerID?.displayName ?? DeckUserDefaults.lanSharingDeviceName
        return localDisplayName < peerID.displayName
    }

    func forgetRememberedPeer(_ peer: RememberedLANPeer) {
        rememberedPeers.removeAll { rememberedRecordsReferToSamePeer($0, peer) }
        persistRememberedPeers()
    }

    private func cleanupStaleResourceManifests(olderThan seconds: TimeInterval = 600) {
        guard !incomingResourceManifests.isEmpty else { return }
        let cutoff = Date().addingTimeInterval(-seconds)
        incomingResourceManifests = incomingResourceManifests.filter { $0.value.receivedAt >= cutoff }
    }

    private func cleanupStalePendingReceivedResources(olderThan seconds: TimeInterval = 600) {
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
    private func ensureTagExistsAndReturnId(name: String, colorHex: String) -> Int {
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

    private func exportTagMetadata(for item: ClipboardItem, overrideTag: DeckTag?) -> (name: String, colorHex: String)? {
        if let overrideTag {
            return (overrideTag.name, overrideTag.colorHex)
        }
        let allTags = DeckTag.systemTags + DeckUserDefaults.userTags
        guard let tag = allTags.first(where: { $0.id == item.tagId }) else { return nil }
        return (tag.name, tag.colorHex)
    }


    // MARK: - Sending

    func sendItem(_ item: ClipboardItem, to peer: PeerDevice) async -> Bool {
        await sendItemInternal(item, to: peer, tagOverride: nil)
    }

    private func sendItemInternal(_ item: ClipboardItem, to peer: PeerDevice, tagOverride: DeckTag?) async -> Bool {
        guard let session = ensureSession() else { return false }

        let needsVerification = DeckUserDefaults.securityModeEnabled || peer.isSecurityModeEnabled

        if needsVerification && sharedKeys[peer.id] == nil {
            // A secure connection must be established first
            let success = await establishSecureConnection(with: peer)
            guard success else {
                await log.error("Failed to establish secure connection with \(peer.displayName)")
                return false
            }
        }

        // Snapshot values on the main actor. Heavy IO + crypto happens on payloadQueue.
        let sharedKey = sharedKeys[peer.id]
        let peerName = peer.displayName
        let targetPeerID = UncheckedSendable(peer.id)
        let tagMeta = exportTagMetadata(for: item, overrideTag: tagOverride)
        let pasteboardTypeRaw = item.pasteboardType.rawValue
        let itemTypeRaw = item.itemType.rawValue
        let isFileURLPayload = item.pasteboardType == .fileURL
        let dataSnapshot = isFileURLPayload ? Data() : (item.resolvedData() ?? item.data)
        let searchText = item.searchText
        let contentLength = item.contentLength
        let timestamp = item.timestamp
        let appName = item.appName
        let inlineThreshold = inlinePayloadThresholdBytes

        // Pre-resolve file paths on main actor (for file URL payloads).
        let filePaths: [String] = isFileURLPayload ? (item.filePaths ?? []) : []

        return await Self.sendItemPayloadAsync(
            session: session,
            payloadQueue: payloadQueue,
            sharedKey: sharedKey,
            peerName: peerName,
            targetPeerID: targetPeerID,
            tagMeta: tagMeta,
            pasteboardTypeRaw: pasteboardTypeRaw,
            itemTypeRaw: itemTypeRaw,
            dataSnapshot: dataSnapshot,
            searchText: searchText,
            contentLength: contentLength,
            timestamp: timestamp,
            appName: appName,
            inlineThreshold: inlineThreshold,
            filePaths: filePaths
        )
    }

    func sendGroup(_ tag: DeckTag, items: [ClipboardItem], to peer: PeerDevice) async -> Bool {
        guard let session = ensureSession() else { return false }

        let needsVerification = DeckUserDefaults.securityModeEnabled || peer.isSecurityModeEnabled

        if needsVerification && sharedKeys[peer.id] == nil {
            let success = await establishSecureConnection(with: peer)
            guard success else {
                await log.error("Failed to establish secure connection with \(peer.displayName)")
                return false
            }
        }

        // If the group contains large files / file URLs, fall back to "send one by one + always include tag metadata".
        // This reuses the sendResource path and is more robust (especially for app bundles, large images, installers, etc.).
        let inlineThreshold = inlinePayloadThresholdBytes
        let requiresResource = items.contains { item in
            if item.pasteboardType == .fileURL { return true }
            if item.contentLength > inlineThreshold { return true }
            return false
        }

        if requiresResource {
            await log.info("Group contains large items; sending individually with tag '\(tag.name)' to \(peer.displayName)")
            for item in items {
                let ok = await sendItemInternal(item, to: peer, tagOverride: tag)
                if !ok { return false }
            }
            return true
        }

        // Fast path: all items are small enough -> send as a single grouped payload.
        // Snapshot key on the main actor. Encoding/encryption happens on payloadQueue.
        let sharedKey = sharedKeys[peer.id]
        let peerName = peer.displayName
        let targetPeerID = UncheckedSendable(peer.id)
        let groupName = tag.name
        let groupColor = tag.colorHex
        let itemCount = items.count
        let itemPayloadSnapshots: [GroupItemPayload] = items.map { item in
            GroupItemPayload(
                type: item.pasteboardType.rawValue,
                itemType: item.itemType.rawValue,
                data: item.resolvedData() ?? item.data,
                searchText: item.searchText,
                contentLength: item.contentLength,
                timestamp: item.timestamp,
                appName: item.appName
            )
        }

        return await Self.sendGroupPayloadAsync(
            session: session,
            payloadQueue: payloadQueue,
            sharedKey: sharedKey,
            peerName: peerName,
            targetPeerID: targetPeerID,
            groupName: groupName,
            groupColor: groupColor,
            itemCount: itemCount,
            itemPayloadSnapshots: itemPayloadSnapshots
        )
    }

    private nonisolated static func sendItemPayloadAsync(
        session: MCSession,
        payloadQueue: DispatchQueue,
        sharedKey: SymmetricKey?,
        peerName: String,
        targetPeerID: UncheckedSendable<MCPeerID>,
        tagMeta: (name: String, colorHex: String)?,
        pasteboardTypeRaw: String,
        itemTypeRaw: String,
        dataSnapshot: Data,
        searchText: String,
        contentLength: Int,
        timestamp: Int64,
        appName: String,
        inlineThreshold: Int,
        filePaths: [String]
    ) async -> Bool {
        await withCheckedContinuation { continuation in
            let sessionBox = UncheckedSendable(session)
            payloadQueue.async {
                do {
                    // 1) File URLs -> always transfer as a resource zip archive (reliable for folders/app bundles/large files).
                    if pasteboardTypeRaw == PasteboardType.fileURL.rawValue {
                        guard !filePaths.isEmpty else {
                            log.warn("Multipeer: No file paths to send to \(peerName)")
                            continuation.resume(returning: false)
                            return
                        }

                        let transferId = UUID().uuidString
                        let archiveURL = try LANFileArchiver.createArchive(fromPaths: filePaths, transferId: transferId)

                        var manifest: [String: String] = [
                            "type": "resource_manifest",
                            "transferId": transferId,
                            "role": "archive",
                            "pasteboardType": pasteboardTypeRaw,
                            "itemType": itemTypeRaw,
                            "searchText": searchText,
                            "contentLength": "\(contentLength)",
                            "timestamp": "\(timestamp)",
                            "appName": appName,
                            "isEncrypted": "0"
                        ]
                        if let tagMeta {
                            manifest["tagName"] = tagMeta.name
                            manifest["tagColor"] = tagMeta.colorHex
                        }

                        let manifestData = try JSONEncoder().encode(manifest)
                        do {
                            try sessionBox.value.send(manifestData, toPeers: [targetPeerID.value], with: .reliable)
                        } catch {
                            try? LANFileArchiver.cleanupTempArtifact(at: archiveURL)
                            throw error
                        }

                        guard sessionBox.value.sendResource(at: archiveURL, withName: transferId, toPeer: targetPeerID.value, withCompletionHandler: { error in
                            try? LANFileArchiver.cleanupTempArtifact(at: archiveURL)

                            if let error = error {
                                log.error("Multipeer: sendResource(archive) failed: \(error)")
                                continuation.resume(returning: false)
                                return
                            }
                            log.info("Sent file archive to \(peerName)")
                            continuation.resume(returning: true)
                        }) != nil else {
                            try? LANFileArchiver.cleanupTempArtifact(at: archiveURL)
                            log.error("Multipeer: sendResource returned nil (archive)")
                            continuation.resume(returning: false)
                            return
                        }
                        return
                    }

                    // 2) Non-file payloads -> inline for small payloads, resource file for large payloads.
                    var dataToSend = dataSnapshot
                    var isEncrypted = false

                    // If we already established a shared key, keep existing behavior: encrypt the payload bytes.
                    if let sharedKey {
                        if let encrypted = Self.encryptWithSharedKey(dataToSend, key: sharedKey) {
                            dataToSend = encrypted
                            isEncrypted = true
                        }
                    }

                    // Large payloads: avoid MCSession.send (best-effort). Use sendResource instead.
                    if dataToSend.count > inlineThreshold {
                        let transferId = UUID().uuidString
                        let resourceURL = try LANFileArchiver.writeTempFile(dataToSend, transferId: transferId)

                        var manifest: [String: String] = [
                            "type": "resource_manifest",
                            "transferId": transferId,
                            "role": "data",
                            "pasteboardType": pasteboardTypeRaw,
                            "itemType": itemTypeRaw,
                            "searchText": searchText,
                            "contentLength": "\(contentLength)",
                            "timestamp": "\(timestamp)",
                            "appName": appName,
                            "isEncrypted": isEncrypted ? "1" : "0"
                        ]
                        if let tagMeta {
                            manifest["tagName"] = tagMeta.name
                            manifest["tagColor"] = tagMeta.colorHex
                        }

                        let manifestData = try JSONEncoder().encode(manifest)
                        do {
                            try sessionBox.value.send(manifestData, toPeers: [targetPeerID.value], with: .reliable)
                        } catch {
                            try? LANFileArchiver.cleanupTempArtifact(at: resourceURL)
                            throw error
                        }

                        guard sessionBox.value.sendResource(at: resourceURL, withName: transferId, toPeer: targetPeerID.value, withCompletionHandler: { error in
                            try? LANFileArchiver.cleanupTempArtifact(at: resourceURL)

                            if let error = error {
                                log.error("Multipeer: sendResource(data) failed: \(error)")
                                continuation.resume(returning: false)
                                return
                            }
                            log.info("Sent large payload resource to \(peerName)")
                            continuation.resume(returning: true)
                        }) != nil else {
                            try? LANFileArchiver.cleanupTempArtifact(at: resourceURL)
                            log.error("Multipeer: sendResource returned nil (data)")
                            continuation.resume(returning: false)
                            return
                        }
                        return
                    }

                    // 3) Small payload -> inline JSON transfer.
                    let payload = TransferPayload(
                        type: pasteboardTypeRaw,
                        itemType: itemTypeRaw,
                        data: dataToSend,
                        searchText: searchText,
                        isEncrypted: isEncrypted,
                        contentLength: contentLength,
                        timestamp: timestamp,
                        appName: appName,
                        tagName: tagMeta?.name,
                        tagColor: tagMeta?.colorHex
                    )

                    let encoded = try JSONEncoder().encode(payload)
                    try sessionBox.value.send(encoded, toPeers: [targetPeerID.value], with: .reliable)
                    log.info("Sent item to \(peerName)")
                    continuation.resume(returning: true)
                } catch {
                    log.error("Failed to send item: \(error)")
                    continuation.resume(returning: false)
                }
            }
        }
    }

    private nonisolated static func sendGroupPayloadAsync(
        session: MCSession,
        payloadQueue: DispatchQueue,
        sharedKey: SymmetricKey?,
        peerName: String,
        targetPeerID: UncheckedSendable<MCPeerID>,
        groupName: String,
        groupColor: String,
        itemCount: Int,
        itemPayloadSnapshots: [GroupItemPayload]
    ) async -> Bool {
        await withCheckedContinuation { continuation in
            let sessionBox = UncheckedSendable(session)
            payloadQueue.async {
                var isEncrypted = false
                var itemPayloads: [GroupItemPayload] = []
                itemPayloads.reserveCapacity(itemPayloadSnapshots.count)

                for item in itemPayloadSnapshots {
                    var itemData = item.data

                    if let sharedKey {
                        guard let encrypted = Self.encryptWithSharedKey(itemData, key: sharedKey) else {
                            log.error("Failed to encrypt one item in group '\(groupName)' for \(peerName)")
                            continuation.resume(returning: false)
                            return
                        }
                        itemData = encrypted
                        isEncrypted = true
                    }

                    let itemPayload = GroupItemPayload(
                        type: item.type,
                        itemType: item.itemType,
                        data: itemData,
                        searchText: item.searchText,
                        contentLength: item.contentLength,
                        timestamp: item.timestamp,
                        appName: item.appName
                    )
                    itemPayloads.append(itemPayload)
                }

                let groupPayload = GroupTransferPayload(
                    groupName: groupName,
                    groupColor: groupColor,
                    items: itemPayloads,
                    isEncrypted: isEncrypted
                )

                do {
                    let encoded = try JSONEncoder().encode(groupPayload)
                    try sessionBox.value.send(encoded, toPeers: [targetPeerID.value], with: .reliable)
                    log.info("Sent group '\(groupName)' with \(itemCount) items to \(peerName)")
                    continuation.resume(returning: true)
                } catch {
                    log.error("Failed to send group: \(error)")
                    continuation.resume(returning: false)
                }
            }
        }
    }

    // MARK: - TOTP Verification Flow

    private func establishSecureConnection(with peer: PeerDevice) async -> Bool {
        // As sender, we must wait for the receiver's TOTP:
        // 1. Send the connection request
        // 2. Receiver generates and shows a TOTP
        // 3. Sender enters the TOTP
        // 4. After verification, a shared key is established

        if verificationContinuation != nil || activeVerificationPeerID != nil || pendingVerification != nil || isWaitingForCode || waitingCodePeerID != nil || totpGenerator != nil {
            await log.warn("Verification already in progress, rejecting new request for \(peer.displayName)")
            return false
        }

        return await withCheckedContinuation { continuation in
            self.verificationContinuation = continuation
            self.activeVerificationPeerID = peer.id

            let request = ["type": "verify_request"]
            guard let data = try? JSONEncoder().encode(request) else {
                self.verificationContinuation = nil
                self.activeVerificationPeerID = nil
                continuation.resume(returning: false)
                return
            }

            guard let session = session else {
                self.verificationContinuation = nil
                self.activeVerificationPeerID = nil
                continuation.resume(returning: false)
                return
            }

            do {
                try session.send(data, toPeers: [peer.id], with: .reliable)
                pendingVerification = peer

                setupVerificationTimeout()

                // Show the TOTP input UI so the user can enter the code displayed on the peer
                onTOTPInputRequired?(peer)
            } catch {
                self.verificationContinuation = nil
                self.activeVerificationPeerID = nil
                continuation.resume(returning: false)
            }
        }
    }

    func submitVerificationCode(_ code: String) {
        guard let peer = pendingVerification else { return }

        let verify = ["type": "verify_code", "code": code]
        guard let verifyData = try? JSONEncoder().encode(verify) else {
            verificationTimeoutTask?.cancel()
            verificationTimeoutTask = nil
            pendingVerification = nil
            activeVerificationPeerID = nil
            verificationContinuation?.resume(returning: false)
            verificationContinuation = nil
            return
        }

        guard let session = session else {
            verificationTimeoutTask?.cancel()
            verificationTimeoutTask = nil
            pendingVerification = nil
            activeVerificationPeerID = nil
            verificationContinuation?.resume(returning: false)
            verificationContinuation = nil
            return
        }

        do {
            try session.send(verifyData, toPeers: [peer.id], with: .reliable)
            // The result is returned via the delegate
        } catch {
            verificationTimeoutTask?.cancel()
            verificationTimeoutTask = nil
            pendingVerification = nil
            activeVerificationPeerID = nil
            verificationContinuation?.resume(returning: false)
            verificationContinuation = nil
        }
    }

    func cancelVerification() {
        verificationTimeoutTask?.cancel()
        verificationTimeoutTask = nil
        pendingVerification = nil
        activeVerificationPeerID = nil
        waitingCodePeerID = nil
        isWaitingForCode = false
        totpGenerator = nil
        verificationContinuation?.resume(returning: false)
        verificationContinuation = nil
    }

    // MARK: - Invitation Authorization

    func acceptInvitation() {
        guard let invitation = pendingInvitation else { return }
        invitationTimeoutTask?.cancel()
        invitationTimeoutTask = nil
        guard let session = ensureSession() else {
            invitation.handler(false, nil)
            pendingInvitation = nil
            log.warn("Rejected invitation from \(invitation.peerName): session unavailable")
            return
        }
        invitation.handler(true, session)
        pendingInvitation = nil
        log.info("Accepted invitation from \(invitation.peerName)")
    }

    func rejectInvitation() {
        guard let invitation = pendingInvitation else { return }
        invitationTimeoutTask?.cancel()
        invitationTimeoutTask = nil
        invitation.handler(false, nil)
        pendingInvitation = nil
        log.info("Rejected invitation from \(invitation.peerName)")
    }

    private func setupInvitationTimeout() {
        invitationTimeoutTask?.cancel()
        invitationTimeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(self?.invitationTimeout ?? 30) * 1_000_000_000)
            guard !Task.isCancelled else { return }
            self?.rejectInvitation()
            await log.warn("Invitation timed out")
        }
    }

    private func setupVerificationTimeout() {
        verificationTimeoutTask?.cancel()
        verificationTimeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(self?.verificationTimeout ?? 60) * 1_000_000_000)
            guard !Task.isCancelled else { return }
            self?.cancelVerification()
            await log.warn("TOTP verification timed out")
        }
    }

    // MARK: - Encryption Helpers

    nonisolated private static func encryptWithSharedKey(_ data: Data, key: SymmetricKey) -> Data? {
        do {
            let sealedBox = try AES.GCM.seal(data, using: key)
            return sealedBox.combined
        } catch {
            return nil
        }
    }

    nonisolated private static func decryptWithSharedKey(_ data: Data, key: SymmetricKey) -> Data? {
        do {
            let sealedBox = try AES.GCM.SealedBox(combined: data)
            return try AES.GCM.open(sealedBox, using: key)
        } catch {
            return nil
        }
    }
}

// MARK: - MCSessionDelegate

extension MultipeerService: MCSessionDelegate {
    nonisolated func session(_ session: MCSession, peer peerID: MCPeerID, didChange state: MCSessionState) {
        Task { @MainActor [weak self] in
            guard let self, self.session === session else { return }

            switch state {
            case .connected:
                cancelPendingAutoReconnect(for: peerID)
                connectingPeers.remove(peerID)
                rejectedPeersRetryAt.removeValue(forKey: peerID)

                if !connectedPeers.contains(where: { $0.id == peerID }) {
                    // Look up the discovered peer to get its security mode
                    if let discovered = discoveredPeers.first(where: { $0.id == peerID }) {
                        connectedPeers.append(discovered)
                    } else {
                        let securityModeEnabled = peerMetadata[peerID]?.isSecurityModeEnabled ?? false
                        connectedPeers.append(PeerDevice(id: peerID, isSecurityModeEnabled: securityModeEnabled))
                    }
                    refreshConnectedPeersMenuCache()
                }
                rememberTrustedPeer(peerID)
                log.info("Connected to \(peerID.displayName)")
                applyDiscoveryState()

            case .notConnected:
                cancelPendingAutoReconnect(for: peerID)
                connectingPeers.remove(peerID)
                let wasConnected = connectedPeers.contains(where: { $0.id == peerID })
                connectedPeers.removeAll { $0.id == peerID }
                refreshConnectedPeersMenuCache()
                sharedKeys.removeValue(forKey: peerID)

                if wasConnected {
                    rejectedPeersRetryAt.removeValue(forKey: peerID)
                    log.info("Disconnected from \(peerID.displayName)")
                } else {
                    // Rejected or timed out: record the cooldown only, no automatic retry.
                    let delay = rejectedRetryDelay
                    rejectedPeersRetryAt[peerID] = Date().addingTimeInterval(delay)
                    log.warn("Connection rejected/timed out for \(peerID.displayName), waiting \(Int(delay))s before manual retry")
                }
                applyDiscoveryState()
                releaseSessionIfIdle()

            case .connecting:
                cancelPendingAutoReconnect(for: peerID)
                rejectedPeersRetryAt.removeValue(forKey: peerID)
                connectingPeers.insert(peerID)
                log.debug("Connecting to \(peerID.displayName)")

            @unknown default:
                break
            }
        }
    }

    nonisolated func session(_ session: MCSession, didReceive data: Data, fromPeer peerID: MCPeerID) {
        let maxIncomingBytes = 30 * 1024 * 1024
        guard data.count <= maxIncomingBytes else {
            Task { @MainActor in
                log.warn("Dropped incoming payload from \(peerID.displayName): \(data.count) bytes")
            }
            return
        }

        // Capture security snapshot on the main actor (fast), then decode/decrypt off-main.
        Task { @MainActor [weak self] in
            guard let self else { return }
            guard self.session === session else { return }

            let snapshot = self.makeIncomingSecuritySnapshot(for: peerID)

            Self.decodeIncomingPayloadAsync(data: data, snapshot: snapshot, peerID: peerID, service: self)
        }
    }

    private nonisolated static func decodeIncomingPayloadAsync(
        data: Data,
        snapshot: IncomingSecuritySnapshot,
        peerID: MCPeerID,
        service: MultipeerService
    ) {
        let peerBox = UncheckedSendable(peerID)
        service.payloadQueue.async { [weak service, peerBox] in
            let decoded = Self.decodeIncomingPayload(data: data, snapshot: snapshot)
            Task { @MainActor [weak service, peerBox] in
                service?.deliverDecodedIncoming(decoded, from: peerBox.value)
            }
        }
    }

    // MARK: - Incoming Payload Processing (Off-Main)

    private struct IncomingSecuritySnapshot: Sendable {
        let requiresEncryption: Bool
        let sharedKey: SymmetricKey?
    }

    private struct DecodedItemPayload: Sendable {
        let type: String
        let itemType: String
        let data: Data
        let searchText: String
        let contentLength: Int
        let timestamp: Int64
        let appName: String
        let tagName: String?
        let tagColor: String?
    }


    private struct DecodedGroupPayload: Sendable {
        let groupName: String
        let groupColor: String
        let items: [DecodedItemPayload]
    }

    private enum IncomingDecodedPayload: Sendable {
        case control([String: String])
        case item(DecodedItemPayload)
        case group(DecodedGroupPayload)
        case ignored
    }

    private func makeIncomingSecuritySnapshot(for peerID: MCPeerID) -> IncomingSecuritySnapshot {
        let peerSecurityEnabled =
            connectedPeers.first(where: { $0.id == peerID })?.isSecurityModeEnabled
            ?? discoveredPeers.first(where: { $0.id == peerID })?.isSecurityModeEnabled
            ?? false
        let requiresEncryption = DeckUserDefaults.securityModeEnabled || peerSecurityEnabled
        let sharedKey = sharedKeys[peerID]
        return IncomingSecuritySnapshot(requiresEncryption: requiresEncryption, sharedKey: sharedKey)
    }


    private enum ProcessResourceResult: Sendable {
        case success(DecodedItemPayload)
        case failure(String)
    }

    nonisolated private static func processReceivedResource(
        resourceURL: URL,
        manifest: IncomingResourceManifest,
        snapshot: IncomingSecuritySnapshot,
        storagePath: String
    ) -> ProcessResourceResult {
        var archiveTransferDirForFailureCleanup: URL?

        do {
            switch manifest.role {
            case .archive:
                // Persist extracted files under Deck's storage directory so they survive app restarts.
                let storageURL = URL(fileURLWithPath: storagePath, isDirectory: true)

                let receivedRoot = storageURL.appendingPathComponent("LANReceived", isDirectory: true)
                try FileManager.default.createDirectory(at: receivedRoot, withIntermediateDirectories: true)

                let safeTransferId = LANFileArchiver.safeTransferComponent(manifest.transferId)
                let uniqueSuffix = "\(Int(Date().timeIntervalSince1970 * 1000))-\(UUID().uuidString.prefix(8))"
                let transferDir = receivedRoot.appendingPathComponent("\(safeTransferId)-\(uniqueSuffix)", isDirectory: true)
                try FileManager.default.createDirectory(at: transferDir, withIntermediateDirectories: true)
                archiveTransferDirForFailureCleanup = transferDir

                try LANFileArchiver.extractArchive(at: resourceURL, to: transferDir)

                // Build a fileURL clipboard payload: newline-separated absolute URLs.
                let topLevel = try FileManager.default.contentsOfDirectory(
                    at: transferDir,
                    includingPropertiesForKeys: nil,
                    options: [.skipsHiddenFiles]
                )
                let fileListString = topLevel.map { $0.absoluteString }.joined(separator: "\n")
                let fileListData = Data(fileListString.utf8)

                // For preview/search, use the first file URL if available.
                let previewSearchText = topLevel.first?.absoluteString ?? manifest.searchText

                let payload = DecodedItemPayload(
                    type: manifest.pasteboardType,
                    itemType: manifest.itemType,
                    data: fileListData,
                    searchText: previewSearchText,
                    contentLength: max(manifest.contentLength, fileListData.count),
                    timestamp: manifest.timestamp,
                    appName: manifest.appName,
                    tagName: manifest.tagName,
                    tagColor: manifest.tagColor
                )
                archiveTransferDirForFailureCleanup = nil
                return .success(payload)

            case .data:
                var data = try Data(contentsOf: resourceURL, options: [.mappedIfSafe])

                if manifest.isEncrypted {
                    guard let sharedKey = snapshot.sharedKey else {
                        return .failure("Missing shared key for encrypted resource payload")
                    }
                    guard let decrypted = decryptWithSharedKey(data, key: sharedKey) else {
                        return .failure("Failed to decrypt resource payload")
                    }
                    data = decrypted
                }

                let isTextLike: Bool = {
                    switch ClipItemType(rawValue: manifest.itemType) {
                    case .text, .richText, .code, .url, .color:
                        return true
                    default:
                        return false
                    }
                }()

                let inferred = isTextLike ? manifest.searchText.count : data.count
                let finalContentLength = manifest.contentLength > 0 ? manifest.contentLength : inferred

                let payload = DecodedItemPayload(
                    type: manifest.pasteboardType,
                    itemType: manifest.itemType,
                    data: data,
                    searchText: manifest.searchText,
                    contentLength: finalContentLength,
                    timestamp: manifest.timestamp,
                    appName: manifest.appName,
                    tagName: manifest.tagName,
                    tagColor: manifest.tagColor
                )
                return .success(payload)
            }
        } catch {
            if let archiveTransferDirForFailureCleanup {
                LANFileArchiver.cleanupFailedReceiveDirectory(
                    at: archiveTransferDirForFailureCleanup,
                    context: "failed Multipeer archive receive"
                )
            }
            return .failure(String(describing: error))
        }
    }

    private func deliverDecodedIncoming(_ decoded: IncomingDecodedPayload, from peerID: MCPeerID) {
        let peerDevice = discoveredPeers.first(where: { $0.id == peerID }) ?? PeerDevice(id: peerID)
        switch decoded {
        case .control(let message):
            handleControlMessage(message, from: peerID)

        case .item(let payload):
            let pasteboardType = PasteboardType(payload.type)
            let item = ClipboardItem(
                pasteboardType: pasteboardType,
                data: payload.data,
                previewData: nil,
                timestamp: payload.timestamp,
                appPath: "",
                appName: payload.appName,
                searchText: payload.searchText,
                contentLength: payload.contentLength,
                tagId: -1,
                receivedFromLAN: true
            )

            if let tagName = payload.tagName,
               !tagName.isEmpty,
               let tagColor = payload.tagColor,
               !tagColor.isEmpty {
                item.tagId = ensureTagExistsAndReturnId(name: tagName, colorHex: tagColor)
            }

            onDataReceived?(item, peerDevice)

        case .group(let group):
            var receivedItems: [ClipboardItem] = []
            receivedItems.reserveCapacity(group.items.count)

            for payload in group.items {
                let pasteboardType = PasteboardType(payload.type)
                let appName = payload.appName.isEmpty ? peerDevice.displayName : payload.appName
                let item = ClipboardItem(
                    pasteboardType: pasteboardType,
                    data: payload.data,
                    previewData: nil,
                    timestamp: payload.timestamp,
                    appPath: "",
                    appName: appName,
                    searchText: payload.searchText,
                    contentLength: payload.contentLength,
                    tagId: -1,
                    receivedFromLAN: true
                )
                receivedItems.append(item)
            }

            onGroupReceived?(group.groupName, group.groupColor, receivedItems, peerDevice)
            log.info("Received group '\(group.groupName)' with \(receivedItems.count) items from \(peerDevice.displayName)")

        case .ignored:
            break
        }
    }

    nonisolated private static func decodeIncomingPayload(
        data: Data,
        snapshot: IncomingSecuritySnapshot
    ) -> IncomingDecodedPayload {
        // Control message: small JSON dictionary with "type"
        if let message = try? JSONDecoder().decode([String: String].self, from: data),
           message["type"] != nil {
            return .control(message)
        }

        if let groupPayload = try? JSONDecoder().decode(GroupTransferPayload.self, from: data) {
            // Security enforcement
            if snapshot.requiresEncryption {
                guard snapshot.sharedKey != nil else { return .ignored }
                guard groupPayload.isEncrypted else { return .ignored }
            }

            var decodedItems: [DecodedItemPayload] = []
            decodedItems.reserveCapacity(groupPayload.items.count)

            let decryptionKey: SymmetricKey? = groupPayload.isEncrypted ? snapshot.sharedKey : nil
            if groupPayload.isEncrypted, decryptionKey == nil { return .ignored }

            for item in groupPayload.items {
                var itemData = item.data

                if let key = decryptionKey {
                    guard let decrypted = Self.decryptWithSharedKey(itemData, key: key) else { return .ignored }
                    itemData = decrypted
                }

                decodedItems.append(
                    DecodedItemPayload(
                        type: item.type,
                        itemType: item.itemType,
                        data: itemData,
                        searchText: item.searchText,
                        contentLength: item.contentLength,
                        timestamp: item.timestamp,
                        appName: item.appName,
                        tagName: nil,
                        tagColor: nil
                    )
                )
            }

            let decodedGroup = DecodedGroupPayload(
                groupName: groupPayload.groupName,
                groupColor: groupPayload.groupColor,
                items: decodedItems
            )
            return .group(decodedGroup)
        }

        guard let payload = try? JSONDecoder().decode(TransferPayload.self, from: data) else { return .ignored }

        if snapshot.requiresEncryption {
            guard snapshot.sharedKey != nil else { return .ignored }
            guard payload.isEncrypted else { return .ignored }
        }

        var itemData = payload.data
        if payload.isEncrypted {
            guard let key = snapshot.sharedKey else { return .ignored }
            guard let decrypted = Self.decryptWithSharedKey(itemData, key: key) else { return .ignored }
            itemData = decrypted
        }

        let isTextLike: Bool = {
            switch ClipItemType(rawValue: payload.itemType) {
            case .text, .richText, .code, .url, .color:
                return true
            default:
                return false
            }
        }()
        let contentLength = isTextLike ? payload.searchText.count : itemData.count

        let timestamp = payload.timestamp ?? Int64(Date().timeIntervalSince1970)
        let appName = (payload.appName?.isEmpty == false) ? payload.appName! : "Deck Share"
        let finalContentLength = payload.contentLength ?? contentLength

        let decodedItem = DecodedItemPayload(
            type: payload.type,
            itemType: payload.itemType,
            data: itemData,
            searchText: payload.searchText,
            contentLength: finalContentLength,
            timestamp: timestamp,
            appName: appName,
            tagName: payload.tagName,
            tagColor: payload.tagColor
        )
        return .item(decodedItem)
    }

    @MainActor
    private func handleControlMessage(_ message: [String: String], from peerID: MCPeerID) {
        guard let type = message["type"] else { return }

        switch type {
        case "verify_request":
            if isWaitingForCode || totpGenerator != nil || waitingCodePeerID != nil || activeVerificationPeerID != nil || pendingVerification != nil {
                let response = ["type": "verify_failed", "reason": "busy"]
                if let data = try? JSONEncoder().encode(response),
                   let session = session {
                    try? session.send(data, toPeers: [peerID], with: .reliable)
                }
                return
            }

            let generator = TOTPGenerator()
            totpGenerator = generator
            isWaitingForCode = true
            waitingCodePeerID = peerID
            setupVerificationTimeout()
            onCodeRequired?(generator.currentCode)

        case "verify_code":
            guard waitingCodePeerID == peerID else {
                let response = ["type": "verify_failed", "reason": "no_pending_request"]
                if let data = try? JSONEncoder().encode(response),
                   let session = session {
                    try? session.send(data, toPeers: [peerID], with: .reliable)
                }
                return
            }

            verificationTimeoutTask?.cancel()
            verificationTimeoutTask = nil

            guard let code = message["code"],
                  let generator = totpGenerator,
                  generator.verify(code) else {
                let response = ["type": "verify_failed", "reason": "invalid_code"]
                if let data = try? JSONEncoder().encode(response),
                   let session = session {
                    try? session.send(data, toPeers: [peerID], with: .reliable)
                }
                isWaitingForCode = false
                totpGenerator = nil
                waitingCodePeerID = nil
                onVerificationFailed?()
                return
            }

            // Verified: establish the shared key
            // Note: both ends must derive the key the same way, using the raw bytes of the base64-decoded value
            guard let secretData = Data(base64Encoded: generator.secretBase64),
                  [16, 24, 32].contains(secretData.count) else {
                let response = ["type": "verify_failed", "reason": "invalid_secret"]
                if let data = try? JSONEncoder().encode(response),
                   let session = session {
                    try? session.send(data, toPeers: [peerID], with: .reliable)
                }
                isWaitingForCode = false
                totpGenerator = nil
                waitingCodePeerID = nil
                onVerificationFailed?()
                return
            }
            let sharedKey = SymmetricKey(data: secretData)
            sharedKeys[peerID] = sharedKey
            isWaitingForCode = false
            totpGenerator = nil
            waitingCodePeerID = nil

            let response = ["type": "verify_success", "secret": generator.secretBase64]
            if let data = try? JSONEncoder().encode(response),
               let session = session {
                try? session.send(data, toPeers: [peerID], with: .reliable)
            }
            onVerificationSuccess?()

        case "verify_success":
            guard activeVerificationPeerID == peerID,
                  pendingVerification?.id == peerID,
                  verificationContinuation != nil else {
                log.warn("Ignoring verify_success without active verification for \(peerID.displayName)")
                return
            }

            verificationTimeoutTask?.cancel()
            verificationTimeoutTask = nil

            if let secret = message["secret"],
               let secretData = Data(base64Encoded: secret),
               [16, 24, 32].contains(secretData.count) {
                let sharedKey = SymmetricKey(data: secretData)
                sharedKeys[peerID] = sharedKey
                pendingVerification = nil
                activeVerificationPeerID = nil
                verificationContinuation?.resume(returning: true)
                verificationContinuation = nil
                onVerificationSuccess?()
                break
            }

            log.warn("verify_success missing/invalid secret from \(peerID.displayName)")
            pendingVerification = nil
            activeVerificationPeerID = nil
            verificationContinuation?.resume(returning: false)
            verificationContinuation = nil
            onVerificationFailed?()

        case "verify_failed":
            if let activeVerificationPeerID, activeVerificationPeerID != peerID {
                log.warn("Ignoring verify_failed from unexpected peer \(peerID.displayName)")
                return
            }

            verificationTimeoutTask?.cancel()
            verificationTimeoutTask = nil

            log.warn("TOTP verification failed with \(peerID.displayName)")
            pendingVerification = nil
            activeVerificationPeerID = nil
            verificationContinuation?.resume(returning: false)
            verificationContinuation = nil
            onVerificationFailed?()

        case "resource_manifest":
            handleIncomingResourceManifest(message, from: peerID)

        default:
            break
        }
    }

    private func handleIncomingResourceManifest(_ message: [String: String], from peerID: MCPeerID) {
        guard let transferId = message["transferId"],
              let roleRaw = message["role"],
              let role = IncomingResourceManifest.Role(rawValue: roleRaw),
              let pasteboardType = message["pasteboardType"],
              let itemType = message["itemType"] else {
            log.warn("Invalid resource manifest from \(peerID.displayName): \(message)")
            return
        }

        // In security mode we only accept resource transfers from verified peers.
        let snapshot = makeIncomingSecuritySnapshot(for: peerID)
        if snapshot.requiresEncryption && snapshot.sharedKey == nil {
            log.warn("Ignoring resource manifest from unverified peer \(peerID.displayName)")
            return
        }

        let searchText = message["searchText"] ?? ""
        let contentLength = Int(message["contentLength"] ?? "") ?? 0
        let timestamp = Int64(message["timestamp"] ?? "") ?? Int64(Date().timeIntervalSince1970)
        let appName = (message["appName"]?.isEmpty == false) ? message["appName"]! : "Deck Share"
        let tagName = message["tagName"]
        let tagColor = message["tagColor"]
        let isEncrypted = (message["isEncrypted"] == "1" || message["isEncrypted"]?.lowercased() == "true")

        let key = resourceManifestKey(peerID: peerID, transferId: transferId)
        let manifest = IncomingResourceManifest(
            role: role,
            transferId: transferId,
            pasteboardType: pasteboardType,
            itemType: itemType,
            searchText: searchText,
            contentLength: contentLength,
            timestamp: timestamp,
            appName: appName,
            isEncrypted: isEncrypted,
            tagName: (tagName?.isEmpty == true) ? nil : tagName,
            tagColor: (tagColor?.isEmpty == true) ? nil : tagColor,
            receivedAt: Date()
        )
        incomingResourceManifests[key] = manifest

        cleanupStaleResourceManifests()
        cleanupStalePendingReceivedResources()
        log.debug("Stored resource manifest role=\(roleRaw) id=\(transferId) from \(peerID.displayName)")

        if let pending = pendingReceivedResources.removeValue(forKey: key) {
            incomingResourceManifests.removeValue(forKey: key)
            log.debug("Multipeer: matched pending resource \(transferId) from \(peerID.displayName), processing now")
            processClaimedResource(pending.claimedURL, resourceName: transferId, from: peerID, manifest: manifest)
        }
    }

    @MainActor
    private func processClaimedResource(
        _ claimedURL: URL,
        resourceName: String,
        from peerID: MCPeerID,
        manifest: IncomingResourceManifest
    ) {
        let snapshot = makeIncomingSecuritySnapshot(for: peerID)
        if snapshot.requiresEncryption && snapshot.sharedKey == nil {
            log.warn("Multipeer: ignoring resource from unverified peer \(peerID.displayName)")
            try? LANFileArchiver.cleanupTempArtifact(at: claimedURL)
            return
        }

        let peerDevice = connectedPeers.first(where: { $0.id == peerID })
            ?? discoveredPeers.first(where: { $0.id == peerID })
            ?? PeerDevice(id: peerID)
        let storagePath = DeckSQLManager.shared.getStorageDirectory()

        Self.processClaimedResourceAsync(
            claimedURL: claimedURL,
            resourceName: resourceName,
            manifest: manifest,
            snapshot: snapshot,
            storagePath: storagePath,
            peerDevice: peerDevice,
            service: self
        )
    }

    private nonisolated static func processClaimedResourceAsync(
        claimedURL: URL,
        resourceName: String,
        manifest: IncomingResourceManifest,
        snapshot: IncomingSecuritySnapshot,
        storagePath: String,
        peerDevice: PeerDevice,
        service: MultipeerService
    ) {
        let peerDeviceBox = UncheckedSendable(peerDevice)
        service.payloadQueue.async { [weak service, peerDeviceBox] in
            let result = Self.processReceivedResource(
                resourceURL: claimedURL,
                manifest: manifest,
                snapshot: snapshot,
                storagePath: storagePath
            )

            // Always cleanup the claimed temp artifact (zip/data temp file).
            try? LANFileArchiver.cleanupTempArtifact(at: claimedURL)

            Task { @MainActor [weak service, peerDeviceBox] in
                guard let service else { return }
                switch result {
                case .success(let payload):
                    let pasteboardType = PasteboardType(payload.type)
                    let item = ClipboardItem(
                        pasteboardType: pasteboardType,
                        data: payload.data,
                        previewData: nil,
                        timestamp: payload.timestamp,
                        appPath: "",
                        appName: payload.appName,
                        searchText: payload.searchText,
                        contentLength: payload.contentLength,
                        tagId: -1,
                        receivedFromLAN: true
                    )

                    if let tagName = payload.tagName,
                       !tagName.isEmpty,
                       let tagColor = payload.tagColor,
                       !tagColor.isEmpty {
                        item.tagId = service.ensureTagExistsAndReturnId(name: tagName, colorHex: tagColor)
                    }

                    service.onDataReceived?(item, peerDeviceBox.value)

                case .failure(let message):
                    log.error("Multipeer: failed to process received resource \(resourceName): \(message)")
                }
            }
        }
    }

    nonisolated func session(_ session: MCSession, didReceive stream: InputStream, withName streamName: String, fromPeer peerID: MCPeerID) {
        // Stream API is currently unused.
    }

    nonisolated func session(_ session: MCSession, didStartReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, with progress: Progress) {
        let message = "Multipeer: start receiving resource \(resourceName) from \(peerID.displayName)"
        Task { @MainActor [weak self] in
            guard let self, self.session === session else { return }
            log.debug(message)
        }
    }

    nonisolated func session(_ session: MCSession, didFinishReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, at localURL: URL?, withError error: Error?) {
        // Claim the temporary file immediately (MCSession may remove it after this callback returns).
        let claimedURL: URL?
        if let localURL {
            do {
                claimedURL = try LANFileArchiver.claimReceivedResource(at: localURL, transferId: resourceName)
            } catch {
                let message = "Multipeer: failed to claim received resource \(resourceName): \(error)"
                Task { @MainActor in
                    log.error(message)
                }
                claimedURL = nil
            }
        } else {
            claimedURL = nil
        }
        let claimedURLSnapshot = claimedURL

        Task { @MainActor [weak self] in
            guard let self else { return }
            guard self.session === session else { return }
            let key = self.resourceManifestKey(peerID: peerID, transferId: resourceName)

            if let error = error {
                log.error("Multipeer: failed receiving resource \(resourceName) from \(peerID.displayName): \(error)")
                self.incomingResourceManifests.removeValue(forKey: key)
                if let pending = self.pendingReceivedResources.removeValue(forKey: key) {
                    try? LANFileArchiver.cleanupTempArtifact(at: pending.claimedURL)
                }
                if let claimedURLSnapshot {
                    try? LANFileArchiver.cleanupTempArtifact(at: claimedURLSnapshot)
                }
                return
            }

            guard let claimedURL = claimedURLSnapshot else {
                log.error("Multipeer: received resource \(resourceName) from \(peerID.displayName) but localURL is nil / not claimable")
                self.incomingResourceManifests.removeValue(forKey: key)
                if let pending = self.pendingReceivedResources.removeValue(forKey: key) {
                    try? LANFileArchiver.cleanupTempArtifact(at: pending.claimedURL)
                }
                return
            }

            let snapshot = self.makeIncomingSecuritySnapshot(for: peerID)
            if snapshot.requiresEncryption && snapshot.sharedKey == nil {
                log.warn("Multipeer: ignoring resource from unverified peer \(peerID.displayName)")
                self.incomingResourceManifests.removeValue(forKey: key)
                if let pending = self.pendingReceivedResources.removeValue(forKey: key) {
                    try? LANFileArchiver.cleanupTempArtifact(at: pending.claimedURL)
                }
                try? LANFileArchiver.cleanupTempArtifact(at: claimedURL)
                return
            }

            if let manifest = self.incomingResourceManifests.removeValue(forKey: key) {
                self.processClaimedResource(claimedURL, resourceName: resourceName, from: peerID, manifest: manifest)
                return
            }

            if let oldPending = self.pendingReceivedResources.updateValue(
                PendingReceivedResource(claimedURL: claimedURL, receivedAt: Date()),
                forKey: key
            ) {
                try? LANFileArchiver.cleanupTempArtifact(at: oldPending.claimedURL)
            }
            self.cleanupStalePendingReceivedResources()
            log.debug("Multipeer: cached resource \(resourceName) from \(peerID.displayName), waiting for manifest")
        }
    }
}

// MARK: - MCNearbyServiceAdvertiserDelegate

extension MultipeerService: MCNearbyServiceAdvertiserDelegate {
    nonisolated func advertiser(_ advertiser: MCNearbyServiceAdvertiser, didReceiveInvitationFromPeer peerID: MCPeerID, withContext context: Data?, invitationHandler: @escaping (Bool, MCSession?) -> Void) {
        let invitationHandlerBox = UncheckedSendable(invitationHandler)
        Task { @MainActor [weak self, invitationHandlerBox] in
            guard let self else {
                invitationHandlerBox.value(false, nil)
                return
            }
            guard self.advertiser === advertiser else {
                invitationHandlerBox.value(false, nil)
                return
            }

            let inboundMetadata = parsePeerMetadata(from: context)
            peerMetadata[peerID] = mergedMetadata(peerMetadata[peerID], with: inboundMetadata)

            // Already connected: accept directly (handles reconnects)
            if connectedPeers.contains(where: { $0.id == peerID }) {
                if let session = ensureSession() {
                    invitationHandlerBox.value(true, session)
                } else {
                    invitationHandlerBox.value(false, nil)
                    log.warn("Rejected invitation from \(peerID.displayName): session unavailable")
                }
                return
            }

            if shouldAutoReconnect(to: peerID, metadata: peerMetadata[peerID]) {
                let peerCompatibility = compatibility(for: peerMetadata[peerID])
                if let session = ensureSession() {
                    invitationHandlerBox.value(true, session)
                    log.info(
                        "Auto-accepted remembered peer \(peerID.displayName) (protocol v\(peerCompatibility.remoteProtocolVersion)\(peerCompatibility.usesLegacyFallback ? ", legacy fallback" : ""))"
                    )
                } else {
                    invitationHandlerBox.value(false, nil)
                    log.warn("Rejected auto-accepted invitation from \(peerID.displayName): session unavailable")
                }
                return
            }

            // Every new connection needs user confirmation (matches the Settings text "auto-discovered devices need confirmation before connecting")
            let invitation = PendingInvitation(
                peerID: peerID,
                peerName: peerID.displayName,
                handler: invitationHandlerBox.value,
                timestamp: Date()
            )

            // If an invitation is already pending, reject new ones
            if pendingInvitation != nil {
                log.warn("Rejected invitation from \(peerID.displayName): another invitation pending")
                invitationHandlerBox.value(false, nil)
                return
            }

            pendingInvitation = invitation
            setupInvitationTimeout()

            if let existingIndex = discoveredPeers.firstIndex(where: { $0.id == peerID }) {
                discoveredPeers[existingIndex].isSecurityModeEnabled = peerMetadata[peerID]?.isSecurityModeEnabled ?? false
            } else {
                discoveredPeers.append(
                    PeerDevice(
                        id: peerID,
                        isSecurityModeEnabled: peerMetadata[peerID]?.isSecurityModeEnabled ?? false
                    )
                )
            }

            if let callback = onInvitationReceived {
                callback(invitation)
            } else {
                // With no callback set, reject unknown connections by default
                log.warn("Rejected invitation from \(peerID.displayName): no authorization handler")
                invitationHandlerBox.value(false, nil)
                pendingInvitation = nil
            }
        }
    }
}

// MARK: - MCNearbyServiceBrowserDelegate

extension MultipeerService: MCNearbyServiceBrowserDelegate {
    nonisolated func browser(_ browser: MCNearbyServiceBrowser, foundPeer peerID: MCPeerID, withDiscoveryInfo info: [String : String]?) {
        Task { @MainActor [weak self] in
            guard let self, self.browser === browser else { return }

            let metadata = mergedMetadata(peerMetadata[peerID], with: parsePeerMetadata(from: info))
            peerMetadata[peerID] = metadata

            if let remoteDeviceId = normalizedMetadataValue(metadata?.deviceId) {
                let duplicatePeerIDs = discoveredPeers.compactMap { existing -> MCPeerID? in
                    guard existing.id != peerID,
                          !connectedPeers.contains(where: { $0.id == existing.id }),
                          normalizedMetadataValue(peerMetadata[existing.id]?.deviceId) == remoteDeviceId else {
                        return nil
                    }
                    return existing.id
                }
                if !duplicatePeerIDs.isEmpty {
                    discoveredPeers.removeAll { duplicatePeerIDs.contains($0.id) }
                    for duplicatePeerID in duplicatePeerIDs {
                        peerMetadata.removeValue(forKey: duplicatePeerID)
                    }
                    log.debug("Deduplicated discovered LAN peer for device id \(remoteDeviceId)")
                }
            }

            let device = PeerDevice(
                id: peerID,
                isSecurityModeEnabled: metadata?.isSecurityModeEnabled ?? false
            )

            if let existingIndex = discoveredPeers.firstIndex(where: { $0.id == peerID }) {
                discoveredPeers[existingIndex] = device
            } else {
                discoveredPeers.append(device)
            }

            let peerCompatibility = compatibility(for: metadata)
            log.info(
                "Discovered peer: \(peerID.displayName) (security mode: \(device.isSecurityModeEnabled), protocol v\(peerCompatibility.remoteProtocolVersion)\(peerCompatibility.usesLegacyFallback ? ", legacy fallback" : ""))"
            )

            scheduleAutoReconnectIfNeeded(for: device, metadata: metadata)
        }
    }

    nonisolated func browser(_ browser: MCNearbyServiceBrowser, lostPeer peerID: MCPeerID) {
        Task { @MainActor [weak self] in
            guard let self, self.browser === browser else { return }

            cancelPendingAutoReconnect(for: peerID)

            discoveredPeers.removeAll { $0.id == peerID }
            peerMetadata.removeValue(forKey: peerID)
            log.info("Lost peer: \(peerID.displayName)")
        }
    }
}
