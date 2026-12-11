// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// One deckclip at Deck's socket. It proves itself, then sends requests; several can run at once, and
// each is answered by any number of events and one result. What still runs when it hangs up is
// cancelled.

import Foundation

nonisolated final class DeckClipConnection: @unchecked Sendable {
    private enum State {
        case expectingHello
        case expectingProof(DeckClipHandshake)
        case open(incoming: DeckClipFrameKey, outgoing: DeckClipFrameKey)
        case closed
    }

    private static let handshakePatience: DispatchTimeInterval = .seconds(5)
    /// A deckclip that reads nothing for this long is dropped.
    private static let writePatience = timeval(tv_sec: 15, tv_usec: 0)
    private static let maxRequests = 32
    private static let maxPendingWrites = 512
    private static let maxPendingWriteBytes = 16 * 1024 * 1024

    let peer: DeckClipPeer
    private let socket: Int32
    private let onClose: @Sendable (DeckClipConnection) -> Void

    // Everything below is used on `queue` alone.
    private let queue: DispatchQueue
    private var source: DispatchSourceRead?
    private var state = State.expectingHello
    private var buffer = DeckClipFrameBuffer()
    private var requests: [UInt64: Task<Void, Never>] = [:]
    private let pendingWritesLock = NSLock()
    private var pendingWrites = 0
    private var pendingWriteBytes = 0
    private var socketClosed = false

    init(socket: Int32, peer: DeckClipPeer, onClose: @escaping @Sendable (DeckClipConnection) -> Void) {
        self.socket = socket
        self.peer = peer
        self.onClose = onClose
        queue = DispatchQueue(label: "deck.deckclip.connection.\(peer.pid)", qos: .userInitiated)
    }

    func start() {
        var one: Int32 = 1
        setsockopt(socket, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        var patience = Self.writePatience
        setsockopt(socket, SOL_SOCKET, SO_SNDTIMEO, &patience, socklen_t(MemoryLayout<timeval>.size))

        let source = DispatchSource.makeReadSource(fileDescriptor: socket, queue: queue)
        source.setEventHandler { [weak self] in self?.read() }
        source.setCancelHandler { [socket] in Darwin.close(socket) }
        queue.async { [self] in
            self.source = source
            source.resume()
        }
        queue.asyncAfter(deadline: .now() + Self.handshakePatience) { [weak self] in
            guard let self else { return }
            if case .open = state { return }
            end()
        }
    }

    func close() {
        // Shut down the socket immediately so any blocked synchronous `Darwin.write` on `queue`
        // wakes up promptly instead of stalling behind writePatience (CLI-11).
        pendingWritesLock.withLock {
            if !socketClosed {
                _ = Darwin.shutdown(socket, SHUT_RDWR)
            }
        }
        queue.async { [self] in end() }
    }

    func send(_ message: [String: Any]) {
        guard JSONSerialization.isValidJSONObject(message),
              var body = try? JSONSerialization.data(withJSONObject: message) else {
            log.error("DeckClip: cannot encode outgoing message for \(peer.pid)")
            close()
            return
        }
        let requestID = message["id"] as? UInt64
        // Convert oversized request replies into a compact TOO_LARGE refusal BEFORE applying the
        // queued byte budget so clients receive the structured refusal instead of a disconnect.
        if body.count > DeckClipFrame.maxSize - DeckClipFrameKey.macSize {
            let refusal = DeckClipRefusal(code: "TOO_LARGE", message: "The answer is larger than deckclip can receive.")
            guard let requestID,
                  let fallback = try? JSONSerialization.data(withJSONObject: Self.reply(requestID, refusal: refusal)) else {
                log.error("DeckClip: closing connection for \(peer.pid) due to oversized event frame")
                close()
                return
            }
            body = fallback
        }
        let encodedBody = body
        let bodySize = encodedBody.count
        let accepted = pendingWritesLock.withLock { () -> Bool in
            guard !socketClosed,
                  pendingWrites < Self.maxPendingWrites,
                  pendingWriteBytes + bodySize <= Self.maxPendingWriteBytes else {
                return false
            }
            pendingWrites += 1
            pendingWriteBytes += bodySize
            return true
        }
        guard accepted else {
            // Terminate the stream promptly rather than silently dropping events for slow/backpressured clients (CLI-11).
            log.error("DeckClip: closing connection for \(peer.pid) due to send queue limit (count/bytes exceeded)")
            close()
            return
        }
        queue.async { [self] in
            pendingWritesLock.withLock {
                pendingWrites = max(0, pendingWrites - 1)
                pendingWriteBytes = max(0, pendingWriteBytes - bodySize)
            }
            writeEncodedBody(encodedBody, requestID: requestID)
        }
    }

    // MARK: - On the queue

    private func read() {
        var chunk = [UInt8](repeating: 0, count: 64 * 1024)
        let count = Darwin.read(socket, &chunk, chunk.count)
        guard count > 0 else {
            if count < 0, errno == EINTR || errno == EAGAIN { return }
            return end()
        }
        buffer.append(Data(chunk[..<count]))
        do {
            while source != nil, let frame = try buffer.next(limit: limit) {
                receive(frame)
            }
        } catch {
            log.error("DeckClip: bad frame from \(peer.pid): \(error)")
            end()
        }
    }

    private var limit: Int {
        if case .open = state { return DeckClipFrame.maxSize }
        return DeckClipFrame.maxHandshakeSize
    }

    private func receive(_ frame: Data) {
        switch state {
        case .expectingHello:
            guard let hello = Self.object(frame), hello["v"] as? Int == 2,
                  let nonce = (hello["nonce"] as? String).flatMap(Data.init(hexEncoded:)), nonce.count == DeckClipHandshake.nonceSize else {
                // The deckclip of an older Deck expects this answer, and shows its text.
                write(["type": "auth_err", "error": "Deck was updated. Start deckclip again."])
                return end()
            }
            let ours = DeckClipAuth.randomBytes(DeckClipHandshake.nonceSize)
            let handshake = DeckClipHandshake(token: DeckClipAuth.token, clientNonce: nonce, serverNonce: ours)
            let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
            write(["v": 2, "nonce": ours.hexEncoded, "proof": handshake.serverProof.hexEncoded, "app": version])
            state = .expectingProof(handshake)

        case .expectingProof(let handshake):
            guard let proof = (Self.object(frame)?["proof"] as? String).flatMap(Data.init(hexEncoded:)), handshake.clientIsGenuine(proof) else {
                log.error("DeckClip: \(peer.pid) does not know the token")
                return end()
            }
            let keys = handshake.frameKeys()
            state = .open(incoming: keys.client, outgoing: keys.server)
            write(["id": 0, "ok": true])

        case .open(var incoming, let outgoing):
            guard let body = incoming.open(frame) else {
                log.error("DeckClip: wrongly signed frame from \(peer.pid)")
                return end()
            }
            state = .open(incoming: incoming, outgoing: outgoing)
            guard let message = Self.object(body), let request = DeckClipRequest(message, connection: self) else { return end() }
            run(request)

        case .closed:
            break
        }
    }

    private func run(_ request: DeckClipRequest) {
        let id = request.requestID
        if request.command == "cancel" {
            Task { @MainActor in
                // Reject negative IDs before converting to UInt64 to avoid a deterministic crash (CLI-10).
                guard let other = request.integer("id"), other >= 0 else { return }
                let cancelID = UInt64(other)
                queue.async { [self] in requests[cancelID]?.cancel() }
            }
            return
        }
        guard requests[id] == nil, requests.count < Self.maxRequests else {
            return write(Self.reply(id, refusal: .badRequest("too many requests at once")))
        }
        requests[id] = Task { @MainActor in
            let reply: [String: Any]
            do {
                reply = ["id": id, "ok": true, "data": try await DeckClipCommands.run(request)]
            } catch let refusal as DeckClipRefusal {
                reply = Self.reply(id, refusal: refusal)
            } catch {
                let code = error is CancellationError || Task.isCancelled ? "CANCELLED" : "FAILED"
                reply = Self.reply(id, refusal: DeckClipRefusal(code: code, message: error.localizedDescription))
            }
            let boxed = UncheckedSendable(reply)
            queue.async { [self] in
                requests[id] = nil
                write(boxed.value)
            }
        }
    }

    private func write(_ message: [String: Any]) {
        guard source != nil else { return }
        guard JSONSerialization.isValidJSONObject(message), let body = try? JSONSerialization.data(withJSONObject: message) else {
            log.error("DeckClip: cannot encode a reply")
            return end()
        }
        writeEncodedBody(body, requestID: message["id"] as? UInt64)
    }

    private func writeEncodedBody(_ rawBody: Data, requestID: UInt64?) {
        guard source != nil else { return }
        var body = rawBody
        if case .open(let incoming, var outgoing) = state {
            if body.count > DeckClipFrame.maxSize - DeckClipFrameKey.macSize {
                let refusal = DeckClipRefusal(code: "TOO_LARGE", message: "The answer is larger than deckclip can receive.")
                guard let requestID,
                      let fallback = try? JSONSerialization.data(withJSONObject: Self.reply(requestID, refusal: refusal)) else {
                    log.error("DeckClip: closing connection for \(peer.pid) due to oversized event frame")
                    return end()
                }
                body = fallback
            }
            body = outgoing.sign(body) + body
            state = .open(incoming: incoming, outgoing: outgoing)
        }
        let frame = DeckClipFrame.header(length: body.count) + body
        let sent = frame.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let count = Darwin.write(socket, bytes.baseAddress! + offset, bytes.count - offset)
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { return false }
                offset += count
            }
            return true
        }
        if !sent { end() }
    }

    private func end() {
        guard let source else { return }
        pendingWritesLock.withLock { socketClosed = true }
        self.source = nil
        state = .closed
        for request in requests.values { request.cancel() }
        requests.removeAll()
        source.cancel()
        onClose(self)
    }

    private static func object(_ data: Data) -> [String: Any]? {
        try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    private static func reply(_ id: UInt64, refusal: DeckClipRefusal) -> [String: Any] {
        ["id": id, "ok": false, "error": ["code": refusal.code, "message": refusal.message]]
    }
}
