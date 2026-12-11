// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CryptoKit
import Foundation

extension DirectConnectService {
    nonisolated struct ActiveConnectionContext: Sendable {
        let connectionId: ObjectIdentifier
        let role: LANProtocolV3.DirectConnectRole
        let isSecurityModeEnabled: Bool
        let isAuthenticated: Bool
        let sessionKeys: LANProtocolV3.DirectSessionKeys?
        let peerDisplayName: String
    }

    // Receive buffer (handles TCP fragmentation)
    nonisolated private struct ReceiveBuffer {
        var data = Data()
        var readOffset = 0
    }

    struct BufferProcessResult {
        let messages: [Data]
        let overflowed: Bool
        let invalidLength: Bool
    }

    nonisolated final class ReceiveBufferStore: @unchecked Sendable {
        private let lock = NSLock()
        private var buffers: [String: ReceiveBuffer] = [:]
        private let maxMessageSize: Int
        private let maxBufferSize: Int

        init(maxMessageSize: Int, maxBufferSize: Int) {
            self.maxMessageSize = maxMessageSize
            self.maxBufferSize = maxBufferSize
        }

        func clear(for ipAddress: String) {
            lock.lock()
            buffers.removeValue(forKey: ipAddress)
            lock.unlock()
        }

        func clearAll() {
            lock.lock()
            buffers.removeAll()
            lock.unlock()
        }

        func append(_ data: Data, from ipAddress: String) -> BufferProcessResult {
            lock.lock()
            defer { lock.unlock() }

            var buffer = buffers[ipAddress] ?? ReceiveBuffer()
            let bufferedBytes = buffer.data.count - buffer.readOffset
            if data.count > maxBufferSize || bufferedBytes > maxBufferSize - data.count {
                buffers[ipAddress] = ReceiveBuffer()
                return BufferProcessResult(messages: [], overflowed: true, invalidLength: false)
            }
            buffer.data.append(data)

            var messages: [Data] = []
            messages.reserveCapacity(2)

            while buffer.data.count - buffer.readOffset >= 4 {
                let offset = buffer.readOffset
                let length = buffer.data.withUnsafeBytes { rawBuffer -> UInt32 in
                    let bytes = rawBuffer.bindMemory(to: UInt8.self)
                    return (UInt32(bytes[offset]) << 24)
                        | (UInt32(bytes[offset + 1]) << 16)
                        | (UInt32(bytes[offset + 2]) << 8)
                        | UInt32(bytes[offset + 3])
                }

                guard length > 0, length <= UInt32(maxMessageSize) else {
                    buffers[ipAddress] = ReceiveBuffer()
                    return BufferProcessResult(messages: [], overflowed: false, invalidLength: true)
                }

                guard buffer.data.count - buffer.readOffset >= 4 + Int(length) else {
                    break
                }

                let payloadStart = buffer.readOffset + 4
                let payloadEnd = payloadStart + Int(length)
                let payloadData = buffer.data.subdata(in: payloadStart..<payloadEnd)
                buffer.readOffset = payloadEnd
                messages.append(payloadData)
            }

            let compactThreshold = 64 * 1024
            if buffer.readOffset > 0 {
                if buffer.readOffset >= buffer.data.count {
                    buffer.data.removeAll(keepingCapacity: true)
                    buffer.readOffset = 0
                } else if buffer.readOffset > compactThreshold {
                    buffer.data.removeSubrange(0..<buffer.readOffset)
                    buffer.readOffset = 0
                }
            }

            buffers[ipAddress] = buffer
            return BufferProcessResult(messages: messages, overflowed: false, invalidLength: false)
        }
    }

