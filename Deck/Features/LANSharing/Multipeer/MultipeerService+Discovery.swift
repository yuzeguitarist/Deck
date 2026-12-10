// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
@preconcurrency import MultipeerConnectivity

extension MultipeerService {
    // MARK: - Discovery Power Management

    func registerLifecycleObserversIfNeeded() {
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

    func unregisterLifecycleObservers() {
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

    func applyDiscoveryState() {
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

    func scheduleIdleSuspensionIfNeeded(reason: String) {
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

    func cancelPendingAutoReconnect(for peerID: MCPeerID) {
        pendingAutoReconnectTasks[peerID]?.cancel()
        pendingAutoReconnectTasks.removeValue(forKey: peerID)
    }

    func cancelAllPendingAutoReconnects() {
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

        guard peer.isProtocolCompatible else {
            log.warn("Skipping connection to incompatible peer \(peer.displayName): requires Deck 1.4.8+ (protocol v3)")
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
        browser.invitePeer(peer.id, to: session, withContext: makeInvitationContext(for: peer.id), timeout: 30)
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

        guard peer.isProtocolCompatible else {
            log.warn("Skipping retry to incompatible peer \(peer.displayName): requires Deck 1.4.8+ (protocol v3)")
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
        browser.invitePeer(peer.id, to: session, withContext: makeInvitationContext(for: peer.id), timeout: 30)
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

            let rawContext = parseRawContextDictionary(from: context)
            let inboundMetadata = parsePeerMetadata(from: rawContext)
            peerMetadata[peerID] = mergedMetadata(peerMetadata[peerID], with: inboundMetadata)

            let peerCompatibility = compatibility(for: peerMetadata[peerID])
            guard peerCompatibility.isCompatible else {
                log.warn("Rejected incompatible LAN Sharing peer \(peerID.displayName) (protocol v\(peerCompatibility.remoteProtocolVersion); Deck 1.4.8+ requires v\(currentProtocolVersion))")
                invitationHandlerBox.value(false, nil)
                return
            }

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

            // Auto-accept ONLY after verifying a fresh Ed25519 signature from a pinned remembered peer (N03 / D05).
            // Defer populating `verifiedIdentityPublicKeys` until the post-connect `id_challenge_v3` completes
            // over the live MCSession so a replayed invitation context cannot authenticate an attacker session.
            if let verifiedKey = verifyRememberedInvitation(rawContext: rawContext, metadata: peerMetadata[peerID]) {
                if let session = ensureSession() {
                    expectedPinnedIdentityKeys[peerID] = verifiedKey
                    invitationHandlerBox.value(true, session)
                    log.info("Auto-accepted signed invitation from remembered peer \(peerID.displayName) (awaiting live identity proof)")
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
                discoveredPeers[existingIndex].isProtocolCompatible = true
            } else {
                discoveredPeers.append(
                    PeerDevice(
                        id: peerID,
                        isSecurityModeEnabled: peerMetadata[peerID]?.isSecurityModeEnabled ?? false,
                        isProtocolCompatible: true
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

            let peerCompatibility = compatibility(for: metadata)
            let device = PeerDevice(
                id: peerID,
                isSecurityModeEnabled: metadata?.isSecurityModeEnabled ?? false,
                isProtocolCompatible: peerCompatibility.isCompatible
            )

            if let existingIndex = discoveredPeers.firstIndex(where: { $0.id == peerID }) {
                discoveredPeers[existingIndex] = device
            } else {
                discoveredPeers.append(device)
            }

            log.info(
                "Discovered peer: \(peerID.displayName) (security mode: \(device.isSecurityModeEnabled), protocol v\(peerCompatibility.remoteProtocolVersion), compatible: \(peerCompatibility.isCompatible))"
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
