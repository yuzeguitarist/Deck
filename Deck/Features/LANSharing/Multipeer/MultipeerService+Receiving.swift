// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import os.lock
@preconcurrency import MultipeerConnectivity
import CryptoKit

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

        // Reserve a synchronous marker before hopping to MainActor so renewal cannot fire in the gap.
        inFlightIncomingData.withLock { $0 += 1 }
        // Capture security snapshot on the main actor (fast), then decode/decrypt off-main.
        Task { @MainActor [weak self] in
            defer { self?.inFlightIncomingData.withLock { $0 = max(0, $0 - 1) } }
            guard let self else { return }
            guard self.session === session else { return }

            let snapshot = self.makeIncomingSecuritySnapshot(for: peerID)

            // What arrived lives only in this process until it is saved.
            UnfinishedWork.begin()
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
                UnfinishedWork.end()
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

        // Keep process renewal blocked while the received resource is decoded and handed to storage.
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

            // Always cleanup the claimed temp artifact (zip/data temp file).
            try? LANFileArchiver.cleanupTempArtifact(at: claimedURL)

            Task { @MainActor [weak service, peerDeviceBox] in
                defer { UnfinishedWork.end() }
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
