// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

/// A pair of streams, which is what CoreBluetooth gives for an L2CAP channel.
///
/// It takes bytes from the streams only when somebody reads. Meanwhile they fill up, and the other
/// device waits.
final class StreamChannel: NSObject, ByteChannel, StreamDelegate, @unchecked Sendable {
    let way: NearbyWay
    private let input: InputStream
    private let output: OutputStream
    private let loop = StreamLoop.shared
    /// How long the other side may take no byte at all. An app that iOS suspended takes none.
    private let patience: TimeInterval

    // Everything from here is used on the thread of the loop alone.
    private struct Reading {
        var data: Data
        let count: Int
        let continuation: CheckedContinuation<Data, any Error>
    }
    private struct Writing {
        var rest: Data
        let continuation: CheckedContinuation<Void, any Error>
    }
    private var reading: Reading?
    private var writing: Writing?
    private var isClosed = false
    private var timer: Timer?
    /// The streams do not keep their delegate, and they end with the channel that they belong to.
    private var kept: (channel: StreamChannel, owner: AnyObject?)?

    /// - Parameter owner: Kept as long as the channel is open.
    init(_ input: InputStream, _ output: OutputStream, way: NearbyWay, owner: AnyObject? = nil, patience: TimeInterval = 20) {
        self.input = input
        self.output = output
        self.way = way
        self.patience = patience
        super.init()
        nonisolated(unsafe) let owner = owner
        loop.perform { [self] in
            kept = (self, owner)
            for stream in [self.input, self.output] as [Stream] {
                stream.delegate = self
                stream.schedule(in: .current, forMode: .default)
                stream.open()
            }
        }
    }

    func read(_ count: Int) async throws -> Data {
        if count == 0 { return Data() }
        return try await withCheckedThrowingContinuation { continuation in
            loop.perform { [self] in
                guard !isClosed, reading == nil else { return continuation.resume(throwing: ChannelError.closed) }
                reading = Reading(data: Data(), count: count, continuation: continuation)
                take()
            }
        }
    }

    func write(_ data: Data) async throws {
        if data.isEmpty { return }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            loop.perform { [self] in
                guard !isClosed, writing == nil else { return continuation.resume(throwing: ChannelError.closed) }
                writing = Writing(rest: data, continuation: continuation)
                watch()
                give()
            }
        }
    }

    func close() {
        loop.perform { [self] in end(ChannelError.closed) }
    }

    // MARK: On the thread of the loop

    func stream(_ stream: Stream, handle event: Stream.Event) {
        switch event {
        case .hasBytesAvailable: take()
        case .hasSpaceAvailable: give()
        case .endEncountered, .errorOccurred: end(stream.streamError ?? ChannelError.closed)
        default: break
        }
    }

    private func take() {
        while var current = reading, input.hasBytesAvailable {
            var buffer = [UInt8](repeating: 0, count: min(current.count - current.data.count, 64 * 1024))
            let count = input.read(&buffer, maxLength: buffer.count)
            if count < 0 { return end(input.streamError ?? ChannelError.closed) }
            if count == 0 { return }
            current.data.append(contentsOf: buffer[..<count])
            reading = current.data.count < current.count ? current : nil
            if reading == nil { current.continuation.resume(returning: current.data) }
        }
    }

    private func give() {
        while var current = writing, output.hasSpaceAvailable {
            let count = current.rest.withUnsafeBytes { output.write($0.baseAddress!.assumingMemoryBound(to: UInt8.self), maxLength: $0.count) }
            if count < 0 { return end(output.streamError ?? ChannelError.closed) }
            if count == 0 { return }
            current.rest = current.rest.dropFirst(count)
            writing = current.rest.isEmpty ? nil : current
            watch()
            if writing == nil { current.continuation.resume() }
        }
    }

    private func watch() {
        timer?.invalidate()
        timer = nil
        guard writing != nil else { return }
        let timer = Timer(timeInterval: patience, repeats: false) { [weak self] _ in self?.end(ChannelError.stuck) }
        RunLoop.current.add(timer, forMode: .default)
        self.timer = timer
    }

    private func end(_ error: any Error) {
        guard !isClosed else { return }
        isClosed = true
        timer?.invalidate()
        for stream in [input, output] as [Stream] {
            stream.delegate = nil
            stream.close()
            stream.remove(from: .current, forMode: .default)
        }
        reading?.continuation.resume(throwing: error)
        writing?.continuation.resume(throwing: error)
        (reading, writing, kept) = (nil, nil, nil)
    }
}

/// The thread that all streams are scheduled on. Streams need a run loop, and the main one belongs
/// to the interface.
private final class StreamLoop: @unchecked Sendable {
    static let shared = StreamLoop()

    private let loop: CFRunLoop

    private init() {
        nonisolated(unsafe) var started: CFRunLoop?
        let ready = DispatchSemaphore(value: 0)
        let thread = Thread {
            // A loop without a source ends at once.
            RunLoop.current.add(NSMachPort(), forMode: .default)
            started = CFRunLoopGetCurrent()
            ready.signal()
            while true { CFRunLoopRun() }
        }
        thread.name = "deck.streams"
        thread.qualityOfService = .userInitiated
        thread.start()
        ready.wait()
        loop = started!
    }

    func perform(_ work: @escaping @Sendable () -> Void) {
        CFRunLoopPerformBlock(loop, CFRunLoopMode.defaultMode.rawValue, work)
        CFRunLoopWakeUp(loop)
    }
}
