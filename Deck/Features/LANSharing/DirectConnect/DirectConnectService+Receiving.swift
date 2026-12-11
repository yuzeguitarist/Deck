// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import CryptoKit
import Foundation
import Network

extension DirectConnectService {
    // MARK: - Wire-Order Message Handling on ioQueue (N07)

    nonisolated func handleMessageData(_ data: Data, from ipAddress: String, connectionId: ObjectIdentifier) {
        handleMessageData(data, from: ipAddress, connectionId: connectionId, fromPreAuthDrain: false)
    }

    nonisolated func handleMessageData(
        _ data: Data,
        from ipAddress: String,
        connectionId: ObjectIdentifier,
        fromPreAuthDrain: Bool
    ) {
        guard var context = activeConnectionRegistry.context(id: connectionId, for: ipAddress) else { return }

        // 1) Binary v3 stream chunk frames processed synchronously on ioQueue in exact TCP wire order (N07).
        if let frame = StreamChunkFrame.parse(data) {
            if !fromPreAuthDrain {
                switch activeConnectionRegistry.bufferIfAwaitingAuthOrDrain(data, id: connectionId, for: ipAddress) {
                case .processImmediately(let latest):
                    context = latest
                case .buffered, .inactive:
                    return
                case .overflow:
                    Task { @MainActor [weak self] in
                        self?.rejectConnection(ipAddress)
                    }
                    return
                }
            }
            guard context.isAuthenticated else {
                Task { @MainActor [weak self] in
                    self?.rejectConnection(ipAddress)
                }
                return
            }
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
                let message = "DirectConnect v3: Dropped stream chunk (id=\(frame.transferId) seq=\(frame.sequence)) from \(ipAddress): \(errorMessage)"
                Task { @MainActor in
                    log.warn(message)
                }
            }
            return
        }

        guard let message = try? JSONDecoder().decode(DirectMessage.self, from: data) else {
            Task { @MainActor in
                log.warn("DirectConnect v3: Failed to decode message from \(ipAddress)")
            }
            return
        }

