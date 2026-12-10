// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
@preconcurrency import MultipeerConnectivity
import CryptoKit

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
        activeOutgoingSends += 1
        defer { activeOutgoingSends = max(0, activeOutgoingSends - 1) }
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
}