    /// Bounded, integrity-checked incoming stream manager (N06 / D08 / N08 / N09).
    nonisolated final class StreamStore: @unchecked Sendable {
        static let maxStreamBytes: Int64 = 2 * 1024 * 1024 * 1024 // 2 GiB
        static let maxActiveStreams = 8
        static let maxStreamsPerIP = 2
        static let maxRejectedEntries = 256
        static let idleTimeoutSeconds: TimeInterval = 120

        final class IncomingStreamState {
            let ipAddress: String
            let start: DirectStreamStartPayload
            let tempFileURL: URL
            let fileHandle: FileHandle
            let requiresEncryption: Bool
            let sessionKeys: LANProtocolV3.DirectSessionKeys?
            let isSecureAuthenticated: Bool

            var receivedBytes: Int64 = 0
            var nextSequence: UInt32 = 0
            var hasher = SHA256()
            var lastActivityAt = Date()

            init(
                ipAddress: String,
                start: DirectStreamStartPayload,
                tempFileURL: URL,
                fileHandle: FileHandle,
                requiresEncryption: Bool,
                sessionKeys: LANProtocolV3.DirectSessionKeys?,
                isSecureAuthenticated: Bool
            ) {
                self.ipAddress = ipAddress
                self.start = start
                self.tempFileURL = tempFileURL
                self.fileHandle = fileHandle
                self.requiresEncryption = requiresEncryption
                self.sessionKeys = sessionKeys
                self.isSecureAuthenticated = isSecureAuthenticated
            }
        }

        struct FinishedStream: Sendable {
            let ipAddress: String
            let start: DirectStreamStartPayload
            let tempFileURL: URL
            /// Derived strictly from local security mode + verified mutual authentication, never peer claims (N05).
            let isSecureAuthenticated: Bool
        }

        enum FinishResult: Sendable {
            case success(FinishedStream)
            case failure(String)
        }

        private let lock = NSLock()
        private var streams: [String: IncomingStreamState] = [:]  // key = "ip|transferId"
        private var rejectedTransfers: Set<String> = []
        private var rejectedOrder: [String] = []

        private func makeKey(ipAddress: String, transferId: String) -> String {
            "\(ipAddress)|\(transferId)"
        }

        func shouldSilentlyIgnoreChunk(ipAddress: String, transferId: String) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            return rejectedTransfers.contains(makeKey(ipAddress: ipAddress, transferId: transferId))
        }

        /// Registers a new incoming stream, enforcing size bounds, concurrency caps, and idle eviction (N08 / N09).
        func begin(
            ipAddress: String,
            start: DirectStreamStartPayload,
            tempFileURL: URL,
            fileHandle: FileHandle,
            requiresEncryption: Bool,
            sessionKeys: LANProtocolV3.DirectSessionKeys?,
            isSecureAuthenticated: Bool
        ) -> String? {
            lock.lock()
            defer { lock.unlock() }

            sweepIdleStreamsLocked(now: Date())

            guard start.totalBytes >= 0, start.totalBytes <= Self.maxStreamBytes else {
                try? fileHandle.close()
                try? LANFileArchiver.cleanupTempArtifact(at: tempFileURL)
                return "Invalid stream totalBytes (\(start.totalBytes))"
            }

            if requiresEncryption && sessionKeys == nil {
                try? fileHandle.close()
                try? LANFileArchiver.cleanupTempArtifact(at: tempFileURL)
                return "Missing verified session keys for encrypted stream"
            }

            let keyString = makeKey(ipAddress: ipAddress, transferId: start.transferId)
            rejectedTransfers.remove(keyString)

            if let existing = streams.removeValue(forKey: keyString) {
                try? existing.fileHandle.close()
                try? LANFileArchiver.cleanupTempArtifact(at: existing.tempFileURL)
            }

            let streamsForIP = streams.values.filter { $0.ipAddress == ipAddress }.count
            guard streams.count < Self.maxActiveStreams, streamsForIP < Self.maxStreamsPerIP else {
                try? fileHandle.close()
                try? LANFileArchiver.cleanupTempArtifact(at: tempFileURL)
                return "Concurrent stream limit exceeded"
            }

            streams[keyString] = IncomingStreamState(
                ipAddress: ipAddress,
                start: start,
                tempFileURL: tempFileURL,
                fileHandle: fileHandle,
                requiresEncryption: requiresEncryption,
                sessionKeys: sessionKeys,
                isSecureAuthenticated: isSecureAuthenticated
            )
            return nil
        }

        /// Appends one chunk, verifying sequence, local encryption policy, AEAD AAD, and exact byte budget (N06 / N08).
        func appendChunk(ipAddress: String, transferId: String, sequence: UInt32, isEncrypted: Bool, payload: Data) -> String? {
            lock.lock()
            defer { lock.unlock() }

            let keyString = makeKey(ipAddress: ipAddress, transferId: transferId)
            guard let state = streams[keyString] else {
                return "No active stream"
            }

            guard sequence == state.nextSequence else {
                dropStreamAndRejectLocked(keyString: keyString)
                return "Unexpected sequence (expected \(state.nextSequence), got \(sequence))"
            }

            guard isEncrypted == state.requiresEncryption else {
                dropStreamAndRejectLocked(keyString: keyString)
                return "Encryption policy mismatch"
            }

            let plaintextChunk: Data
            if state.requiresEncryption {
                guard let keys = state.sessionKeys else {
                    dropStreamAndRejectLocked(keyString: keyString)
                    return "Missing session keys"
                }
                do {
                    plaintextChunk = try LANProtocolV3.openDirectEnvelope(
                        ciphertext: payload,
                        key: keys.receiveKey,
                        sessionId: keys.sessionId,
                        direction: keys.receiveDirection,
                        kind: .streamChunk,
                        transferId: transferId,
                        sequence: sequence
                    )
                } catch {
                    dropStreamAndRejectLocked(keyString: keyString)
                    return "Chunk AEAD verification failed"
                }
            } else {
                plaintextChunk = payload
            }

            // Overflow-safe exact byte cap (N08).
            let chunkCount = Int64(plaintextChunk.count)
            let remaining = state.start.totalBytes - state.receivedBytes
            guard chunkCount >= 0, chunkCount <= remaining else {
                dropStreamAndRejectLocked(keyString: keyString)
                return "Received bytes exceed declared stream totalBytes"
            }

            do {
                try state.fileHandle.write(contentsOf: plaintextChunk)
            } catch {
                dropStreamAndRejectLocked(keyString: keyString)
                return "Failed writing stream chunk to disk"
            }

            state.hasher.update(data: plaintextChunk)
            state.receivedBytes += chunkCount
            state.nextSequence &+= 1
            state.lastActivityAt = Date()
            return nil
        }