        switch message.type {
        case .challenge, .challengeResponse, .authSuccess, .authFailed:
            Task { @MainActor [weak self] in
                self?.handleHandshakeMessage(message, from: ipAddress, connectionId: connectionId)
            }

        case .data:
            if !fromPreAuthDrain {
                switch activeConnectionRegistry.bufferIfAwaitingAuthOrDrain(data, id: connectionId, for: ipAddress) {
                case .processImmediately(let latest):
                    context = latest
                case .buffered, .inactive:
                    return
                case .overflow:
                    Task { @MainActor [weak self] in
                        log.warn("DirectConnect v3: Pre-auth frame buffer overflow from \(ipAddress)")
                        self?.rejectConnection(ipAddress)
                    }
                    return
                }
            }
            // Encrypted data: strictly requires local Security Mode AND verified mutual authentication (N05).
            guard context.isSecurityModeEnabled, context.isAuthenticated, let sessionKeys = context.sessionKeys else {
                Task { @MainActor [weak self] in
                    log.warn("DirectConnect v3: Rejected .data frame from \(ipAddress) without secure authenticated session")
                    self?.rejectConnection(ipAddress)
                }
                return
            }
            guard let transferId = message.transferId,
                  let kindRaw = message.kind,
                  let kind = LANProtocolV3.DirectEnvelopeKind(rawValue: kindRaw),
                  let sequence = message.sequence,
                  sequence > 0 else {
                Task { @MainActor in
                    log.warn("DirectConnect v3: Missing AAD envelope metadata or sequence on .data from \(ipAddress)")
                }
                return
            }
            guard let plaintext = try? LANProtocolV3.openDirectEnvelope(
                ciphertext: message.payload,
                key: sessionKeys.receiveKey,
                sessionId: sessionKeys.sessionId,
                direction: sessionKeys.receiveDirection,
                kind: kind,
                transferId: transferId,
                sequence: sequence
            ) else {
                Task { @MainActor in
                    log.warn("DirectConnect v3: AEAD decryption failed from \(ipAddress)")
                }
                return
            }
            // Advance anti-replay sequence watermark strictly after AEAD verification succeeds.
            guard activeConnectionRegistry.acceptEnvelopeSequence(sequence, id: connectionId, for: ipAddress) else {
                Task { @MainActor in
                    log.warn("DirectConnect v3: Rejected replayed or out-of-order .data envelope (seq=\(sequence)) from \(ipAddress)")
                }
                return
            }
            handleVerifiedPayloadOnIOQueue(
                plaintext,
                declaredKind: kind,
                declaredTransferId: transferId,
                context: context,
                from: ipAddress
            )

        case .plainData:
            if !fromPreAuthDrain {
                switch activeConnectionRegistry.bufferIfAwaitingAuthOrDrain(data, id: connectionId, for: ipAddress) {
                case .processImmediately(let latest):
                    context = latest
                case .buffered, .inactive:
                    return
                case .overflow:
                    Task { @MainActor [weak self] in
                        log.warn("DirectConnect v3: Pre-auth frame buffer overflow from \(ipAddress)")
                        self?.rejectConnection(ipAddress)
                    }
                    return
                }
            }
            // Plaintext data: strictly forbidden when local Security Mode is enabled (N05).
            guard !context.isSecurityModeEnabled, !DeckUserDefaults.securityModeEnabled, context.isAuthenticated else {
                Task { @MainActor [weak self] in
                    log.warn("DirectConnect v3: Rejected .plainData frame from \(ipAddress) while security mode is enabled or unauthenticated")
                    self?.rejectConnection(ipAddress)
                }
                return
            }
            guard let transferId = message.transferId,
                  let kindRaw = message.kind,
                  let kind = LANProtocolV3.DirectEnvelopeKind(rawValue: kindRaw) else {
                Task { @MainActor in
                    log.warn("DirectConnect v3: Missing metadata on .plainData from \(ipAddress)")
                }
                return
            }
            handleVerifiedPayloadOnIOQueue(
                message.payload,
                declaredKind: kind,
                declaredTransferId: transferId,
                context: context,
                from: ipAddress
            )
        }
    }

    /// Processes decoded `stream_start` / `stream_end` synchronously on `ioQueue` so chunks can never race
    /// ahead of `stream_start` or after `stream_end` (N07).
    nonisolated private func handleVerifiedPayloadOnIOQueue(
        _ plaintext: Data,
        declaredKind: LANProtocolV3.DirectEnvelopeKind,
        declaredTransferId: String,
        context: ActiveConnectionContext,
        from ipAddress: String
    ) {
        switch declaredKind {
        case .streamStart:
            guard let start = try? JSONDecoder().decode(DirectStreamStartPayload.self, from: plaintext),
                  start.kind == "stream_start",
                  start.transferId == declaredTransferId,
                  LANProtocolV3.isProtocolCompatible(
                    remoteVersion: start.protocolVersion,
                    remoteMinimum: start.minimumSupportedProtocolVersion,
                    localVersion: LANProtocolV3.directConnectProtocolVersion,
                    localMinimum: LANProtocolV3.directConnectMinimumSupportedVersion
                  ) else {
                Task { @MainActor in
                    log.warn("DirectConnect v3: Rejected invalid or incompatible stream_start from \(ipAddress)")
                }
                return
            }

            // Never accept raw fileURL payloads outside archive role (N12).
            if start.role == "data", PasteboardType(start.type) == .fileURL {
                Task { @MainActor in
                    log.warn("DirectConnect v3: Rejected non-archive fileURL stream from \(ipAddress)")
                }
                return
            }
            guard start.role == "archive" || start.role == "data" else { return }

            do {
                let fileName = (start.role == "archive") ? "payload.zip" : "payload.bin"
                let tempURL = try LANFileArchiver.writeTempFile(Data(), transferId: "dc-\(start.transferId)", fileName: fileName)
                let fileHandle = try FileHandle(forWritingTo: tempURL)
                fileHandle.seekToEndOfFile()

                let isSecureAuthenticated = context.isSecurityModeEnabled && context.isAuthenticated && context.sessionKeys != nil
                if let errorMessage = streamStore.begin(
                    ipAddress: ipAddress,
                    start: start,
                    tempFileURL: tempURL,
                    fileHandle: fileHandle,
                    requiresEncryption: context.isSecurityModeEnabled,
                    sessionKeys: context.sessionKeys,
                    isSecureAuthenticated: isSecureAuthenticated
                ) {
                    Task { @MainActor in
                        log.warn("DirectConnect v3: Rejected stream_start \(start.transferId) from \(ipAddress): \(errorMessage)")
                    }
                    return
                }

                let protoVer = start.protocolVersion
                let minVer = start.minimumSupportedProtocolVersion
                let appVer = start.appVersion
                Task { @MainActor [weak self] in
                    self?.updatePeerProtocolMetadata(
                        for: ipAddress,
                        protocolVersion: protoVer,
                        minimumSupportedProtocolVersion: minVer,
                        appVersion: appVer
                    )
                    log.info("DirectConnect v3: stream_start (id=\(start.transferId), role=\(start.role), bytes=\(start.totalBytes)) from \(context.peerDisplayName)")
                }
            } catch {
                Task { @MainActor in
                    log.error("DirectConnect v3: Failed to init incoming stream \(start.transferId): \(error)")
                }
            }

        case .streamEnd:
            guard let end = try? JSONDecoder().decode(DirectStreamEndPayload.self, from: plaintext),
                  end.kind == "stream_end",
                  end.transferId == declaredTransferId else {
                Task { @MainActor in
                    log.warn("DirectConnect v3: Rejected malformed stream_end from \(ipAddress)")
                }
                return
            }

            switch streamStore.finish(ipAddress: ipAddress, end: end) {
            case .failure(let reason):
                Task { @MainActor in
                    log.warn("DirectConnect v3: Rejected stream_end \(end.transferId) from \(ipAddress): \(reason)")
                }
            case .success(let finished):
                Task { @MainActor [weak self] in
                    guard let self else {
                        try? LANFileArchiver.cleanupTempArtifact(at: finished.tempFileURL)
                        return
                    }
                    self.handleFinishedStreamOnMain(finished, from: ipAddress)
                }
            }

        case .inlineData:
            guard let payload = try? JSONDecoder().decode(DirectTransferPayload.self, from: plaintext),
                  LANProtocolV3.isProtocolCompatible(
                    remoteVersion: payload.protocolVersion,
                    remoteMinimum: payload.minimumSupportedProtocolVersion,
                    localVersion: LANProtocolV3.directConnectProtocolVersion,
                    localMinimum: LANProtocolV3.directConnectMinimumSupportedVersion
                  ) else {
                Task { @MainActor in
                    log.warn("DirectConnect v3: Rejected invalid or incompatible inline payload from \(ipAddress)")
                }
                return
            }
            // Reject raw fileURL payloads on inline path (N12).
            guard PasteboardType(payload.type) != .fileURL else {
                Task { @MainActor in
                    log.warn("DirectConnect v3: Rejected inline fileURL payload from \(ipAddress)")
                }
                return
            }

            let isSecureAuthenticated = context.isSecurityModeEnabled && context.isAuthenticated && context.sessionKeys != nil
            Task { @MainActor [weak self] in
                self?.handleInlineTransferPayload(payload, isSecureAuthenticated: isSecureAuthenticated, from: ipAddress)
            }

        case .streamChunk:
            break
        }
    }

    // MARK: - Handshake Dispatch (MainActor)

    private func handleHandshakeMessage(_ message: DirectMessage, from ipAddress: String, connectionId: ObjectIdentifier) {
        guard connectionIdentifiers[ipAddress] == connectionId else { return }

        switch message.type {
        case .challenge:
            guard isSecurityModeEnabled else {
                log.warn("DirectConnect v3: Received challenge from \(ipAddress) while security mode is disabled; closing.")
                rejectConnection(ipAddress)
                return
            }
            handleChallenge(message.payload, from: ipAddress)

        case .challengeResponse:
            guard isSecurityModeEnabled else {
                log.warn("DirectConnect v3: Received challengeResponse from \(ipAddress) while security mode is disabled; closing.")
                rejectConnection(ipAddress)
                return
            }
            handleChallengeResponse(message.payload, from: ipAddress)

        case .authSuccess:
            guard isSecurityModeEnabled else {
                log.warn("DirectConnect v3: Received authSuccess from \(ipAddress) while security mode is disabled; closing.")
                rejectConnection(ipAddress)
                return
            }
            handleAuthSuccess(message.payload, from: ipAddress)

        case .authFailed:
            log.warn("DirectConnect v3: Authentication rejected by \(ipAddress)")
            if let connection = connections[ipAddress] {
                connection.cancel()
            }

        case .data, .plainData:
            break
        }
    }

    // MARK: - Inline Delivery

    private func handleInlineTransferPayload(
        _ payload: DirectTransferPayload,
        isSecureAuthenticated: Bool,
        from ipAddress: String
    ) {
        guard DeckUserDefaults.lanSharingEnabled,
              isSecurityModeEnabled == isSecureAuthenticated,
              let peer = manualPeers.first(where: { $0.ipAddress == ipAddress }) else { return }

        updatePeerProtocolMetadata(
            for: ipAddress,
            protocolVersion: payload.protocolVersion,
            minimumSupportedProtocolVersion: payload.minimumSupportedProtocolVersion,
            appVersion: payload.appVersion
        )

        let pasteboardType = PasteboardType(payload.type)
        let appName = payload.appName.isEmpty ? "Deck Share" : payload.appName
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

        if isSecureAuthenticated {
            if let tagName = payload.tagName, !tagName.isEmpty,
               let tagColor = payload.tagColor, !tagColor.isEmpty {
                item.tagId = ensureTagExistsAndReturnId(name: tagName, colorHex: tagColor)
            }
            onDataReceived?(item, peer)
            log.info("DirectConnect v3: Received authenticated item from \(peer.displayName)")
            return
        }

        let preview = generatePreview(for: item, searchText: payload.searchText, byteCount: payload.data.count)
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
                if accepted && !self.isSecurityModeEnabled && DeckUserDefaults.lanSharingEnabled {
                    if let tagName = payload.tagName, !tagName.isEmpty,
                       let tagColor = payload.tagColor, !tagColor.isEmpty {
                        item.tagId = self.ensureTagExistsAndReturnId(name: tagName, colorHex: tagColor)
                    }
                    self.onDataReceived?(item, peer)
                    log.info("DirectConnect v3: Accepted item from \(peer.displayName)")
                } else {
                    log.info("DirectConnect v3: Rejected item from \(peer.displayName)")
                }
            }
        } else {
            log.warn("DirectConnect v3: Confirmation handler missing; rejecting item from \(peer.displayName)")
        }
    }

    // MARK: - Completed Stream Delivery (Deferred Extraction Before Confirmation, N11)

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
    }

    private enum ProcessCompletedStreamResult: Sendable {
        case success(ProcessedIncomingItem)
        case failure(String)
    }

    private func handleFinishedStreamOnMain(_ finished: StreamStore.FinishedStream, from ipAddress: String) {
        guard DeckUserDefaults.lanSharingEnabled,
              isSecurityModeEnabled == finished.isSecureAuthenticated,
              let peer = manualPeers.first(where: { $0.ipAddress == ipAddress }) else {
            try? LANFileArchiver.cleanupTempArtifact(at: finished.tempFileURL)
            return
        }

        // Security Mode + mutually authenticated: extract/load immediately and deliver.
        if finished.isSecureAuthenticated {
            extractAndDeliverStream(finished, from: peer)
            return
        }

        // Plaintext mode: NEVER extract archive into LANReceived before user clicks Accept (N11)!
        let previewItem = ClipboardItem(
            pasteboardType: PasteboardType(finished.start.type),
            data: Data(),
            previewData: nil,
            timestamp: finished.start.timestamp,
            appPath: "",
            appName: finished.start.appName.isEmpty ? "Deck Share" : finished.start.appName,
            searchText: finished.start.searchText,
            contentLength: finished.start.contentLength,
            tagId: -1,
            receivedFromLAN: true
        )
        let preview = generatePreview(
            for: previewItem,
            searchText: finished.start.searchText,
            byteCount: Int(min(finished.start.totalBytes, Int64(Int.max)))
        )
        let pendingReceive = PendingReceive(
            item: previewItem,
            fromIP: ipAddress,
            fromName: peer.displayName,
            preview: preview,
            timestamp: Date()
        )

        if let callback = onReceiveConfirmationNeeded {
            callback(pendingReceive) { [weak self] accepted in
                guard let self else {
                    try? LANFileArchiver.cleanupTempArtifact(at: finished.tempFileURL)
                    return
                }
                if accepted && !self.isSecurityModeEnabled && DeckUserDefaults.lanSharingEnabled {
                    self.extractAndDeliverStream(finished, from: peer)
                } else {
                    try? LANFileArchiver.cleanupTempArtifact(at: finished.tempFileURL)
                    log.info("DirectConnect v3: Rejected streamed item from \(peer.displayName) prior to extraction")
                }
            }
        } else {
            try? LANFileArchiver.cleanupTempArtifact(at: finished.tempFileURL)
            log.warn("DirectConnect v3: Confirmation handler missing; dropped unextracted stream from \(peer.displayName)")
        }
    }

    private func extractAndDeliverStream(_ finished: StreamStore.FinishedStream, from peer: ManualPeer) {
        let storagePath = DeckSQLManager.shared.getStorageDirectory()
        UnfinishedWork.begin()
        Self.extractAndDeliverStreamAsync(
            finished: finished,
            storagePath: storagePath,
            peer: peer,
            service: self
        )
    }

    private nonisolated static func extractAndDeliverStreamAsync(
        finished: StreamStore.FinishedStream,
        storagePath: String,
        peer: ManualPeer,
        service: DirectConnectService
    ) {
        DispatchQueue.global(qos: .userInitiated).async { [weak service] in
            let result = Self.processCompletedStream(state: finished, storagePath: storagePath)
            try? LANFileArchiver.cleanupTempArtifact(at: finished.tempFileURL)

            Task { @MainActor [weak service] in
                defer { UnfinishedWork.end() }
                guard let service else { return }
                switch result {
                case .failure(let message):
                    log.error("DirectConnect v3: Failed to process completed stream \(finished.start.transferId): \(message)")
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
                    if let tagName = processed.tagName, !tagName.isEmpty,
                       let tagColor = processed.tagColor, !tagColor.isEmpty {
                        item.tagId = service.ensureTagExistsAndReturnId(name: tagName, colorHex: tagColor)
                    }
                    service.onDataReceived?(item, peer)
                    log.info("DirectConnect v3: Delivered streamed item from \(peer.displayName)")
                }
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
                        type: PasteboardType.fileURL.rawValue,
                        itemType: start.itemType,
                        data: fileListData,
                        searchText: previewSearchText,
                        contentLength: max(start.contentLength, fileListData.count),
                        timestamp: start.timestamp,
                        appName: start.appName,
                        tagName: start.tagName,
                        tagColor: start.tagColor
                    )
                )

            case "data":
                guard PasteboardType(start.type) != .fileURL else {
                    return .failure("Rejected non-archive fileURL stream")
                }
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
                        tagColor: start.tagColor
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

    private func generatePreview(for item: ClipboardItem, searchText: String, byteCount: Int) -> String {
        switch item.itemType {
        case .text, .url, .color:
            if searchText.count > 100 {
                return String(searchText.prefix(100)) + "..."
            }
            return searchText

        case .image:
            if byteCount > 1024 * 1024 {
                return String(
                    format: NSLocalizedString("图片 (%@ MB)", comment: "Direct connect preview image size in MB"),
                    String(format: "%.1f", Double(byteCount) / 1024 / 1024)
                )
            } else if byteCount > 1024 {
                return String(
                    format: NSLocalizedString("图片 (%@ KB)", comment: "Direct connect preview image size in KB"),
                    String(format: "%.1f", Double(byteCount) / 1024)
                )
            } else {
                return String(
                    format: NSLocalizedString("图片 (%d 字节)", comment: "Direct connect preview image size in bytes"),
                    byteCount
                )
            }

        case .file:
            if let url = URL(string: searchText) {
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
}
