// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

/// One connection: begins with the handshake, then sends and receives sealed frames until it ends.
actor NearbyConnection {
    enum Role: Sendable {
        case caller(VaultKey)
        /// Who calls has to know one of these.
        case host([VaultKey])
    }

    /// Anybody around can connect. Until the first frame opens they get little time and little memory.
    private static let patience = Duration.seconds(5)
    private static let firstFrameLimit = 1024
    /// The longest message. Documents and reports are far shorter.
    static let messageLimit = 8 * 1024 * 1024
    /// What may wait to be sent, beside the message that `source` gave last.
    private static let queueLimit = 4 * 1024 * 1024

    nonisolated let way: NearbyWay
    /// Whether this side has begun the connection.
    nonisolated let isCaller: Bool
    private let channel: any ByteChannel
    private let profile: CryptoProfile
    /// Whether the other side has shown that it has the key.
    private var isTrusted = false
    private var session: NearbySession?
    private var outbox: Outbox
    private var inbox = Outbox.Inbox()
    private var isSending = false
    private var isWanted = false
    private var isClosed = false
    private var receipts: [UInt64] = []
    private static let receiptInterval = Duration.milliseconds(8)
    private var receiptTimer: DeliveryTimer?
    private var receiptPlace: Replica.Place?
    private var lastReceipt: ContinuousClock.Instant?
    /// Gives the next long message when there is nothing else to send. So there is never more than one
    /// of them in memory, however slow the connection is.
    private var source: (@Sendable () async -> (NearbyMessage, Outbox.Lane)?)?
    private(set) var lastActivity = ContinuousClock.now

    init(_ channel: any ByteChannel, profile: CryptoProfile, isCaller: Bool = false) {
        self.channel = channel
        self.isCaller = isCaller
        self.profile = profile
        way = channel.way
        outbox = Outbox(frameSize: channel.way == .network ? 64 * 1024 : 4 * 1024)
    }

    // MARK: Beginning

    /// Agrees on keys with the other side.
    ///
    /// - Parameter known: The secrets that this device keeps for others, at the moment when they are needed.
    func open(as role: Role, knowing known: @Sendable () async -> [NearbyHandshake.Known] = { [] }) async throws -> NearbyHandshake.Opened {
        Task { [weak self] in
            try? await Task.sleep(for: Self.patience)
            await self?.giveUpOnStranger()
        }
        do {
            let opened = switch role {
            case .caller(let key): try await call(key, known)
            case .host(let keys): try await answer(keys, known)
            }
            session = opened.session
            return opened
        } catch {
            close()
            throw error
        }
    }

    private func call(_ key: VaultKey, _ known: @Sendable () async -> [NearbyHandshake.Known]) async throws -> NearbyHandshake.Opened {
        let secrets = await known()
        let caller = try NearbyHandshake.Caller(key: key, profile: profile, known: secrets)
        try await channel.write(caller.call)
        let step = try caller.take(try await readStart())
        isTrusted = true
        switch step {
        case .opened(let opened): return opened
        case .agree(let agreeing):
            guard await known() == secrets else { throw HandshakeError.overtaken }
            try await channel.write(agreeing.offer)
            return try agreeing.finish(try await channel.read(agreeing.suite.acceptedLength))
        }
    }

    private func answer(_ keys: [VaultKey], _ known: @Sendable () async -> [NearbyHandshake.Known]) async throws -> NearbyHandshake.Opened {
        let host = try NearbyHandshake.Host(try await readStart(), keys: keys, profile: profile, known: await known())
        try await channel.write(host.answer)
        // Whoever recorded a call can say it again. Only the next message shows that the caller is there.
        if let opened = host.opened { return opened }
        let (accepted, opened) = try host.accept(try await channel.read(host.suite.offerLength))
        isTrusted = true
        try await channel.write(accepted)
        return opened
    }

    private func readStart() async throws -> Data {
        let start = try await channel.read(NearbyHandshake.startLength)
        return start + (try await channel.read(NearbyHandshake.length(start)))
    }

    private func giveUpOnStranger() {
        if !isTrusted { close() }
    }

    /// Stands for this connection and no other one.
    var transcript: Data? { session?.transcript }

    // MARK: Receiving

    /// The next message. While it is not asked for, the other side has to wait.
    func next() async throws -> NearbyMessage {
        do {
            while true {
                let length = try await channel.read(4).reduce(0) { $0 << 8 | Int($1) }
                let limit = isTrusted ? outbox.frameSize + 1 + (session?.overhead ?? 0) : Self.firstFrameLimit
                guard length <= limit else { throw SealError.malformed }
                let frame = try await channel.read(length)
                guard let plain = try session?.open(frame) else { throw ChannelError.closed }
                isTrusted = true
                lastActivity = .now
                guard let packed = try inbox.take(plain, limit: Self.messageLimit) else { continue }
                guard let message = Padding.unpack(packed, maxLength: Self.messageLimit) else { throw WireError.malformed }
                if let message = try NearbyMessage(decoding: message) { return message }
            }
        } catch {
            close()
            throw error
        }
    }

    // MARK: Sending

    /// Until the exchange begins, the other side waits for one message after the other. So until then every
    /// message goes in the first lane: in the order in which it was posted, and before anything that comes later.
    ///
    /// - Parameter slot: See `Outbox.append`.
    func post(_ message: NearbyMessage, slot: String? = nil) throws {
        guard session != nil, !isClosed, outbox.size < Self.queueLimit else { throw ChannelError.closed }
        if case .stored(let versions, nil) = message {
            guard (1...LiveCopies.limit).contains(versions.count) else { throw WireError.malformed }
            if receipts.count + versions.count > LiveCopies.limit { sendReceipts() }
            for version in versions where !receipts.contains(version) { receipts.append(version) }
            if receipts.count == LiveCopies.limit { return sendReceipts() }
            if receiptTimer == nil {
                receiptTimer = DeliveryTimer { [weak self] in await self?.sendReceipts() }
            }
            if receiptTimer?.due == nil { receiptTimer?.schedule(.now + Self.receiptInterval) }
            return
        }
        try enqueue(message, slot: slot)
    }

    private func takeReceipts(at now: ContinuousClock.Instant = .now) -> NearbyMessage {
        receiptTimer?.schedule(nil)
        lastReceipt = now
        defer {
            receipts = []
            receiptPlace = nil
        }
        return .stored(receipts, place: receiptPlace)
    }

    /// One encrypted frame for a burst. The first receipt sets the deadline.
    private func sendReceipts() {
        guard !isClosed, !receipts.isEmpty else { return }
        // A receipt alone is optional. A checkpoint already taken from the exchange is not.
        let send = receiptPlace != nil || outbox.size < Self.queueLimit
        let message = takeReceipts()
        if send { try? enqueue(message, slot: nil) }
    }

    private func enqueue(_ message: NearbyMessage, slot: String?) throws {
        let packed = Padding.pack(try message.encoded(), compressing: message.isCompressible)
        guard packed.count <= Self.messageLimit else { throw SealError.malformed }
        outbox.append(packed, source == nil ? .short : .lane(for: packed.count), slot: slot)
        wake()
    }

    enum DeliveryCancel: Error { case superseded }

    private struct Letter {
        let slot: String?
        let continuation: CheckedContinuation<Void, any Error>
        var timeout: Task<Void, Never>?
    }
    private var letters: [UInt64: Letter] = [:]
    private var letterCount: UInt64 = 0

    /// Sends a message and waits until the other side has it. A newer report about the same thing takes
    /// its place, which counts as well.
    func deliver(_ message: RelayMessage) async throws {
        let slot: String? = switch message.body {
        case .report(let report): "report " + report.request
        case .desk: "desk"
        default: nil
        }
        letterCount += 1
        let number = letterCount
        if let slot {
            for (number, letter) in letters where letter.slot == slot { take(number)?.resume() }
        }
        try await withCheckedThrowingContinuation { continuation in
            let timer = Task {
                try? await Task.sleep(for: way == .network ? .seconds(4) : .seconds(15))
                guard !Task.isCancelled else { return }
                take(number)?.resume(throwing: ChannelError.stuck)
            }
            letters[number] = Letter(slot: slot, continuation: continuation, timeout: timer)
            do { try post(.relay(number: number, message), slot: slot) } catch { take(number)?.resume(throwing: error) }
        }
    }

    /// Sends a keyboard payload and waits for receipt, coalescing queued updates in `slot`.
    func deliverKeyboard(_ payload: Data, slot: String, patience: Duration? = nil) async throws {
        try Task.checkCancellation()
        letterCount += 1
        let number = letterCount
        for (old, letter) in letters where letter.slot == slot { take(old)?.resume(throwing: DeliveryCancel.superseded) }
        let wait = patience ?? (way == .network ? .seconds(4) : .seconds(15))
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                let timer = Task {
                    try? await Task.sleep(for: wait)
                    guard !Task.isCancelled else { return }
                    take(number)?.resume(throwing: ChannelError.stuck)
                }
                letters[number] = Letter(slot: slot, continuation: continuation, timeout: timer)
                do { try post(.keyboard(number: number, payload), slot: slot) } catch { take(number)?.resume(throwing: error) }
            }
        } onCancel: {
            Task { await self.cancelLetter(number) }
        }
    }

    private func cancelLetter(_ number: UInt64) {
        take(number)?.resume(throwing: CancellationError())
    }

    func wasReceived(_ number: UInt64) { take(number)?.resume() }

    private func take(_ number: UInt64) -> CheckedContinuation<Void, any Error>? {
        guard let letter = letters.removeValue(forKey: number) else { return nil }
        letter.timeout?.cancel()
        return letter.continuation
    }

    /// Begins the exchange. From now on a short message goes before long ones that wait.
    func setSource(_ source: (@Sendable () async -> (NearbyMessage, Outbox.Lane)?)?) {
        // `close` has let go of the source for good. One that came later would keep the connection alive.
        guard !isClosed else { return }
        self.source = source
        wake()
    }

    /// Looks for something to send.
    func wake() {
        isWanted = true
        guard !isSending, session != nil, !isClosed else { return }
        isSending = true
        Task { await drain() }
    }

    private func drain() async {
        while !isClosed, let content = await nextContent() {
            do {
                guard let frame = try session?.seal(content) else { break }
                try await channel.write(withUnsafeBytes(of: UInt32(frame.count).bigEndian) { Data($0) } + frame)
                lastActivity = .now
            } catch {
                close()
            }
        }
        isSending = false
    }

    /// Send the first reply immediately. During a burst retain only an empty
    /// checkpoint, until the receipt deadline or a page covering that same prefix.
    func returning(_ next: NearbyMessage, at now: ContinuousClock.Instant = .now) -> NearbyMessage? {
        guard !receipts.isEmpty, case .documents(let documents, let place?) = next else { return next }
        if let before = receiptPlace, before.run != place.run || before.upTo > place.upTo || before.last > place.last {
            sendReceipts()
            return next
        }
        receiptPlace = documents.isEmpty ? place : nil
        guard documents.isEmpty else { return next }
        if let lastReceipt, now < lastReceipt + Self.receiptInterval { return nil }
        return takeReceipts(at: now)
    }

    private func nextContent() async -> Data? {
        while true {
            if let content = outbox.next() { return content }
            isWanted = false
            if let source, let (next, lane) = await source() {
                guard let message = returning(next) else { continue }
                let packed = (try? message.encoded()).map { Padding.pack($0, compressing: message.isCompressible) }
                if let packed, packed.count <= Self.messageLimit { outbox.append(packed, lane) }
                continue
            }
            if outbox.size == 0, !isWanted { return nil }
        }
    }

    /// Whether nothing has been sent or received for a while, and nothing waits.
    func isQuiet(for interval: Duration = .seconds(5)) -> Bool {
        !isSending && receipts.isEmpty && outbox.size == 0 && lastActivity + interval < .now
    }

    // MARK: Ending

    func close() {
        guard !isClosed else { return }
        isClosed = true
        receiptTimer = nil
        receiptPlace = nil
        receipts.removeAll()
        source = nil
        channel.close()
        for number in Array(letters.keys) { take(number)?.resume(throwing: ChannelError.closed) }
    }
}