        /// Finalizes a stream and verifies exact chunk count, exact byte count, and SHA-256 digest (N06 / D08 / N08).
        func finish(ipAddress: String, end: DirectStreamEndPayload) -> FinishResult {
            lock.lock()
            defer { lock.unlock() }

            let keyString = makeKey(ipAddress: ipAddress, transferId: end.transferId)
            rejectedTransfers.remove(keyString)
            guard let state = streams.removeValue(forKey: keyString) else {
                return .failure("Unknown stream transfer \(end.transferId)")
            }

            try? state.fileHandle.close()

            guard state.nextSequence == end.totalChunks else {
                try? LANFileArchiver.cleanupTempArtifact(at: state.tempFileURL)
                return .failure("Chunk count mismatch (expected \(end.totalChunks), got \(state.nextSequence))")
            }

            guard state.receivedBytes == end.totalBytes,
                  state.receivedBytes == state.start.totalBytes else {
                try? LANFileArchiver.cleanupTempArtifact(at: state.tempFileURL)
                return .failure("Byte count mismatch (expected \(state.start.totalBytes)/\(end.totalBytes), got \(state.receivedBytes))")
            }

            let actualDigest = Data(state.hasher.finalize())
            guard end.sha256.count == 32,
                  LANProtocolV3.constantTimeEquals(actualDigest, end.sha256) else {
                try? LANFileArchiver.cleanupTempArtifact(at: state.tempFileURL)
                return .failure("Stream SHA-256 digest mismatch")
            }

            return .success(
                FinishedStream(
                    ipAddress: ipAddress,
                    start: state.start,
                    tempFileURL: state.tempFileURL,
                    isSecureAuthenticated: state.isSecureAuthenticated
                )
            )
        }

        func clear(ipAddress: String) {
            lock.lock()
            defer { lock.unlock() }

            let prefix = "\(ipAddress)|"
            for key in streams.keys.filter({ $0.hasPrefix(prefix) }) {
                dropStreamQuietlyLocked(keyString: key)
            }
            rejectedTransfers = Set(rejectedTransfers.filter { !$0.hasPrefix(prefix) })
            rejectedOrder.removeAll { $0.hasPrefix(prefix) }
        }

        /// Whether a transfer is being received.
        var hasActiveStreams: Bool {
            lock.lock()
            defer { lock.unlock() }
            sweepIdleStreamsLocked(now: Date())
            return !streams.isEmpty
        }

        func clearAll() {
            lock.lock()
            defer { lock.unlock() }

            for key in Array(streams.keys) {
                dropStreamQuietlyLocked(keyString: key)
            }
            rejectedTransfers.removeAll()
            rejectedOrder.removeAll()
        }

        func sweepIdleStreams(now: Date = Date()) {
            lock.lock()
            defer { lock.unlock() }
            sweepIdleStreamsLocked(now: now)
        }

        private func sweepIdleStreamsLocked(now: Date) {
            let cutoff = now.addingTimeInterval(-Self.idleTimeoutSeconds)
            let staleKeys = streams.compactMap { key, state in
                state.lastActivityAt < cutoff ? key : nil
            }
            for key in staleKeys {
                dropStreamQuietlyLocked(keyString: key)
            }
        }

        private func dropStreamQuietlyLocked(keyString: String) {
            if let state = streams.removeValue(forKey: keyString) {
                try? state.fileHandle.close()
                try? LANFileArchiver.cleanupTempArtifact(at: state.tempFileURL)
            }
        }

