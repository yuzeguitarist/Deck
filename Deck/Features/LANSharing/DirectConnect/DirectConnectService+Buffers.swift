// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import CryptoKit

extension DirectConnectService {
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


    nonisolated final class StreamStore: @unchecked Sendable {

        final class IncomingStreamState {
            let ipAddress: String
            let start: DirectStreamStartPayload
            let tempFileURL: URL
            let fileHandle: FileHandle
            let key: SymmetricKey?

            var receivedBytes: Int64 = 0
            var nextSequence: UInt32 = 0

            init(ipAddress: String, start: DirectStreamStartPayload, tempFileURL: URL, fileHandle: FileHandle, key: SymmetricKey?) {
                self.ipAddress = ipAddress
                self.start = start
                self.tempFileURL = tempFileURL
                self.fileHandle = fileHandle
                self.key = key
            }
        }

        private let lock = NSLock()
        private var streams: [String: IncomingStreamState] = [:]  // key = "ip|transferId"
        /// Transfers that failed validation; subsequent chunks for same ip|id are dropped silently.
        private var rejectedTransfers: Set<String> = []

        private func makeKey(ipAddress: String, transferId: String) -> String {
            "\(ipAddress)|\(transferId)"
        }

        func shouldSilentlyIgnoreChunk(ipAddress: String, transferId: String) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            return rejectedTransfers.contains(makeKey(ipAddress: ipAddress, transferId: transferId))
        }

        func begin(ipAddress: String, start: DirectStreamStartPayload, tempFileURL: URL, fileHandle: FileHandle, key: SymmetricKey?) {
            lock.lock()
            defer { lock.unlock() }

            let keyString = makeKey(ipAddress: ipAddress, transferId: start.transferId)
            rejectedTransfers.remove(keyString)

            if let existing = streams.removeValue(forKey: keyString) {
                try? existing.fileHandle.close()
                try? LANFileArchiver.cleanupTempArtifact(at: existing.tempFileURL)
            }

            streams[keyString] = IncomingStreamState(
                ipAddress: ipAddress,
                start: start,
                tempFileURL: tempFileURL,
                fileHandle: fileHandle,
                key: key
            )
        }

        /// Append one chunk. Returns an error message if the chunk is rejected (and the stream is dropped).
        func appendChunk(ipAddress: String, transferId: String, sequence: UInt32, isEncrypted: Bool, payload: Data) -> String? {
            lock.lock()
            defer { lock.unlock() }

            let keyString = makeKey(ipAddress: ipAddress, transferId: transferId)

            guard let state = streams[keyString] else {
                return "No active stream"
            }

            // Enforce in-order delivery.
            if sequence != state.nextSequence {
                dropStreamAndReject(keyString: keyString)
                return "Unexpected sequence (expected \(state.nextSequence), got \(sequence))"
            }

            if isEncrypted != state.start.isEncrypted {
                dropStreamAndReject(keyString: keyString)
                return "Encryption flag mismatch"
            }

            var chunk = payload
            if isEncrypted {
                guard let key = state.key else {
                    dropStreamAndReject(keyString: keyString)
                    return "Missing decryption key"
                }
                do {
                    let sealed = try AES.GCM.SealedBox(combined: payload)
                    chunk = try AES.GCM.open(sealed, using: key)
                } catch {
                    dropStreamAndReject(keyString: keyString)
                    return "Chunk decrypt failed: \(error)"
                }
            }

            state.fileHandle.write(chunk)
            state.receivedBytes += Int64(chunk.count)
            state.nextSequence &+= 1

            // Basic sanity: if we know expected bytes, don't allow runaway.
            if state.start.totalBytes > 0, state.receivedBytes > state.start.totalBytes + 1024 * 1024 {
                dropStreamAndReject(keyString: keyString)
                return "Received bytes exceed expected total"
            }

            return nil
        }

        struct FinishedStream: Sendable {
            let ipAddress: String
            let start: DirectStreamStartPayload
            let tempFileURL: URL
        }

        func finish(ipAddress: String, transferId: String) -> FinishedStream? {
            lock.lock()
            defer { lock.unlock() }

            let keyString = makeKey(ipAddress: ipAddress, transferId: transferId)
            rejectedTransfers.remove(keyString)
            guard let state = streams.removeValue(forKey: keyString) else { return nil }

            try? state.fileHandle.close()
            return FinishedStream(ipAddress: ipAddress, start: state.start, tempFileURL: state.tempFileURL)
        }

        func clear(ipAddress: String) {
            lock.lock()
            defer { lock.unlock() }

            let prefix = "\(ipAddress)|"
            let keys = streams.keys.filter { $0.hasPrefix(prefix) }
            for key in keys {
                dropStreamQuietly(keyString: key)
            }
            rejectedTransfers = Set(rejectedTransfers.filter { !$0.hasPrefix(prefix) })
        }

        /// Whether a transfer is being received.
        var hasActiveStreams: Bool {
            lock.lock()
            defer { lock.unlock() }
            return !streams.isEmpty
        }

        func clearAll() {
            lock.lock()
            defer { lock.unlock() }

            let keys = Array(streams.keys)
            for key in keys {
                dropStreamQuietly(keyString: key)
            }
            rejectedTransfers.removeAll()
        }

        private func dropStreamQuietly(keyString: String) {
            if let state = streams.removeValue(forKey: keyString) {
                try? state.fileHandle.close()
                try? LANFileArchiver.cleanupTempArtifact(at: state.tempFileURL)
            }
        }

        private func dropStreamAndReject(keyString: String) {
            rejectedTransfers.insert(keyString)
            if let state = streams.removeValue(forKey: keyString) {
                try? state.fileHandle.close()
                try? LANFileArchiver.cleanupTempArtifact(at: state.tempFileURL)
            }
        }
    }

nonisolated final class ActiveConnectionRegistry: @unchecked Sendable {
        private let lock = NSLock()
        private var ids: [String: ObjectIdentifier] = [:]

        func set(id: ObjectIdentifier, for ipAddress: String) {
            lock.lock()
            ids[ipAddress] = id
            lock.unlock()
        }

        func remove(for ipAddress: String) {
            lock.lock()
            ids.removeValue(forKey: ipAddress)
            lock.unlock()
        }

        func clearAll() {
            lock.lock()
            ids.removeAll()
            lock.unlock()
        }

        func isActive(id: ObjectIdentifier, for ipAddress: String) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            return ids[ipAddress] == id
        }
    }
}
