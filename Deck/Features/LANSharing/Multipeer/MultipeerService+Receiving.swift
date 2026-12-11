// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CryptoKit
import Foundation
@preconcurrency import MultipeerConnectivity
import os.lock

extension MultipeerService: MCSessionDelegate {
    nonisolated func session(_ session: MCSession, peer peerID: MCPeerID, didChange state: MCSessionState) {
        let event = UncheckedSendable((session, peerID, state))
        enqueueSessionEvent { [weak self] in
            let (session, peerID, state) = event.value
            guard let self, self.session === session else { return }

            switch state {
            case .connected:
                cancelPendingAutoReconnect(for: peerID)
                connectingPeers.remove(peerID)
                rejectedPeersRetryAt.removeValue(forKey: peerID)

                if !connectedPeers.contains(where: { $0.id == peerID }) {
                    if let discovered = discoveredPeers.first(where: { $0.id == peerID }) {
                        connectedPeers.append(discovered)
                    } else {
                        let securityModeEnabled = peerMetadata[peerID]?.isSecurityModeEnabled ?? false
                        connectedPeers.append(PeerDevice(id: peerID, isSecurityModeEnabled: securityModeEnabled, isProtocolCompatible: true))
                    }
                    refreshConnectedPeersMenuCache()
                }

                // Always require a live post-connect Ed25519 identity challenge over MCSession before
                // marking `verifiedIdentityPublicKeys[peerID]` (N03).
                let expectedKey = expectedPinnedIdentityKeys.removeValue(forKey: peerID)
                    ?? rememberedPeer(forDeviceId: peerMetadata[peerID]?.deviceId)?.identityPublicKey
                    ?? peerMetadata[peerID]?.identityPublicKey
                sendIdentityChallenge(to: peerID, expectedPublicKey: expectedKey)

                log.info("Connected to \(peerID.displayName)")
                applyDiscoveryState()

            case .notConnected:
                peerSessionGenerations[peerID, default: 0] &+= 1
                cancelPendingAutoReconnect(for: peerID)
                connectingPeers.remove(peerID)
                let wasConnected = connectedPeers.contains(where: { $0.id == peerID })
                connectedPeers.removeAll { $0.id == peerID }
                refreshConnectedPeersMenuCache()
                if let oldKeys = peerSessionKeys.removeValue(forKey: peerID) {
                    replayTracker.reset(sessionId: oldKeys.sessionId)
                }
                verifiedIdentityPublicKeys.removeValue(forKey: peerID)
                expectedPinnedIdentityKeys.removeValue(forKey: peerID)
                pendingIdentityChallenges.removeValue(forKey: peerID)

                if activeVerificationPeerID == peerID || waitingCodePeerID == peerID {
                    cancelVerification()
                }

                if wasConnected {
                    rejectedPeersRetryAt.removeValue(forKey: peerID)
                    log.info("Disconnected from \(peerID.displayName)")
                } else {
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

        inFlightIncomingData.withLock { $0 += 1 }
        let event = UncheckedSendable((session, peerID))
        enqueueSessionEvent { [weak self] in
            guard let self else { return }
            let (session, peerID) = event.value
            defer { self.inFlightIncomingData.withLock { $0 -= 1 } }
            guard self.session === session else { return }

            // A preceding pairing event must apply its keys before this snapshot.
            let snapshot = self.makeIncomingSecuritySnapshot(for: peerID)
            UnfinishedWork.begin()
            defer { UnfinishedWork.end() }
            let replayTracker = self.replayTracker
            let decoded = await withCheckedContinuation { continuation in
                self.payloadQueue.async {
                    continuation.resume(returning: Self.decodeIncomingPayload(data: data, snapshot: snapshot, replayTracker: replayTracker))
                }
            }
            guard self.session === session else { return }
            self.deliverDecodedIncoming(decoded, snapshot: snapshot, from: peerID)
        }
    }

    private nonisolated func enqueueSessionEvent(_ handle: @escaping @MainActor @Sendable () async -> Void) {
        // MCSession calls its delegate on a serial queue. Submit to one main-queue consumer
        // in that order and finish decoding and applying each event before dequeuing the next.
        DispatchQueue.main.async { [weak self] in
            self?.incomingSessionEvents.append(handle)
        }
    }

    // MARK: - Incoming Payload Processing (Off-Main)

    private struct IncomingSecuritySnapshot: Sendable {
        let requiresEncryption: Bool
        let sessionKeys: LANProtocolV3.MultipeerSessionKeys?
        let globalEpoch: UInt64
        let peerGeneration: UInt64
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
        case manifest(MultipeerResourceManifestPayload)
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
        let sessionKeys = peerSessionKeys[peerID]
        return IncomingSecuritySnapshot(
            requiresEncryption: requiresEncryption,
            sessionKeys: sessionKeys,
            globalEpoch: globalSessionEpoch,
            peerGeneration: peerSessionGenerations[peerID] ?? 0
        )
    }

    private func isSnapshotStillCurrent(_ snapshot: IncomingSecuritySnapshot, for peerID: MCPeerID) -> Bool {
        guard connectedPeers.contains(where: { $0.id == peerID }),
              globalSessionEpoch == snapshot.globalEpoch,
              (peerSessionGenerations[peerID] ?? 0) == snapshot.peerGeneration else {
            return false
        }
        if DeckUserDefaults.securityModeEnabled && !snapshot.requiresEncryption {
            return false
        }
        return peerSessionKeys[peerID]?.sessionId == snapshot.sessionKeys?.sessionId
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
        var decryptedArchiveTempURL: URL?

        defer {
            if let decryptedArchiveTempURL {
                try? LANFileArchiver.cleanupTempArtifact(at: decryptedArchiveTempURL)
            }
        }

        do {
            // Security Mode strictly requires encrypted resources & verified directional session keys (N23).
            if snapshot.requiresEncryption {
                guard manifest.isEncrypted, snapshot.sessionKeys != nil else {
                    return .failure("Unencrypted resource rejected in Security Mode")
                }
            }

            let fileAttributes = try FileManager.default.attributesOfItem(atPath: resourceURL.path)
            let resourceSize = (fileAttributes[.size] as? NSNumber)?.int64Value ?? 0
            guard resourceSize >= 0, resourceSize <= LANArchivePolicy.maxTotalUncompressedBytes else {
                return .failure("Received resource size (\(resourceSize) bytes) exceeds safety limit")
            }

            switch manifest.role {
            case .archive:
                let archiveSourceURL: URL
                if manifest.isEncrypted {
                    guard resourceSize <= MultipeerService.maxInMemoryEncryptedResourceWireBytes else {
                        return .failure("Encrypted Multipeer archive (\(resourceSize) bytes) exceeds in-memory limit")
                    }
                    guard let sessionKeys = snapshot.sessionKeys else {
                        return .failure("Missing verified session keys for encrypted archive")
                    }
                    let ciphertext = try Data(contentsOf: resourceURL, options: [.mappedIfSafe])
                    let plaintextZip = try LANProtocolV3.openMultipeerEnvelope(
                        ciphertext: ciphertext,
                        key: sessionKeys.receiveKey,
                        sessionId: sessionKeys.sessionId,
                        direction: sessionKeys.receiveDirection,
                        kind: "archive",
                        transferId: manifest.transferId,
                        sequence: 0
                    )
                    let decryptedURL = try LANFileArchiver.writeTempFile(
                        plaintextZip,
                        transferId: "dec-\(manifest.transferId)",
                        fileName: "payload.zip"
                    )
                    decryptedArchiveTempURL = decryptedURL
                    archiveSourceURL = decryptedURL
                } else {
                    archiveSourceURL = resourceURL
                }

                let storageURL = URL(fileURLWithPath: storagePath, isDirectory: true)
                let receivedRoot = storageURL.appendingPathComponent("LANReceived", isDirectory: true)
                try FileManager.default.createDirectory(at: receivedRoot, withIntermediateDirectories: true)

                let safeTransferId = LANFileArchiver.safeTransferComponent(manifest.transferId)
                let uniqueSuffix = "\(Int(Date().timeIntervalSince1970 * 1000))-\(UUID().uuidString.prefix(8))"
                let transferDir = receivedRoot.appendingPathComponent("\(safeTransferId)-\(uniqueSuffix)", isDirectory: true)
                try FileManager.default.createDirectory(at: transferDir, withIntermediateDirectories: true)
                archiveTransferDirForFailureCleanup = transferDir

                try LANFileArchiver.extractArchive(at: archiveSourceURL, to: transferDir)

                let topLevel = try FileManager.default.contentsOfDirectory(
                    at: transferDir,
                    includingPropertiesForKeys: nil,
                    options: [.skipsHiddenFiles]
                )
                let fileListString = topLevel.map { $0.absoluteString }.joined(separator: "\n")
                let fileListData = Data(fileListString.utf8)
                let previewSearchText = topLevel.first?.absoluteString ?? manifest.searchText

                let payload = DecodedItemPayload(
                    type: PasteboardType.fileURL.rawValue,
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
                // Never accept raw fileURL payloads outside the archive extractor (N12).
                guard PasteboardType(manifest.pasteboardType) != .fileURL else {
                    return .failure("Rejected non-archive fileURL payload")
                }
                let maxDataSize = manifest.isEncrypted
                    ? MultipeerService.maxInMemoryEncryptedResourceWireBytes
                    : MultipeerService.maxInMemoryResourcePlaintextBytes
                guard resourceSize <= maxDataSize else {
                    return .failure("Received Multipeer data resource (\(resourceSize) bytes) exceeds in-memory limit")
                }

                var data = try Data(contentsOf: resourceURL, options: [.mappedIfSafe])
                if manifest.isEncrypted {
                    guard let sessionKeys = snapshot.sessionKeys else {
                        return .failure("Missing verified session keys for encrypted resource payload")
                    }
                    data = try LANProtocolV3.openMultipeerEnvelope(
                        ciphertext: data,
                        key: sessionKeys.receiveKey,
                        sessionId: sessionKeys.sessionId,
                        direction: sessionKeys.receiveDirection,
                        kind: "data",
                        transferId: manifest.transferId,
                        sequence: 0
                    )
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

    private func deliverDecodedIncoming(_ decoded: IncomingDecodedPayload, snapshot: IncomingSecuritySnapshot, from peerID: MCPeerID) {
        let peerDevice = discoveredPeers.first(where: { $0.id == peerID }) ?? PeerDevice(id: peerID)
        switch decoded {
        case .control(let message):
            guard connectedPeers.contains(where: { $0.id == peerID }) else { return }
            handleControlMessage(message, from: peerID)

        case .manifest(let manifest):
            guard isSnapshotStillCurrent(snapshot, for: peerID) else { return }
            handleIncomingResourceManifest(manifest, from: peerID)

        case .item(let payload):
            guard isSnapshotStillCurrent(snapshot, for: peerID) else { return }
            let pasteboardType = PasteboardType(payload.type)
            guard pasteboardType != .fileURL else { return }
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
            guard isSnapshotStillCurrent(snapshot, for: peerID) else { return }
            var receivedItems: [ClipboardItem] = []
            receivedItems.reserveCapacity(group.items.count)

            for payload in group.items {
                let pasteboardType = PasteboardType(payload.type)
                guard pasteboardType != .fileURL else { continue }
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

            guard !receivedItems.isEmpty else { return }
            onGroupReceived?(group.groupName, group.groupColor, receivedItems, peerDevice)
            log.info("Received group '\(group.groupName)' with \(receivedItems.count) items from \(peerDevice.displayName)")

        case .ignored:
            break
        }
    }

    nonisolated private static func decodeIncomingPayload(
        data: Data,
        snapshot: IncomingSecuritySnapshot,
        replayTracker: ReplayTracker
    ) -> IncomingDecodedPayload {
        // 1) Control messages (pairing & identity challenge).
        if let message = try? JSONDecoder().decode([String: String].self, from: data),
           message["type"] != nil {
            return .control(message)
        }

        // 2) v3 Layer-2 directional AEAD envelope (encrypts metadata + payload bytes, N23).
        if let envelope = try? JSONDecoder().decode(MultipeerEncryptedEnvelope.self, from: data) {
            guard envelope.v == LANProtocolV3.multipeerProtocolVersion,
                  envelope.sequence > 0,
                  let sessionKeys = snapshot.sessionKeys,
                  let plaintext = try? LANProtocolV3.openMultipeerEnvelope(
                    ciphertext: envelope.ciphertext,
                    key: sessionKeys.receiveKey,
                    sessionId: sessionKeys.sessionId,
                    direction: sessionKeys.receiveDirection,
                    kind: envelope.kind,
                    transferId: envelope.transferId,
                    sequence: envelope.sequence
                  ) else {
                return .ignored
            }

            // Advance anti-replay sequence watermark strictly after AEAD verification succeeds.
            guard replayTracker.acceptReceiveSequence(envelope.sequence, for: sessionKeys.sessionId) else {
                return .ignored
            }

            switch envelope.kind {
            case "resource_manifest":
                guard let manifest = try? JSONDecoder().decode(MultipeerResourceManifestPayload.self, from: plaintext),
                      manifest.protocolVersion >= LANProtocolV3.multipeerMinimumSupportedVersion,
                      manifest.transferId == envelope.transferId,
                      manifest.isEncrypted,
                      replayTracker.acceptResourceTransfer(manifest.transferId, for: sessionKeys.sessionId) else {
                    return .ignored
                }
                return .manifest(manifest)

            case "item":
                guard let payload = try? JSONDecoder().decode(TransferPayload.self, from: plaintext),
                      payload.protocolVersion >= LANProtocolV3.multipeerMinimumSupportedVersion,
                      PasteboardType(payload.type) != .fileURL else {
                    return .ignored
                }
                return .item(makeDecodedItem(from: payload))

            case "group":
                guard let group = try? JSONDecoder().decode(GroupTransferPayload.self, from: plaintext),
                      group.protocolVersion >= LANProtocolV3.multipeerMinimumSupportedVersion else {
                    return .ignored
                }
                return makeDecodedGroup(from: group)

            default:
                return .ignored
            }
        }

        // 3) Plaintext v3 payloads — strictly rejected whenever Security Mode is enabled on either side (N23).
        guard !snapshot.requiresEncryption else { return .ignored }

        if let manifest = try? JSONDecoder().decode(MultipeerResourceManifestPayload.self, from: data),
           manifest.protocolVersion >= LANProtocolV3.multipeerMinimumSupportedVersion {
            return .manifest(manifest)
        }

        if let group = try? JSONDecoder().decode(GroupTransferPayload.self, from: data),
           group.protocolVersion >= LANProtocolV3.multipeerMinimumSupportedVersion {
            return makeDecodedGroup(from: group)
        }

        if let payload = try? JSONDecoder().decode(TransferPayload.self, from: data),
           payload.protocolVersion >= LANProtocolV3.multipeerMinimumSupportedVersion,
           PasteboardType(payload.type) != .fileURL {
            return .item(makeDecodedItem(from: payload))
        }

        return .ignored
    }

    nonisolated private static func makeDecodedItem(from payload: TransferPayload) -> DecodedItemPayload {
        let appName = payload.appName.isEmpty ? "Deck Share" : payload.appName
        return DecodedItemPayload(
            type: payload.type,
            itemType: payload.itemType,
            data: payload.data,
            searchText: payload.searchText,
            contentLength: payload.contentLength,
            timestamp: payload.timestamp,
            appName: appName,
            tagName: payload.tagName,
            tagColor: payload.tagColor
        )
    }

    nonisolated private static func makeDecodedGroup(from group: GroupTransferPayload) -> IncomingDecodedPayload {
        let items: [DecodedItemPayload] = group.items.compactMap { item in
            guard PasteboardType(item.type) != .fileURL else { return nil }
            return DecodedItemPayload(
                type: item.type,
                itemType: item.itemType,
                data: item.data,
                searchText: item.searchText,
                contentLength: item.contentLength,
                timestamp: item.timestamp,
                appName: item.appName,
                tagName: nil,
                tagColor: nil
            )
        }
        guard !items.isEmpty else { return .ignored }
        return .group(DecodedGroupPayload(groupName: group.groupName, groupColor: group.groupColor, items: items))
    }

    @MainActor
    private func handleControlMessage(_ message: [String: String], from peerID: MCPeerID) {
        guard let type = message["type"] else { return }

        switch type {
        case "verify_commit_v3":
            handleVerifyCommitV3(message, from: peerID)
        case "verify_challenge_v3":
            handleVerifyChallengeV3(message, from: peerID)
        case "verify_reveal_v3":
            handleVerifyRevealV3(message, from: peerID)
        case "verify_confirm_v3":
            handleVerifyConfirmV3(message, from: peerID)
        case "verify_accept_v3":
            handleVerifyAcceptV3(message, from: peerID)
        case "verify_failed_v3":
            handleVerifyFailedV3(from: peerID)
        case "id_challenge_v3":
            handleIdentityChallengeV3(message, from: peerID)
        case "id_response_v3":
            handleIdentityResponseV3(message, from: peerID)
        default:
            // Log message type only, never raw message contents (N18).
            log.warn("Multipeer v3: ignored unsupported control message type='\(type)' from \(peerID.displayName)")
        }
    }

    private func handleIncomingResourceManifest(_ payload: MultipeerResourceManifestPayload, from peerID: MCPeerID) {
        guard let role = IncomingResourceManifest.Role(rawValue: payload.role) else {
            log.warn("Invalid resource manifest role from \(peerID.displayName)")
            return
        }

        let snapshot = makeIncomingSecuritySnapshot(for: peerID)
        if snapshot.requiresEncryption && (!payload.isEncrypted || snapshot.sessionKeys == nil) {
            log.warn("Ignoring unencrypted/unverified resource manifest from \(peerID.displayName)")
            return
        }

        if role == .data && PasteboardType(payload.pasteboardType) == .fileURL {
            log.warn("Rejected non-archive fileURL manifest from \(peerID.displayName)")
            return
        }

        let key = resourceManifestKey(peerID: peerID, transferId: payload.transferId)
        let manifest = IncomingResourceManifest(
            role: role,
            transferId: payload.transferId,
            pasteboardType: payload.pasteboardType,
            itemType: payload.itemType,
            searchText: payload.searchText,
            contentLength: payload.contentLength,
            timestamp: payload.timestamp,
            appName: payload.appName.isEmpty ? "Deck Share" : payload.appName,
            isEncrypted: payload.isEncrypted,
            tagName: (payload.tagName?.isEmpty == true) ? nil : payload.tagName,
            tagColor: (payload.tagColor?.isEmpty == true) ? nil : payload.tagColor,
            receivedAt: Date()
        )
        incomingResourceManifests[key] = manifest

        cleanupStaleResourceManifests()
        cleanupStalePendingReceivedResources()
        log.debug("Stored resource manifest role=\(payload.role) id=\(payload.transferId) from \(peerID.displayName)")

        if let pending = pendingReceivedResources.removeValue(forKey: key) {
            incomingResourceManifests.removeValue(forKey: key)
            processClaimedResource(pending.claimedURL, resourceName: payload.transferId, from: peerID, manifest: manifest)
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
        if snapshot.requiresEncryption && (!manifest.isEncrypted || snapshot.sessionKeys == nil) {
            log.warn("Multipeer: ignoring unencrypted/unverified resource from \(peerID.displayName)")
            try? LANFileArchiver.cleanupTempArtifact(at: claimedURL)
            return
        }

        let peerDevice = connectedPeers.first(where: { $0.id == peerID })
            ?? discoveredPeers.first(where: { $0.id == peerID })
            ?? PeerDevice(id: peerID)
        let storagePath = DeckSQLManager.shared.getStorageDirectory()

        UnfinishedWork.begin()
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

            try? LANFileArchiver.cleanupTempArtifact(at: claimedURL)

            Task { @MainActor [weak service, peerDeviceBox] in
                defer { UnfinishedWork.end() }
                guard let service else { return }
                guard service.isSnapshotStillCurrent(snapshot, for: peerDeviceBox.value.id) else {
                    log.debug("Multipeer: dropped stale decoded resource \(resourceName) after session change")
                    return
                }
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
        // Stream API is unused.
    }

    nonisolated func session(_ session: MCSession, didStartReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, with progress: Progress) {
        let message = "Multipeer: start receiving resource \(resourceName) from \(peerID.displayName)"
        Task { @MainActor [weak self] in
            guard let self, self.session === session else { return }
            log.debug(message)
        }
    }

    nonisolated func session(_ session: MCSession, didFinishReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, at localURL: URL?, withError error: Error?) {
        let claimedURL: URL?
        if let localURL {
            do {
                let attrs = try FileManager.default.attributesOfItem(atPath: localURL.path)
                let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
                if size < 0 || size > LANArchivePolicy.maxTotalUncompressedBytes {
                    let message = "Multipeer: rejected oversized received resource \(resourceName) (\(size) bytes)"
                    Task { @MainActor in
                        log.warn(message)
                    }
                    claimedURL = nil
                } else {
                    claimedURL = try LANFileArchiver.claimReceivedResource(at: localURL, transferId: resourceName)
                }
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

        let event = UncheckedSendable((session, peerID))
        enqueueSessionEvent { [weak self] in
            let (session, peerID) = event.value
            guard let self, self.session === session else {
                if let claimedURLSnapshot {
                    try? LANFileArchiver.cleanupTempArtifact(at: claimedURLSnapshot)
                }
                return
            }
            let key = self.resourceManifestKey(peerID: peerID, transferId: resourceName)

            if let error {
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
            if snapshot.requiresEncryption && snapshot.sessionKeys == nil {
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
