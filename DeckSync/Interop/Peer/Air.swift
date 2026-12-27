// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

@testable import DeckSync

/// Stands in for CoreBluetooth between two processes: a file is what the Mac advertises, one connection is the
/// doorbell and every other one an L2CAP channel. It compiles with every engine of `releases`.
final class Air: BluetoothRadio, @unchecked Sendable {
    private struct Card: Codable {
        var services: [UUID]
        let name: String
        let bell: UInt16
        let channel: UInt16
        var isQuiet: Bool
    }

    /// How long the system of a phone opens no new channel after its app has closed one. In the logs of the bug it did
    /// not in 11 of 14 cases.
    private static let closing: TimeInterval = 0.5
    /// Bytes in a second, a little more than Bluetooth LE has.
    private static let speed = 100_000.0

    private let file: URL
    private let isMac: Bool
    private let lock = NSRecursiveLock()
    private var handle: (@Sendable (RadioEvent) -> Void)?
    private var card: Card?
    private var listeners: [Int32] = []
    /// The Mac: the doorbell of the phone, and its process, which the system lets go on for a ring.
    private var phone: (id: UUID, socket: Int32, process: pid_t)?
    /// The phone: the one Mac.
    private let mac = UUID()
    private var wanted: [BluetoothIDs]?
    private var bell: Int32?
    private var closed = Date.distantPast
    private(set) var rings = 0

    init(_ folder: URL, isMac: Bool) {
        file = folder.appending(path: "card")
        self.isMac = isMac
    }

    func start(_ handle: @escaping @Sendable (RadioEvent) -> Void) {
        lock.withLock { self.handle = handle }
        if isMac { listen() }
        handle(.power(.on))
    }

    func stop() {
        lock.withLock {
            handle = nil
            listeners.forEach { close($0) }
            listeners = []
        }
    }

    // MARK: The Mac

    private func listen() {
        let (bells, bellPort) = Self.server(), (channels, port) = Self.server()
        lock.withLock {
            listeners = [bells, channels]
            card = Card(services: [], name: "", bell: bellPort, channel: port, isQuiet: false)
        }
        let id = UUID()
        Thread.detachNewThread { [self] in
            while case let socket = accept(bells, nil, nil), socket >= 0 {
                var process: pid_t = 0
                guard recv(socket, &process, 4, MSG_WAITALL) == 4 else { continue }
                lock.withLock { phone = (id, socket, process) }
                tell(.listening(id, true))
            }
        }
        Thread.detachNewThread { [self] in
            while case let socket = accept(channels, nil, nil), socket >= 0 { tell(.called(id, Slow(Self.channel(socket)))) }
        }
    }

    func advertise(_ ids: [BluetoothIDs], name: String) { advertise(ids, name: name, isQuiet: false) }

    func advertise(_ ids: [BluetoothIDs], name: String, isQuiet: Bool) {
        lock.withLock {
            guard isMac, let old = card else { return }
            let new = Card(services: ids.map(\.service), name: name, bell: old.bell, channel: old.channel, isQuiet: isQuiet)
            card = new
            try? JSONEncoder().encode(new).write(to: file, options: .atomic)
        }
    }

    func ring(_ central: UUID) {
        lock.withLock {
            guard let phone, phone.id == central else { return }
            rings += 1
            kill(phone.process, SIGCONT)
            var one: UInt8 = 1
            send(phone.socket, &one, 1, 0)
        }
    }

    // MARK: The phone

    func scan(for ids: [BluetoothIDs]) { if !isMac, !ids.isEmpty { look { self.tell(.found(self.mac)) } } }
    func checkLinks(for ids: [BluetoothIDs]) {}

    /// Calls once the Mac advertises.
    private func look(_ found: @escaping @Sendable () -> Void) {
        Thread.detachNewThread { [self] in
            while read()?.isQuiet != false { usleep(20_000) }
            found()
        }
    }

