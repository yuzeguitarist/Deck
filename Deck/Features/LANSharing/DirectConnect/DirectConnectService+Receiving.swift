// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import Network
import CryptoKit
import AppKit

extension DirectConnectService {
    // MARK: - Message Handling

    nonisolated func handleMessageData(_ data: Data, from ipAddress: String, connectionId: ObjectIdentifier) {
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

        // The item exists only in this process until it is saved.
        UnfinishedWork.begin()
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
            guard let service else {
                Task { @MainActor in UnfinishedWork.end() }
                return
            }

            let result = Self.processCompletedStream(state: state, storagePath: storagePath)

            // Always clean up temp artifact (zip/data file).
            try? LANFileArchiver.cleanupTempArtifact(at: state.tempFileURL)

            Task { @MainActor [weak service] in
                service?.handleProcessedStreamResult(result, end: end, peer: peer, ipAddress: ipAddress)
                UnfinishedWork.end()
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
}
