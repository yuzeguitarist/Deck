// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

/// Brings two replicas together over one connection, and the large data of clips to whoever asks for
/// it, from a file and into a file a slice at a time. The steps for documents are those of Spec/Direct.tla.
///
/// The other device says how far it has read the changes of this one and gets what came after that:
/// the newest first, then the rest in order, so that it can go on from there the next time. When there
/// are many, it first hears which versions there are and picks those that it does not have. Over
/// Bluetooth that is the difference between seconds and minutes for devices that also use iCloud.
actor Exchange {
    struct Limits: Sendable {
        /// Documents in one message, in bytes.
        var message: Int
        /// The largest document while there is another way for it.
        var document: Int
        /// The largest original of a clip.
        var blob: Int
        var part: Int
        /// How many changes are read at once, and how many bytes about.
        var pageCount = 200
        var pageSize = 1024 * 1024
        /// So few documents are sent without asking what is known.
        var unaskedCount = 8
        var unaskedSize = 16 * 1024
        /// With more changes than that the last ones go first.
        var longBacklog = 200
        var newestCount = 50
        /// How long the other device may send nothing of what it was asked for. It gives one original after another,
        /// so a request waits as long as parts of an earlier one come.
        var patience = Duration.seconds(20)

        static func of(_ way: NearbyWay) -> Limits {
            switch way {
            // Leave room for the message header and padding length inside the last frame.
            case .network: Limits(message: 256 * 1024, document: .max, blob: CloudBlobs.sizeLimit, part: 64 * 1024 - 32)
            // The largest keyboard picture fits. Send half a second of it at a time at 30 KB/s.
            case .bluetooth: Limits(message: 32 * 1024, document: 16 * 1024, blob: 8 * 1024 * 1024, part: 16 * 1024 - 32)
            }
        }
    }

    private let replica: Replica
    private let device: String
    private let connection: NearbyConnection
    private let limits: Limits
    private let original: @Sendable (String) async throws -> Original?
    /// Whether iCloud would bring a large document as well.
    private var hasOtherWay = false

    /// - Parameter device: The other one.
    init(
        _ replica: Replica, with device: String, over connection: NearbyConnection, limits: Limits? = nil,
        original: @escaping @Sendable (String) async throws -> Original?
    ) {
        self.replica = replica
        self.device = device
        self.connection = connection
        self.limits = limits ?? .of(connection.way)
        self.original = original
    }

    func setHasOtherWay(_ hasOtherWay: Bool) async {
        self.hasOtherWay = hasOtherWay
        if !hasOtherWay { await replay() }
    }

    private func expire() async {
        guard !Task.isCancelled else { return }
        grace = nil
        expired = true
        await replay()
    }

    private func replay() async {
        guard let skippedAfter, sent != nil else { return }
        grace?.cancel()
        grace = nil
        // A live page can pass a deferred document. Re-offer from the last whole prefix,
        // invalidating both the outstanding offer and a read that is still in flight.
        beginnings += 1
        sent = .whole(skippedAfter)
        self.skippedAfter = nil
        page = nil
        await changed()
    }

    // MARK: Sending documents

    /// What the other device got over this connection: everything up to `done`, and everything from
    /// `gap` to `live`.
    private struct Sent {
        var done: Int
        var gap: Int
        var live: Int

        /// Whether nothing is missing in between.
        var isWhole: Bool { done == gap }
        static func whole(_ end: Int) -> Sent { Sent(done: end, gap: end, live: end) }
    }

    private struct Page {
        let number: UInt64
        var entries: [(DocumentKey, Document)]
        let end: Int
        let place: Replica.Place?
        let isLive: Bool
        /// Whether the other device has said what it wants.
        var isReady = false
    }

    private var sent: Sent?
    private var page: Page?
    private var pages: UInt64 = 0
    /// Counts how often the other device said where to begin.
    private var beginnings = 0
    /// Changes that came from the other device over this connection, in the version that it has.
    private var heard: Set<Int> = []
    /// The last whole prefix before a page left something to iCloud.
    private var skippedAfter: Int?
    private var grace: Task<Void, Never>?
    private var expired = false
    private var needsConfirmation = false
    private var needsNews = false

    func changed() async {
        needsNews = true
        await connection.wake()
    }

    /// The other device wants to be told over this connection, beginning after this place.
    func begin(after place: Replica.Place?) async throws {
        halt()
        let mine = beginnings
        let (start, last) = (try await replica.resume(place), try await replica.lastSequence())
        guard mine == beginnings else { return }
        let first = last - start > limits.longBacklog ? last - limits.newestCount : start
        sent = Sent(done: start, gap: first, live: first)
        needsConfirmation = start == last
        await changed()
    }

    /// The other device goes to the background, and from now on says when it has everything.
    func askForConfirmation() async {
        guard sent != nil else { return }
        needsConfirmation = true
        await changed()
    }

    /// It is told over another connection now.
    func halt() {
        beginnings += 1
        (sent, page) = (nil, nil)
        grace?.cancel()
        grace = nil
        expired = false
        skippedAfter = nil
        needsConfirmation = false
    }

    /// The other device has said which documents of the last offer it does not have.
    func want(_ number: UInt64, _ bits: Data) async {
        guard var page, page.number == number, !page.isReady, bits.count * 8 >= page.entries.count else { return }
        let wanted = page.entries.enumerated().filter { bits[bits.startIndex + $0.offset / 8] & 1 << ($0.offset % 8) != 0 }.map(\.element)
        page.entries = hasOtherWay && !expired ? wanted.filter { $0.1.size <= limits.document } : wanted
        if page.entries.count < wanted.count, skippedAfter == nil {
            skippedAfter = sent?.done
            // Only our upload is known to work. Give small changes priority, then fill the gap
            // before a resting phone closes a quiet connection (CatchUp.tla, Expire).
            grace = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(1500))
                await self?.expire()
            }
        }
        page.isReady = true
        self.page = page
        await changed()
    }

    private func nextNews() async throws -> (NearbyMessage, Outbox.Lane)? {
        while let now = sent {
            if page?.isReady == true { return nextOfPage() }
            let mine = beginnings

            if page?.isLive != true {
                let news = try await replica.news(after: now.live, limit: limits.pageCount, size: limits.pageSize)
                guard mine == beginnings else { continue }
                // With something missing in between, the place would hide that for good. The confirmation then comes
                // with the last of it.
                if needsConfirmation, now.isWhole, skippedAfter == nil {
                    needsConfirmation = false
                    if news.end == now.live {
                        // Even a never-written replica can confirm the empty prefix once.
                        let place = news.place ?? Replica.Place(run: 0, last: 0, upTo: 0)
                        return (.documents([], place: place), .live)
                    }
                }
                if news.end > now.live {
                    let entries = news.entries.filter { !heard.contains($0.sequence) }.map { ($0.key, $0.document) }
                    // One question at a time. The answer wakes the connection.
                    guard isSmall(entries) else { return page == nil ? offer(entries, news, isLive: true) : nil }
                    heard.subtract(news.entries.map(\.sequence))
                    sent = now.isWhole ? .whole(news.end) : Sent(done: now.done, gap: now.gap, live: news.end)
                    if entries.isEmpty, !now.isWhole { continue }
                    return (.documents(entries, place: now.isWhole && skippedAfter == nil ? news.place : nil), .live)
                }
            }

            guard page == nil, now.done < now.live else { return nil }
            if !now.isWhole {
                let news = try await replica.news(after: now.done, through: now.gap, limit: limits.pageCount, size: limits.pageSize)
                guard mine == beginnings, page == nil else { continue }
                if !news.entries.isEmpty {
                    return offer(news.entries.filter { !heard.contains($0.sequence) }.map { ($0.key, $0.document) }, news, isLive: false)
                }
            }
            // Nothing is missing any more up to the newest. The place is asked for now, because it counts for
            // the state in which the file is now.
            let place = try await replica.place(upTo: now.live)
            guard mine == beginnings else { continue }
            sent = .whole(now.live)
            if let place, skippedAfter == nil { return (.documents([], place: place), .bulk) }
        }
        return nil
    }

    private func isSmall(_ entries: [(DocumentKey, Document)]) -> Bool {
        entries.count <= limits.unaskedCount && entries.reduce(0) { $0 + $1.1.size } <= limits.unaskedSize
    }

    private func offer(_ entries: [(DocumentKey, Document)], _ news: Replica.News, isLive: Bool) -> (NearbyMessage, Outbox.Lane)? {
        heard.subtract(news.entries.map(\.sequence))
        pages += 1
        page = Page(number: pages, entries: entries, end: news.end, place: news.place, isLive: isLive, isReady: entries.isEmpty)
        if entries.isEmpty { return nextOfPage() }
        return (.offer(number: pages, entries.map { Replica.digest($0.0, $0.1) }), .bulk)
    }

    /// The last message of a page says how far the other device has everything.
    private func nextOfPage() -> (NearbyMessage, Outbox.Lane)? {
        guard var page, let before = sent else { return nil }
        var size = 0
        let count = page.entries.prefix { entry in
            defer { size += entry.1.size }
            return size == 0 || size + entry.1.size <= limits.message
        }.count
        let part = Array(page.entries.prefix(count))
        page.entries.removeFirst(count)
        let lane = page.isLive ? Outbox.Lane.live : .bulk
        guard page.entries.isEmpty else {
            self.page = page
            return (.documents(part, place: nil), lane)
        }
        self.page = nil
        let isWhole = !page.isLive || before.isWhole
        sent = page.isLive
            ? before.isWhole ? .whole(page.end) : Sent(done: before.done, gap: before.gap, live: page.end)
            : Sent(done: page.end, gap: before.gap, live: before.live)
        return (.documents(part, place: isWhole && skippedAfter == nil ? page.place : nil), lane)
    }

    // MARK: Receiving documents

    private var known: Set<UInt64>?
    /// Once a document is rejected, later pages on this connection cannot close the gap.
    private var hasRejectedDocuments = false

    /// Answers an offer.
    func missing(_ digests: [UInt64]) async throws -> Data {
        if known == nil { known = try await replica.digests() }
        var bits = Data(count: (digests.count + 7) / 8)
        for (index, digest) in digests.enumerated() where known?.contains(digest) != true { bits[index / 8] |= 1 << (index % 8) }
        return bits
    }

    /// Only a whole, accepted prefix counts as caught up, including across split pages.
    func receive(
        _ documents: [(DocumentKey, Document)], place: Replica.Place?, now: Date = Date(), reporting: Bool = false
    ) async throws -> (changed: Bool, accepted: Replica.Place?, stored: [UInt64]) {
        let upTo = hasRejectedDocuments ? nil : place.map { (device, $0) }
        let result = try await replica.receive(documents, upTo: upTo, now: now)
        if !result.rejected.isEmpty { hasRejectedDocuments = true }
        heard.formUnion(result.heard)
        if known != nil {
            for (index, (key, document)) in documents.enumerated() where !result.rejected.contains(index) {
                known?.insert(Replica.digest(key, document))
            }
        }
        var stored: [UInt64] = []
        // A gap blocks the checkpoint. Each receipt names just one committed version.
        if reporting {
            for change in result.changes.suffix(LiveCopies.limit) where change.key.kind == .clip {
                guard let clip = Clip(id: change.key.id, change.after), clip.content.blob == nil else { continue }
                stored.append(Replica.digest(change.key, change.after))
            }
        }
        return (!result.changes.isEmpty || !result.heard.isEmpty, hasRejectedDocuments ? nil : place, stored)
    }

    // MARK: Large data

    private struct Delivery {
        let number: UInt64
        let reader: OriginalReader?
        var remaining: Range<Int>
    }

    private struct Download {
        let handle: FileHandle
        let file: URL?
        var length: Int
        let size: Int
        let digest: Data?
        let continuation: CheckedContinuation<Bool, Never>
        let progress: @Sendable (Int) -> Void
        /// When it was asked for, or when a part of it came last.
        var lastPart = ContinuousClock.now
        var timeout: Task<Void, Never>?
    }

    private static let mostRequests = 32

    private var requests: [(number: UInt64, blob: Replica.Blob, range: Range<Int>)] = []
    private var delivery: Delivery?
    private var preparing: (number: UInt64, task: Task<Void, Never>)?
    private var wasPart = false
    private var downloads: [UInt64: Download] = [:]
    private var downloadCount: UInt64 = 0
    private(set) var quality = SourceQuality()
    /// When a part of any download came last.
    private var lastPart = ContinuousClock.now
    private var isOver = false
    /// File stamps already verified against their clip's digest during this connection.
    private var verifiedSources: [Replica.Blob: Original.FileStamp] = [:]

    /// Asks the other device for the large data of a clip and appends it to `file`, from what the file has. The file
    /// keeps what came when the connection ends, and the next request goes on from there.
    ///
    /// - Parameters:
    ///   - size: What the clip says about it. Anything else is not taken.
    ///   - digest: Optional whole-content SHA-256 to verify once the file is complete.
    ///   - progress: Bytes that are in the file.
    /// - Returns: Whether the file is complete. Not when the other device does not have the data, when that is too
    ///   much for this way, or when the connection ends.
    func ask(
        for blob: Replica.Blob, size: Int, digest: Data? = nil, into file: URL, patience: Duration? = nil,
        progress: @escaping @Sendable (Int) -> Void = { _ in }
    ) async -> Bool {
        guard !isOver, size > 0, size <= limits.blob, let (openedHandle, openedLength) = try? Self.open(file, size: size) else { return false }
        var handle = openedHandle
        var length = openedLength
        if length == size {
            if let digest {
                try? handle.close()
                let verified = await Original.verifyDigest(ofFile: file, size: size, expected: digest)
                if verified == true { return true }
                guard verified == false else { return false }
                // Pre-existing file of matching length is corrupt; remove and re-fetch from byte 0.
                try? FileManager.default.removeItem(at: file)
                guard !isOver, !Task.isCancelled, let (freshHandle, freshLength) = try? Self.open(file, size: size), freshLength == 0 else {
                    return false
                }
                handle = freshHandle
                length = 0
            } else {
                try? handle.close()
                return true
            }
        }
        return await request(blob, length..<size, handle, file: file, digest: digest, patience: patience ?? limits.patience, progress: progress)
    }

    /// The caller owns the file and verifies the whole original after both writers close.
    func ask(
        for blob: Replica.Blob, range: Range<Int>, into file: URL, patience: Duration,
        progress: @escaping @Sendable (Int) -> Void
    ) async -> Bool {
        guard !isOver, !Task.isCancelled, !range.isEmpty, range.lowerBound >= 0, range.upperBound <= limits.blob,
            let handle = try? FileHandle(forWritingTo: file)
        else { return false }
        do { try handle.seek(toOffset: UInt64(range.lowerBound)) } catch {
            try? handle.close()
            return false
        }
        return await request(blob, range, handle, file: nil, digest: nil, patience: patience, progress: progress)
    }

    private func request(
        _ blob: Replica.Blob, _ range: Range<Int>, _ handle: FileHandle, file: URL?, digest: Data?, patience: Duration,
        progress: @escaping @Sendable (Int) -> Void
    ) async -> Bool {
        progress(range.lowerBound)
        downloadCount += 1
        let number = downloadCount
        let start = ContinuousClock.now
        let complete: Bool = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                downloads[number] = Download(
                    handle: handle, file: file, length: range.lowerBound, size: range.upperBound, digest: digest,
                    continuation: continuation, progress: progress)
                downloads[number]?.timeout = Task {
                    guard !Task.isCancelled else { return }
                    do { try await connection.post(.askForBlob(number: number, blob, range)) } catch { finish(number, false) }
                    while !Task.isCancelled, let mine = downloads[number]?.lastPart {
                        let last = max(mine, lastPart)
                        if last + patience < .now { return await giveUp(number) }
                        try? await Task.sleep(until: last + patience + .milliseconds(10))
                    }
                }
            }
        } onCancel: {
            Task { await giveUp(number) }
        }
        if !Task.isCancelled { quality.record(bytes: range.count, elapsed: start.duration(to: .now), complete: complete) }
        return complete
    }

    /// The file to append to, and how much it has. One that is longer than the data begins anew.
    private static func open(_ file: URL, size: Int) throws -> (FileHandle, Int) {
        if !FileManager.default.fileExists(atPath: file.path) {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: file.path, contents: nil)
        }
        let handle = try FileHandle(forUpdating: file)
        var length = Int(try handle.seekToEnd())
        if length > size {
            try handle.truncate(atOffset: 0)
            length = 0
        }
        return (handle, length)
    }

    private func giveUp(_ number: UInt64, discarding: Bool = false) async {
        guard downloads[number] != nil else { return }
        finish(number, false, discarding: discarding)
        try? await connection.post(.dropBlob(number: number))
    }

    /// - Parameter discarding: What came is not part of the data.
    private func finish(_ number: UInt64, _ isComplete: Bool, discarding: Bool = false) {
        guard let download = downloads.removeValue(forKey: number) else { return }
        download.timeout?.cancel()
        try? download.handle.synchronize()
        try? download.handle.close()
        if discarding, let file = download.file { try? FileManager.default.removeItem(at: file) }
        download.continuation.resume(returning: isComplete)
    }

    /// A part has come.
    func receive(_ part: Data, of number: UInt64) async {
        guard var download = downloads[number] else { return }
        lastPart = .now
        // It does not come, and what is in the file may not belong to what the other device has now.
        if part.isEmpty { return finish(number, false, discarding: download.length == 0 || download.digest == nil) }
        guard download.length + part.count <= download.size else { return await giveUp(number, discarding: true) }
        do {
            try download.handle.write(contentsOf: part)
        } catch {
            return await giveUp(number)
        }
        download.length += part.count
        download.lastPart = .now
        downloads[number] = download
        download.progress(download.length)
        if download.length == download.size {
            if let expected = download.digest, let file = download.file {
                guard let finished = downloads.removeValue(forKey: number) else { return }
                finished.timeout?.cancel()
                try? finished.handle.synchronize()
                try? finished.handle.close()
                let size = finished.size
                let continuation = finished.continuation
                Task {
                    let verified = await Original.verifyDigest(ofFile: file, size: size, expected: expected)
                    if verified == false { try? FileManager.default.removeItem(at: file) }
                    continuation.resume(returning: verified == true)
                }
                return
            }
            finish(number, true)
        }
    }

    func give(_ blob: Replica.Blob, number: UInt64, range: Range<Int>) {
        guard !isOver, requests.count < Self.mostRequests else { return }
        requests.append((number, blob, range))
        prepareNext()
    }

    func drop(_ number: UInt64) {
        requests.removeAll { $0.number == number }
        if delivery?.number == number { delivery = nil }
        if preparing?.number == number {
            preparing?.task.cancel()
            preparing = nil
        }
        prepareNext()
    }

    /// Opening and checking a whole file must leave the writer free for live copies.
    private func prepareNext() {
        guard !isOver, preparing == nil, delivery == nil, !requests.isEmpty else { return }
        let request = requests.removeFirst()
        let task = Task {
            let reader = await openVerifiedReader(for: request.blob)
            guard !Task.isCancelled, !isOver else { return }
            preparing = nil
            delivery = Delivery(number: request.number, reader: reader, remaining: request.range)
            await connection.wake()
        }
        preparing = (request.number, task)
    }

    /// One slice at a time is in memory.
    private func nextPart() -> NearbyMessage? {
        guard var current = delivery else { return nil }
        delivery = nil
        defer { prepareNext() }
        guard let reader = current.reader, current.remaining.upperBound <= reader.size else { return .blob(number: current.number, Data()) }
        let slice = current.remaining.prefix(limits.part)
        guard let part = try? reader.read(slice) else { return .blob(number: current.number, Data()) }
        current.remaining = slice.upperBound..<current.remaining.upperBound
        if !current.remaining.isEmpty { delivery = current }
        return .blob(number: current.number, part)
    }

    private func openVerifiedReader(for blob: Replica.Blob) async -> OriginalReader? {
        guard let layout = try? await replica.layout(of: blob), layout.size <= limits.blob,
            let original = try? await original(blob.id)
        else { return nil }
        enum Check { case ready(OriginalReader), wrongSize, needsHash }
        let check: Check = {
            guard let opened = try? OriginalReader(original), opened.size == layout.size else { return .wrongSize }
            guard layout.digest != nil else { return .ready(opened) }
            if let stamp = opened.fileStamp, verifiedSources[blob] == stamp { return .ready(opened) }
            return .needsHash
        }()
        switch check {
        case .ready(let reader): return reader
        case .wrongSize: return nil
        case .needsHash: break
        }
        guard let expected = layout.digest else { return nil }
        guard case .matched(let stamp) = try? await Original.verifyDigest(of: original, expectedSize: layout.size, expected: expected),
            let reopened = try? OriginalReader(original), reopened.size == layout.size, reopened.fileStamp == stamp
        else {
            verifiedSources.removeValue(forKey: blob)
            return nil
        }
        if let stamp {
            if verifiedSources.count >= 64 { verifiedSources.removeAll(keepingCapacity: true) }
            verifiedSources[blob] = stamp
        }
        return reopened
    }

    // MARK: Both

    /// What to send when nothing else is waiting. Documents and data take turns.
    func next() async -> (NearbyMessage, Outbox.Lane)? {
        if !wasPart, let part = nextPart() {
            wasPart = true
            return (part, .bulk)
        }
        wasPart = false
        // A quiet replica need not be queried again for every other slice. Clear before
        // reading, so a change made during the read still gets its own turn.
        if needsNews || delivery == nil {
            needsNews = false
            if let news = try? await nextNews() {
                needsNews = true
                return news
            }
        }
        return nextPart().map { ($0, .bulk) }
    }

    /// The connection is over.
    func end() {
        isOver = true
        halt()
        for number in Array(downloads.keys) { finish(number, false) }
        requests.removeAll()
        delivery = nil
        preparing?.task.cancel()
        preparing = nil
    }
}

extension Document {
    /// About how many bytes it has.
    var size: Int { fields.reduce(40) { $0 + $1.value.count + 24 } }
}
