// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CryptoKit
import Foundation
@preconcurrency import MultipeerConnectivity

extension MultipeerService {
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
        activeOutgoingSends += 1
        defer { activeOutgoingSends = max(0, activeOutgoingSends - 1) }
        guard peer.isProtocolCompatible, let session = ensureSession() else { return false }

        let needsVerification = DeckUserDefaults.securityModeEnabled || peer.isSecurityModeEnabled
        if needsVerification && peerSessionKeys[peer.id] == nil {
            let success = await establishSecureConnection(with: peer)
            guard success else {
                await log.error("Failed to establish secure v3 connection with \(peer.displayName)")
                return false
            }
        }

        let sessionKeys = peerSessionKeys[peer.id]
        if needsVerification && sessionKeys == nil {
            await log.error("Missing verified v3 session keys for \(peer.displayName)")
            return false
        }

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
        let filePaths: [String] = isFileURLPayload ? (item.filePaths ?? []) : []

        return await Self.sendItemPayloadAsync(
            session: session,
            payloadQueue: payloadQueue,
            sessionKeys: sessionKeys,
            replayTracker: replayTracker,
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
        activeOutgoingSends += 1
        defer { activeOutgoingSends = max(0, activeOutgoingSends - 1) }
        guard peer.isProtocolCompatible, let session = ensureSession() else { return false }

        let needsVerification = DeckUserDefaults.securityModeEnabled || peer.isSecurityModeEnabled
        if needsVerification && peerSessionKeys[peer.id] == nil {
            let success = await establishSecureConnection(with: peer)
            guard success else {
                await log.error("Failed to establish secure v3 connection with \(peer.displayName)")
                return false
            }
        }

        let sessionKeys = peerSessionKeys[peer.id]
        if needsVerification && sessionKeys == nil {
            await log.error("Missing verified v3 session keys for \(peer.displayName)")
            return false
        }

        let inlineThreshold = inlinePayloadThresholdBytes
        let requiresResource = items.contains { item in
            item.pasteboardType == .fileURL || item.contentLength > inlineThreshold
        }

        if requiresResource {
            await log.info("Group contains large items; sending individually with tag '\(tag.name)' to \(peer.displayName)")
            for item in items {
                let ok = await sendItemInternal(item, to: peer, tagOverride: tag)
                if !ok { return false }
            }
            return true
        }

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
            sessionKeys: sessionKeys,
            replayTracker: replayTracker,
            peerName: peerName,
            targetPeerID: targetPeerID,
            groupName: groupName,
            groupColor: groupColor,
            itemCount: itemCount,
            itemPayloadSnapshots: itemPayloadSnapshots
        )
    }

    private nonisolated static func encodeManifestWireData(
        _ manifest: MultipeerResourceManifestPayload,
        sessionKeys: LANProtocolV3.MultipeerSessionKeys?,
        replayTracker: ReplayTracker
    ) throws -> Data {
        let manifestJSON = try JSONEncoder().encode(manifest)
        if let sessionKeys {
            guard let sequence = replayTracker.nextSendSequence(for: sessionKeys.sessionId) else {
                throw LANProtocolV3.CryptoError.encryptionFailed
            }
            let ciphertext = try LANProtocolV3.sealMultipeerEnvelope(
                plaintext: manifestJSON,
                key: sessionKeys.sendKey,
                sessionId: sessionKeys.sessionId,
                direction: sessionKeys.sendDirection,
                kind: "resource_manifest",
                transferId: manifest.transferId,
                sequence: sequence
            )
            let envelope = MultipeerEncryptedEnvelope(
                v: LANProtocolV3.multipeerProtocolVersion,
                kind: "resource_manifest",
                transferId: manifest.transferId,
                sequence: sequence,
                ciphertext: ciphertext
            )
            return try JSONEncoder().encode(envelope)
        }
        return manifestJSON
    }

    private nonisolated static func sendItemPayloadAsync(
        session: MCSession,
        payloadQueue: DispatchQueue,
        sessionKeys: LANProtocolV3.MultipeerSessionKeys?,
        replayTracker: ReplayTracker,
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
                    let isEncrypted = sessionKeys != nil

                    // 1) File URLs -> always transfer as a zip archive; encrypt archive + manifest when sessionKeys are present (N23).
                    if pasteboardTypeRaw == PasteboardType.fileURL.rawValue {
                        guard !filePaths.isEmpty else {
                            log.warn("Multipeer: No file paths to send to \(peerName)")
                            continuation.resume(returning: false)
                            return
                        }

                        let transferId = UUID().uuidString
                        let plainArchiveURL = try LANFileArchiver.createArchive(fromPaths: filePaths, transferId: transferId)
                        let resourceToSendURL: URL
                        if let sessionKeys {
                            defer { try? LANFileArchiver.cleanupTempArtifact(at: plainArchiveURL) }
                            let attrs = try FileManager.default.attributesOfItem(atPath: plainArchiveURL.path)
                            let archiveSize = (attrs[.size] as? NSNumber)?.int64Value ?? 0
                            guard archiveSize >= 0, archiveSize <= MultipeerService.maxInMemoryEncryptedResourceBytes else {
                                log.warn("Multipeer: Encrypted archive (\(archiveSize) bytes) exceeds in-memory limit (\(MultipeerService.maxInMemoryEncryptedResourceBytes))")
                                continuation.resume(returning: false)
                                return
                            }
                            let archiveBytes = try Data(contentsOf: plainArchiveURL, options: [.mappedIfSafe])
                            let sealedArchive = try LANProtocolV3.sealMultipeerEnvelope(
                                plaintext: archiveBytes,
                                key: sessionKeys.sendKey,
                                sessionId: sessionKeys.sessionId,
                                direction: sessionKeys.sendDirection,
                                kind: "archive",
                                transferId: transferId,
                                sequence: 0
                            )
                            resourceToSendURL = try LANFileArchiver.writeTempFile(
                                sealedArchive,
                                transferId: transferId,
                                fileName: "payload.enc"
                            )
                        } else {
                            resourceToSendURL = plainArchiveURL
                        }

                        let manifest = MultipeerResourceManifestPayload(
                            transferId: transferId,
                            role: "archive",
                            pasteboardType: pasteboardTypeRaw,
                            itemType: itemTypeRaw,
                            searchText: searchText,
                            contentLength: contentLength,
                            timestamp: timestamp,
                            appName: appName,
                            isEncrypted: isEncrypted,
                            tagName: tagMeta?.name,
                            tagColor: tagMeta?.colorHex,
                            protocolVersion: LANProtocolV3.multipeerProtocolVersion
                        )

                        let manifestData = try encodeManifestWireData(manifest, sessionKeys: sessionKeys, replayTracker: replayTracker)
                        do {
                            try sessionBox.value.send(manifestData, toPeers: [targetPeerID.value], with: .reliable)
                        } catch {
                            try? LANFileArchiver.cleanupTempArtifact(at: resourceToSendURL)
                            throw error
                        }

                        guard sessionBox.value.sendResource(at: resourceToSendURL, withName: transferId, toPeer: targetPeerID.value, withCompletionHandler: { error in
                            try? LANFileArchiver.cleanupTempArtifact(at: resourceToSendURL)
                            if let error {
                                log.error("Multipeer: sendResource(archive) failed: \(error)")
                                continuation.resume(returning: false)
                                return
                            }
                            log.info("Sent file archive to \(peerName)")
                            continuation.resume(returning: true)
                        }) != nil else {
                            try? LANFileArchiver.cleanupTempArtifact(at: resourceToSendURL)
                            log.error("Multipeer: sendResource returned nil (archive)")
                            continuation.resume(returning: false)
                            return
                        }
                        return
                    }

                    // 2) Large non-file payloads -> resource transfer with encrypted manifest & data when sessionKeys are present (N23).
                    if dataSnapshot.count > inlineThreshold {
                        guard Int64(dataSnapshot.count) <= MultipeerService.maxInMemoryEncryptedResourceBytes else {
                            log.warn("Multipeer: Data resource (\(dataSnapshot.count) bytes) exceeds in-memory limit (\(MultipeerService.maxInMemoryEncryptedResourceBytes))")
                            continuation.resume(returning: false)
                            return
                        }
                        let transferId = UUID().uuidString
                        let wireBytes: Data
                        if let sessionKeys {
                            wireBytes = try LANProtocolV3.sealMultipeerEnvelope(
                                plaintext: dataSnapshot,
                                key: sessionKeys.sendKey,
                                sessionId: sessionKeys.sessionId,
                                direction: sessionKeys.sendDirection,
                                kind: "data",
                                transferId: transferId,
                                sequence: 0
                            )
                        } else {
                            wireBytes = dataSnapshot
                        }

                        let resourceURL = try LANFileArchiver.writeTempFile(wireBytes, transferId: transferId)
                        let manifest = MultipeerResourceManifestPayload(
                            transferId: transferId,
                            role: "data",
                            pasteboardType: pasteboardTypeRaw,
                            itemType: itemTypeRaw,
                            searchText: searchText,
                            contentLength: contentLength,
                            timestamp: timestamp,
                            appName: appName,
                            isEncrypted: isEncrypted,
                            tagName: tagMeta?.name,
                            tagColor: tagMeta?.colorHex,
                            protocolVersion: LANProtocolV3.multipeerProtocolVersion
                        )

                        let manifestData = try encodeManifestWireData(manifest, sessionKeys: sessionKeys, replayTracker: replayTracker)
                        do {
                            try sessionBox.value.send(manifestData, toPeers: [targetPeerID.value], with: .reliable)
                        } catch {
                            try? LANFileArchiver.cleanupTempArtifact(at: resourceURL)
                            throw error
                        }

                        guard sessionBox.value.sendResource(at: resourceURL, withName: transferId, toPeer: targetPeerID.value, withCompletionHandler: { error in
                            try? LANFileArchiver.cleanupTempArtifact(at: resourceURL)
                            if let error {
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

                    // 3) Small inline payload -> encrypt entire TransferPayload (including searchText & tags) when sessionKeys are present (N23).
                    let payload = TransferPayload(
                        type: pasteboardTypeRaw,
                        itemType: itemTypeRaw,
                        data: dataSnapshot,
                        searchText: searchText,
                        contentLength: contentLength,
                        timestamp: timestamp,
                        appName: appName,
                        tagName: tagMeta?.name,
                        tagColor: tagMeta?.colorHex,
                        protocolVersion: LANProtocolV3.multipeerProtocolVersion
                    )

                    let payloadJSON = try JSONEncoder().encode(payload)
                    let wireData: Data
                    if let sessionKeys {
                        guard let sequence = replayTracker.nextSendSequence(for: sessionKeys.sessionId) else {
                            throw LANProtocolV3.CryptoError.encryptionFailed
                        }
                        let transferId = UUID().uuidString
                        let ciphertext = try LANProtocolV3.sealMultipeerEnvelope(
                            plaintext: payloadJSON,
                            key: sessionKeys.sendKey,
                            sessionId: sessionKeys.sessionId,
                            direction: sessionKeys.sendDirection,
                            kind: "item",
                            transferId: transferId,
                            sequence: sequence
                        )
                        let envelope = MultipeerEncryptedEnvelope(
                            v: LANProtocolV3.multipeerProtocolVersion,
                            kind: "item",
                            transferId: transferId,
                            sequence: sequence,
                            ciphertext: ciphertext
                        )
                        wireData = try JSONEncoder().encode(envelope)
                    } else {
                        wireData = payloadJSON
                    }

                    try sessionBox.value.send(wireData, toPeers: [targetPeerID.value], with: .reliable)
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
        sessionKeys: LANProtocolV3.MultipeerSessionKeys?,
        replayTracker: ReplayTracker,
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
                do {
                    let groupPayload = GroupTransferPayload(
                        groupName: groupName,
                        groupColor: groupColor,
                        items: itemPayloadSnapshots,
                        protocolVersion: LANProtocolV3.multipeerProtocolVersion
                    )
                    let groupJSON = try JSONEncoder().encode(groupPayload)
                    let wireData: Data
                    if let sessionKeys {
                        guard let sequence = replayTracker.nextSendSequence(for: sessionKeys.sessionId) else {
                            throw LANProtocolV3.CryptoError.encryptionFailed
                        }
                        let transferId = UUID().uuidString
                        let ciphertext = try LANProtocolV3.sealMultipeerEnvelope(
                            plaintext: groupJSON,
                            key: sessionKeys.sendKey,
                            sessionId: sessionKeys.sessionId,
                            direction: sessionKeys.sendDirection,
                            kind: "group",
                            transferId: transferId,
                            sequence: sequence
                        )
                        let envelope = MultipeerEncryptedEnvelope(
                            v: LANProtocolV3.multipeerProtocolVersion,
                            kind: "group",
                            transferId: transferId,
                            sequence: sequence,
                            ciphertext: ciphertext
                        )
                        wireData = try JSONEncoder().encode(envelope)
                    } else {
                        wireData = groupJSON
                    }

                    try sessionBox.value.send(wireData, toPeers: [targetPeerID.value], with: .reliable)
                    log.info("Sent group '\(groupName)' with \(itemCount) items to \(peerName)")
                    continuation.resume(returning: true)
                } catch {
                    log.error("Failed to send group: \(error)")
                    continuation.resume(returning: false)
                }
            }
        }
    }
}