    private func read() -> Card? { (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Card.self, from: $0) } }

    func connect(_ peripheral: UUID, for ids: [BluetoothIDs]) {
        look { [self] in
            guard let card = read(), let service = ids.map(\.service).first(where: card.services.contains) else { return }
            lock.withLock { wanted = ids }
            tell(.connected(mac, service: service, name: card.name))
        }
    }

    func listen(_ peripheral: UUID, service: UUID) {
        guard let card = read(), lock.withLock({ bell == nil }) else { return tell(.subscription(mac, service: service, active: true)) }
        let socket = Self.client(card.bell)
        lock.withLock { bell = socket }
        var process = getpid()
        send(socket, &process, 4, 0)
        tell(.subscription(mac, service: service, active: true))
        Thread.detachNewThread { [self] in
            var byte: UInt8 = 0
            while recv(socket, &byte, 1, 0) == 1 { tell(.rang(mac)) }
        }
    }

    func disconnect(_ peripheral: UUID) {}

    func open(_ peripheral: UUID) {
        guard let card = read(), lock.withLock({ closed.timeIntervalSinceNow < -Self.closing }) else { return tell(.opened(mac, nil)) }
        let socket = Self.client(card.channel)
        tell(.opened(mac, Closing(Slow(Self.channel(socket)), socket) { [self] in lock.withLock { closed = Date() } }))
    }

    private struct Slow: ByteChannel {
        let channel: any ByteChannel
        var way: NearbyWay { channel.way }

        init(_ channel: any ByteChannel) { self.channel = channel }

        func read(_ count: Int) async throws -> Data { try await channel.read(count) }

        func write(_ data: Data) async throws {
            try await Task.sleep(for: .seconds(Double(data.count) / Air.speed))
            try await channel.write(data)
        }

        func close() { channel.close() }
    }

    /// Notes when the app closes a channel that was still open.
    private final class Closing: ByteChannel, @unchecked Sendable {
        private let channel: any ByteChannel
        private let socket: Int32
        private let noted: @Sendable () -> Void
        private let lock = NSLock()
        private var isOver = false
        var way: NearbyWay { channel.way }

        init(_ channel: any ByteChannel, _ socket: Int32, _ noted: @escaping @Sendable () -> Void) {
            (self.channel, self.socket, self.noted) = (channel, socket, noted)
        }

        func read(_ count: Int) async throws -> Data {
            do { return try await channel.read(count) } catch {
                lock.withLock { isOver = true }
                throw error
            }
        }

        func write(_ data: Data) async throws { try await channel.write(data) }

        func close() {
            var byte: UInt8 = 0
            let isOpen = lock.withLock { !isOver && recv(socket, &byte, 1, MSG_PEEK | MSG_DONTWAIT) != 0 }
            if isOpen { noted() }
            lock.withLock { isOver = true }
            channel.close()
        }
    }

    // MARK: Sockets

    private func tell(_ event: RadioEvent) { lock.withLock { handle }?(event) }

    private static func channel(_ socket: Int32) -> any ByteChannel {
        // An L2CAP channel holds little.
        var room: Int32 = 4096
        setsockopt(socket, SOL_SOCKET, SO_SNDBUF, &room, 4)
        setsockopt(socket, SOL_SOCKET, SO_RCVBUF, &room, 4)
        var input: Unmanaged<CFReadStream>?, output: Unmanaged<CFWriteStream>?
        CFStreamCreatePairWithSocket(nil, socket, &input, &output)
        let (reader, writer) = (input!.takeRetainedValue(), output!.takeRetainedValue())
        CFReadStreamSetProperty(reader, CFStreamPropertyKey(rawValue: kCFStreamPropertyShouldCloseNativeSocket), kCFBooleanTrue)
        CFWriteStreamSetProperty(writer, CFStreamPropertyKey(rawValue: kCFStreamPropertyShouldCloseNativeSocket), kCFBooleanTrue)
        return StreamChannel(reader as InputStream, writer as OutputStream, way: .bluetooth)
    }

    private static func address(_ port: UInt16) -> sockaddr_in {
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        return address
    }

    private static func with<T>(_ address: inout sockaddr_in, _ body: (UnsafeMutablePointer<sockaddr>, inout socklen_t) -> T) -> T {
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        return withUnsafeMutablePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, &length) } }
    }

    private static func server() -> (Int32, UInt16) {
        let server = socket(AF_INET, SOCK_STREAM, 0)
        var address = address(0)
        precondition(with(&address) { bind(server, $0, $1) } == 0 && Darwin.listen(server, 8) == 0)
        _ = with(&address) { getsockname(server, $0, &$1) }
        return (server, UInt16(bigEndian: address.sin_port))
    }

    private static func client(_ port: UInt16) -> Int32 {
        let client = socket(AF_INET, SOCK_STREAM, 0)
        var address = address(port)
        _ = with(&address) { Darwin.connect(client, $0, $1) }
        return client
    }
}