        private func dropStreamAndRejectLocked(keyString: String) {
            if rejectedTransfers.insert(keyString).inserted {
                rejectedOrder.append(keyString)
                if rejectedOrder.count > Self.maxRejectedEntries {
                    let evicted = rejectedOrder.removeFirst()
                    rejectedTransfers.remove(evicted)
                }
            }
            dropStreamQuietlyLocked(keyString: keyString)
        }
    }

    nonisolated final class ActiveConnectionRegistry: @unchecked Sendable {
        enum PreAuthBufferDecision: Sendable {
            case processImmediately(ActiveConnectionContext)
            case buffered
            case overflow
            case inactive
        }

        private static let maxPreAuthFrames = 16
        private static let maxPreAuthBytes = 4 * 1024 * 1024

        private struct Entry {
            var context: ActiveConnectionContext
            var nextSendSequence: UInt32 = 0
            var lastReceivedEnvelopeSequence: UInt32 = 0
            var preAuthFrames: [Data] = []
            var preAuthBytes: Int = 0
            var isDrainingPreAuth: Bool = false
        }

        private let lock = NSLock()
        private var entries: [String: Entry] = [:]

        func set(_ context: ActiveConnectionContext, for ipAddress: String) {
            lock.lock()
            entries[ipAddress] = Entry(context: context)
            lock.unlock()
        }

        /// Promotes an active connection to authenticated state while preserving any frames
        /// buffered on `ioQueue` during the MainActor handshake transition. Returns true when
        /// the caller should schedule a FIFO drain on `ioQueue`.
        func promoteToAuthenticated(_ context: ActiveConnectionContext, for ipAddress: String) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if var existing = entries[ipAddress], existing.context.connectionId == context.connectionId {
                existing.context = context
                let needsDrain = !existing.preAuthFrames.isEmpty && !existing.isDrainingPreAuth
                if needsDrain {
                    existing.isDrainingPreAuth = true
                }
                entries[ipAddress] = existing
                return needsDrain
            }
            entries[ipAddress] = Entry(context: context)
            return false
        }

        /// Buffers data/stream frames arriving on `ioQueue` before `MainActor` publishes
        /// authentication (or while earlier buffered frames are draining in wire order).
        func bufferIfAwaitingAuthOrDrain(_ frameData: Data, id: ObjectIdentifier, for ipAddress: String) -> PreAuthBufferDecision {
            lock.lock()
            defer { lock.unlock() }
            guard var entry = entries[ipAddress], entry.context.connectionId == id else {
                return .inactive
            }
            if entry.context.isAuthenticated && !entry.isDrainingPreAuth {
                return .processImmediately(entry.context)
            }
            guard entry.preAuthFrames.count < Self.maxPreAuthFrames,
                  entry.preAuthBytes + frameData.count <= Self.maxPreAuthBytes else {
                return .overflow
            }
            entry.preAuthFrames.append(frameData)
            entry.preAuthBytes += frameData.count
            entries[ipAddress] = entry
            return .buffered
        }

        func popNextDrainedPreAuthFrame(id: ObjectIdentifier, for ipAddress: String) -> Data? {
            lock.lock()
            defer { lock.unlock() }
            guard var entry = entries[ipAddress],
                  entry.context.connectionId == id,
                  entry.context.isAuthenticated else {
                return nil
            }
            if entry.preAuthFrames.isEmpty {
                entry.isDrainingPreAuth = false
                entries[ipAddress] = entry
                return nil
            }
            let frame = entry.preAuthFrames.removeFirst()
            entry.preAuthBytes = max(0, entry.preAuthBytes - frame.count)
            entries[ipAddress] = entry
            return frame
        }

        func remove(for ipAddress: String) {
            lock.lock()
            entries.removeValue(forKey: ipAddress)
            lock.unlock()
        }

        func clearAll() {
            lock.lock()
            entries.removeAll()
            lock.unlock()
        }

        func context(id: ObjectIdentifier, for ipAddress: String) -> ActiveConnectionContext? {
            lock.lock()
            defer { lock.unlock() }
            guard let entry = entries[ipAddress], entry.context.connectionId == id else { return nil }
            return entry.context
        }

        func isActive(id: ObjectIdentifier, for ipAddress: String) -> Bool {
            context(id: id, for: ipAddress) != nil
        }

        func nextSendSequence(id: ObjectIdentifier, for ipAddress: String) -> UInt32? {
            lock.lock()
            defer { lock.unlock() }
            guard var entry = entries[ipAddress],
                  entry.context.connectionId == id,
                  entry.nextSendSequence < UInt32.max else {
                return nil
            }
            entry.nextSendSequence += 1
            entries[ipAddress] = entry
            return entry.nextSendSequence
        }

        func acceptEnvelopeSequence(_ sequence: UInt32, id: ObjectIdentifier, for ipAddress: String) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            guard var entry = entries[ipAddress],
                  entry.context.connectionId == id,
                  sequence > entry.lastReceivedEnvelopeSequence else {
                return false
            }
            entry.lastReceivedEnvelopeSequence = sequence
            entries[ipAddress] = entry
            return true
        }
    }
}
