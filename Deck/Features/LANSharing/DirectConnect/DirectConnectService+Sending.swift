// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import Network
import CryptoKit
import AppKit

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


    func sendMessage(_ message: DirectMessage, to connection: NWConnection) {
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
}
