// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import CryptoKit
import Foundation
import Network

extension DirectConnectService {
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

    func sendItem(_ item: ClipboardItem, to peer: ManualPeer) async -> Bool {
        UnfinishedWork.begin()
        defer { UnfinishedWork.end() }
        guard let connection = connections[peer.ipAddress] else {
            await log.error("DirectConnect: No connection to \(peer.ipAddress)")
            return false
        }

        guard authenticatedConnections.contains(peer.ipAddress) else {
            await log.error("DirectConnect: Connection not authenticated for \(peer.ipAddress)")
            return false
        }

        let useSecurityMode = isSecurityModeEnabled
        let sessionKeys = sessionKeysByIP[peer.ipAddress]
        if useSecurityMode && sessionKeys == nil {
            await log.error("DirectConnect v3: Missing derived session keys for \(peer.ipAddress)")
            return false
        }

        let pasteboardTypeRaw = item.pasteboardType.rawValue
        let itemTypeRaw = item.itemType.rawValue
        let searchText = item.searchText
        let contentLength = item.contentLength
        let timestamp = item.timestamp
        let appName = item.appName
        let appVersion = currentAppVersionString()
        let tagMeta = exportTagMetadata(for: item)
        let inlineThreshold = inlinePayloadThresholdBytes
        let chunkSize = streamChunkSizeBytes
        let isFileURL = (item.pasteboardType == .fileURL)
        let filePaths: [String] = isFileURL ? (item.filePaths ?? []) : []
        let resolvedDataSnapshot = isFileURL ? Data() : (item.resolvedData() ?? item.data)
        let directProtocolVersion = directProtocolVersion
        let minimumSupportedDirectProtocolVersion = minimumSupportedDirectProtocolVersion
        let connectionId = ObjectIdentifier(connection)
        let registry = activeConnectionRegistry

        return await Self.sendItemOnIOQueue(
            queue: ioQueue,
            connection: connection,
            connectionId: connectionId,
            activeConnectionRegistry: registry,
            peer: peer,
            useSecurityMode: useSecurityMode,
            sessionKeys: sessionKeys,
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
        connectionId: ObjectIdentifier,
        activeConnectionRegistry: ActiveConnectionRegistry,
        peer: ManualPeer,
        useSecurityMode: Bool,
        sessionKeys: LANProtocolV3.DirectSessionKeys?,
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

                func wrapControlOrInline(
                    _ plaintext: Data,
                    kind: LANProtocolV3.DirectEnvelopeKind,
                    transferId: String
                ) throws -> DirectMessage {
                    if useSecurityMode {
                        guard let sessionKeys else { throw LANProtocolV3.CryptoError.invalidKeyMaterial }
                        guard let sequence = activeConnectionRegistry.nextSendSequence(id: connectionId, for: peer.ipAddress) else {
                            throw LANProtocolV3.CryptoError.encryptionFailed
                        }
                        let sealed = try LANProtocolV3.sealDirectEnvelope(
                            plaintext: plaintext,
                            key: sessionKeys.sendKey,
                            sessionId: sessionKeys.sessionId,
                            direction: sessionKeys.sendDirection,
                            kind: kind,
                            transferId: transferId,
                            sequence: sequence
                        )
                        return DirectMessage(
                            type: .data,
                            payload: sealed,
                            transferId: transferId,
                            kind: kind.rawValue,
                            sequence: sequence
                        )
                    } else {
                        return DirectMessage(type: .plainData, payload: plaintext, transferId: transferId, kind: kind.rawValue)
                    }
                }

                do {
                    let resolvedData = resolvedDataSnapshot
                    let shouldStream = isFileURL || resolvedData.count > inlineThreshold
                    var didFinish = false

                    if !shouldStream {
                        let transferId = UUID().uuidString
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
                        let message = try wrapControlOrInline(payloadData, kind: .inlineData, transferId: transferId)
                        let messageData = try JSONEncoder().encode(message)

                        sendFramed(messageData) { error in
                            if let error {
                                log.error("DirectConnect v3: Failed to send item: \(error)")
                                finishOnce(false, didFinish: &didFinish)
                                return
                            }
                            log.info("DirectConnect v3: Sent item to \(peer.ipAddress)")
                            finishOnce(true, didFinish: &didFinish)
                        }
                        return
                    }

                    // Streaming path (large payloads or file URLs) with per-chunk AEAD AAD & SHA-256 commitment (N06 / D08 / N08).
                    let transferId = UUID().uuidString
                    let role = isFileURL ? "archive" : "data"
                    let totalBytes: Int64
                    var archiveURL: URL?
                    var archiveFileHandle: FileHandle?

                    if isFileURL {
                        guard !filePaths.isEmpty else {
                            log.error("DirectConnect v3: No file paths to send to \(peer.ipAddress)")
                            finishOnce(false, didFinish: &didFinish)
                            return
                        }
                        let zipURL = try LANFileArchiver.createArchive(fromPaths: filePaths, transferId: "dc-\(transferId)")
                        archiveURL = zipURL
                        let attrs = try FileManager.default.attributesOfItem(atPath: zipURL.path)
                        totalBytes = (attrs[.size] as? NSNumber)?.int64Value ?? 0
                        archiveFileHandle = try FileHandle(forReadingFrom: zipURL)
                    } else {
                        totalBytes = Int64(resolvedData.count)
                    }

                    func cleanupAndFinish(_ success: Bool) {
                        try? archiveFileHandle?.close()
                        if let archiveURL {
                            try? LANFileArchiver.cleanupTempArtifact(at: archiveURL)
                        }
                        finishOnce(success, didFinish: &didFinish)
                    }

                    guard totalBytes >= 0, totalBytes <= StreamStore.maxStreamBytes else {
                        log.warn("DirectConnect v3: Rejected oversized transfer (\(totalBytes) bytes > limit \(StreamStore.maxStreamBytes))")
                        cleanupAndFinish(false)
                        return
                    }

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
                        protocolVersion: directProtocolVersion,
                        minimumSupportedProtocolVersion: minimumSupportedDirectProtocolVersion,
                        appVersion: appVersion
                    )

                    let startData = try JSONEncoder().encode(startPayload)
                    let startMessage = try wrapControlOrInline(startData, kind: .streamStart, transferId: transferId)
                    let startMessageData = try JSONEncoder().encode(startMessage)

                    sendFramed(startMessageData) { error in
                        if let error {
                            log.error("DirectConnect v3: Failed to send stream_start: \(error)")
                            cleanupAndFinish(false)
                            return
                        }

                        var seq: UInt32 = 0
                        var offset = 0
                        var sentBytes: Int64 = 0
                        var hasher = SHA256()

                        func nextPlainChunk() -> Data? {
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
                                do {
                                    let endPayload = DirectStreamEndPayload(
                                        kind: "stream_end",
                                        transferId: transferId,
                                        totalChunks: seq,
                                        totalBytes: sentBytes,
                                        sha256: Data(hasher.finalize())
                                    )
                                    let endData = try JSONEncoder().encode(endPayload)
                                    let endMessage = try wrapControlOrInline(endData, kind: .streamEnd, transferId: transferId)
                                    let endMessageData = try JSONEncoder().encode(endMessage)
                                    sendFramed(endMessageData) { error in
                                        if let error {
                                            log.error("DirectConnect v3: Failed to send stream_end: \(error)")
                                            cleanupAndFinish(false)
                                            return
                                        }
                                        log.info("DirectConnect v3: Sent streamed item to \(peer.ipAddress)")
                                        cleanupAndFinish(true)
                                    }
                                } catch {
                                    log.error("DirectConnect v3: Failed to encode stream_end: \(error)")
                                    cleanupAndFinish(false)
                                }
                                return
                            }

                            do {
                                hasher.update(data: plainChunk)
                                sentBytes += Int64(plainChunk.count)

                                let chunkPayload: Data
                                if useSecurityMode {
                                    guard let sessionKeys else { throw LANProtocolV3.CryptoError.invalidKeyMaterial }
                                    chunkPayload = try LANProtocolV3.sealDirectEnvelope(
                                        plaintext: plainChunk,
                                        key: sessionKeys.sendKey,
                                        sessionId: sessionKeys.sessionId,
                                        direction: sessionKeys.sendDirection,
                                        kind: .streamChunk,
                                        transferId: transferId,
                                        sequence: seq
                                    )
                                } else {
                                    chunkPayload = plainChunk
                                }

                                let frame = StreamChunkFrame.build(
                                    transferId: transferId,
                                    sequence: seq,
                                    isEncrypted: useSecurityMode,
                                    payload: chunkPayload
                                )

                                sendFramed(frame) { error in
                                    if let error {
                                        log.error("DirectConnect v3: Failed to send stream chunk \(seq): \(error)")
                                        cleanupAndFinish(false)
                                        return
                                    }
                                    seq &+= 1
                                    sendNextChunk()
                                }
                            } catch {
                                log.error("DirectConnect v3: Failed to encrypt/send stream chunk \(seq): \(error)")
                                cleanupAndFinish(false)
                            }
                        }

                        sendNextChunk()
                    }
                } catch {
                    log.error("DirectConnect v3: Failed to send item: \(error)")
                    continuationBox.value.resume(returning: false)
                }
            }
        }
    }

    func sendMessage(_ message: DirectMessage, to connection: NWConnection) {
        guard let messageData = try? JSONEncoder().encode(message) else { return }

        var length = UInt32(messageData.count).bigEndian
        let lengthData = Data(bytes: &length, count: 4)
        let fullData = lengthData + messageData

        connection.send(content: fullData, completion: .contentProcessed { error in
            if let error {
                log.error("DirectConnect: Failed to send message: \(error)")
            }
        })
    }
}
