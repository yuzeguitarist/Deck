// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

/// Finds devices over Bluetooth LE and opens L2CAP channels to them.
///
/// A Mac advertises. An iPhone or iPad looks for Macs, and so does a Mac. Of two Macs the one with
/// the smaller name opens the channel. While it shows a code, an iPhone in front advertises too.
///
/// An iPhone stays connected while it is in reach, also in the background. There it has no channel open,
/// because iOS does not wake a suspended app for what comes in over one. It does for the doorbell.
actor BluetoothFinder: NearbyFinder {
    struct Timing: Sendable {
        /// The search of a Mac, and the pause after it. The pause doubles up to the longest.
        var search = Duration.seconds(10)
        var pause = Duration.seconds(50)
        var longestPause = Duration.seconds(300)
        /// How long one secret is advertised when there are several. One advertisement has room for one id.
        var turn = Duration.seconds(20)
        /// The doorbell does not ring again within this time.
        var silence = Duration.seconds(10)
        var retry = Duration.seconds(3)
    }

    /// Keeps the ids of known Macs between runs of the app.
    struct Memory: Sendable {
        var load: @Sendable () async -> [UUID] = { [] }
        var save: @Sendable ([UUID]) async -> Void = { _ in }
    }

    /// How many ids are remembered. A Mac gets a new one now and then.
    private static let memoryLimit = 4
    /// An iPhone that is not opened for days still knows what the Mac calls itself by then.
    private static let daysAhead = 7
    private static let renewalInterval = Duration.seconds(6 * 3600)

    private struct Contact {
        enum State { case connecting, connected, ignored }

        var state = State.connecting
        /// The services that the radio was asked to connect for. It may still tell of a connection that it was asked
        /// for before, for other keys.
        var services: Set<UUID> = []
        /// The name of the other device today, once it is connected.
        var name: String?
        var key: VaultKey?
        /// Its id among the documents, once it has said it.
        var device: String?
        var isOpen = false
        var failures = 0
    }

    private let radio: any BluetoothRadio
    private let isHost: Bool
    private let timing: Timing
    private let serve: ServeChannel
    private let report: @Sendable (BluetoothState) async -> Void
    private let memory: Memory

    private var plan = FinderPlan()
    private var names = NearbyNames(Date())
    private var isStarted = false
    private var power: RadioEvent.Power?
    private var contacts: [UUID: Contact] = [:]
    /// Devices that listen to the doorbell.
    private var listeners: Set<UUID> = []
    /// Who the devices are that have called.
    private var callers: [UUID: String] = [:]
    private var lastRings: [UUID: ContinuousClock.Instant] = [:]
    private var ringing: Set<UUID> = []
    private var called = 0
    private var events: Task<Void, Never>?
    private var search: Task<Void, Never>?
    private var isScanning = false
    private var turns: Task<Void, Never>?
    private var renewal: Task<Void, Never>?
    private var reported = BluetoothState.idle

    /// - Parameter isHost: Whether this is a Mac.
    init(
        _ radio: any BluetoothRadio, isHost: Bool, timing: Timing = Timing(), memory: Memory = Memory(), serve: @escaping ServeChannel,
        report: @escaping @Sendable (BluetoothState) async -> Void
    ) {
        self.radio = radio
        self.isHost = isHost
        self.timing = timing
        self.memory = memory
        self.serve = serve
        self.report = report
    }

    // MARK: Following the plan

    func follow(_ plan: FinderPlan) async {
        let old = self.plan
        self.plan = plan
        guard !plan.isEmpty else { return await end() }
        if !isStarted { begin() }
        let wanted = Set(plan.wanted.map(\.id))
        for (id, contact) in contacts where contact.key.map({ !wanted.contains($0.id) }) == true { forget(id) }
        // The device that shows the code may be connected already, or may have refused this one.
        if plan.scanned != nil, plan.scanned != old.scanned, isOn {
            for id in contacts.keys.map({ $0 }) {
                forget(id)
                connect(id)
            }
        }
        if old.announced != plan.announced || old.isResting != plan.isResting { advertise() }
        // An app that comes to the front wants its channels back.
        if old.isResting, !plan.isResting { contacts.keys.forEach(open) }
        look(isNew: old.wanted != plan.wanted || old.sought != plan.sought || old.isResting != plan.isResting)
        await tell()
    }

    private func begin() {
        isStarted = true
        names = NearbyNames(Date())
        let (stream, continuation) = AsyncStream.makeStream(of: RadioEvent.self)
        events = Task { for await event in stream { await handle(event) } }
        radio.start { continuation.yield($0) }
        renewal = Task {
            while true {
                try? await Task.sleep(for: Self.renewalInterval, tolerance: .seconds(600))
                guard !Task.isCancelled else { return }
                renew()
            }
        }
    }

    private func end() async {
        guard isStarted else { return }
        for task in [events, search, turns, renewal] { task?.cancel() }
        (events, search, turns, renewal) = (nil, nil, nil, nil)
        radio.stop()
        (isStarted, isScanning, power) = (false, false, nil)
        (contacts, listeners, callers, lastRings, ringing) = ([:], [], [:], [:], [])
        await tell()
    }

    /// The ids of yesterday are not used any more. Connections stay.
    private func renew() {
        guard names.day != NearbyName.day(Date()) else { return }
        names = NearbyNames(Date())
        contacts = contacts.filter { $0.value.state != .ignored }
        advertise()
        look(isNew: true)
    }

    private var isOn: Bool { power == .on }

    private func advertise() {
        turns?.cancel()
        turns = nil
        guard isOn else { return }
        // A code that is shown right now is what somebody looks for. Otherwise only Macs are looked for.
        let standing = isHost ? plan.keys : []
        let keys = plan.offered.map { isHost || !plan.isResting ? [$0] + standing : standing } ?? standing
        let ids = keys.map { BluetoothIDs(key: $0, day: names.day) }
        radio.advertise(ids, name: names.device)
        guard plan.offered == nil, ids.count > 1 else { return }
        turns = Task {
            var ids = ids
            while true {
                try? await Task.sleep(for: timing.turn, tolerance: timing.turn / 4)
                guard !Task.isCancelled else { return }
                ids.append(ids.removeFirst())
                radio.advertise(ids, name: names.device)
            }
        }
    }

    // MARK: Looking for others

    private func ids(of key: VaultKey) -> [BluetoothIDs] {
        (-1...Self.daysAhead).map { BluetoothIDs(key: key, day: NearbyName.day(Date()) + $0) }
    }

    private var wantedIDs: [BluetoothIDs] {
        // Who scanned a code waits for this one.
        (plan.scanned.map { [$0] } ?? plan.keys).flatMap(ids)
    }

    /// Whether somebody is missing who could be found.
    private var isMissingSomebody: Bool {
        if plan.scanned != nil { return true }
        let here = Set(contacts.values.filter { $0.state == .connected }.compactMap(\.device))
        guard let sought = plan.sought else { return here.isEmpty && !plan.isResting }
        return !sought.isSubset(of: here)
    }

    /// iOS decides itself how often it listens, and goes on while the app sleeps. A Mac would listen all
    /// the time, so it makes pauses.
    private func look(isNew: Bool) {
        guard isOn, isMissingSomebody else {
            search?.cancel()
            search = nil
            return scan(false)
        }
        guard isNew || search == nil else { return }
        search?.cancel()
        scan(false)
        scan(true)
        search = Task {
            // Somebody who has scanned a code stands before both devices.
            guard isHost, plan.scanned == nil else { return }
            var pause = timing.pause
            while true {
                try? await Task.sleep(for: timing.search)
                guard !Task.isCancelled else { return }
                scan(false)
                try? await Task.sleep(for: pause, tolerance: pause / 4)
                guard !Task.isCancelled else { return }
                pause = min(pause * 2, timing.longestPause)
                scan(true)
            }
        }
    }

    private func scan(_ isScanning: Bool) {
        guard isScanning != self.isScanning else { return }
        self.isScanning = isScanning
        radio.scan(for: isScanning ? wantedIDs : [])
    }

    // MARK: What the radio says

    private func handle(_ event: RadioEvent) async {
        guard isStarted else { return }
        switch event {
        case .power(let power):
            self.power = power
            if power == .on {
                advertise()
                look(isNew: true)
                for id in await memory.load() where contacts[id] == nil && isOn && !isHost { connect(id) }
            } else {
                (contacts, listeners, isScanning) = ([:], [], false)
            }
        case .restored(let ids): for id in ids where contacts[id] == nil { connect(id) }
        // A Mac that this one waits for may have started again under a larger name and wait for this one in turn.
        // Its card is read again.
        case .found(let id): if contacts[id].map({ $0.state == .ignored }) ?? true { connect(id) }
        case .connected(let id, let service, let name): meet(id, service, name)
        case .disconnected(let id): lose(id)
        case .hasNothing(let id):
            // It is found again when Deck is.
            forget(id)
            look(isNew: true)
        case .rang(let id): open(id)
        case .opened(let id, let channel): use(channel, to: id)
        case .called(let id, let channel):
            called += 1
            Task {
                _ = await serve(channel, nil) { await self.know(id, isCaller: true, as: $0) }
                called -= 1
                await tell()
            }
        case .listening(let id, let isListening): if isListening { listeners.insert(id) } else { listeners.remove(id) }
        }
        await tell()
    }

    private func connect(_ id: UUID, device: String? = nil) {
        let ids = wantedIDs
        contacts[id] = Contact(services: Set(ids.map(\.service)), device: device)
        radio.connect(id, for: ids)
    }

    private func forget(_ id: UUID) {
        contacts[id] = nil
        radio.disconnect(id)
    }

    private func meet(_ id: UUID, _ service: UUID, _ name: String) {
        // An answer to an earlier request, for other keys.
        if let contact = contacts[id], !contact.services.contains(service) { return }
        guard contacts[id] != nil, let key = plan.wanted.first(where: { ids(of: $0).contains { $0.service == service } }) else { return forget(id) }
        // The other Mac opens the channel, or this device is connected to it already.
        let isCalled = isHost && plan.scanned != key && names.device >= name
        let isDouble = contacts.contains { $0.key != id && $0.value.state == .connected && $0.value.name == name }
        guard !isCalled, !isDouble else {
            contacts[id] = Contact(state: .ignored, name: name, key: key)
            return radio.disconnect(id)
        }
        contacts[id]?.state = .connected
        contacts[id]?.name = name
        contacts[id]?.key = key
        // In the background it opens one too: the app may have been away for long.
        open(id)
    }

    /// The other device is out of reach. The radio connects again when it comes back. It may have a new id
    /// by then, so it is looked for as well.
    private func lose(_ id: UUID) {
        guard let contact = contacts[id], contact.state != .ignored else { return }
        contacts = contacts.filter { $0.value.state != .ignored || $0.value.name != contact.name }
        connect(id, device: contact.device)
        look(isNew: true)
    }

    // MARK: Channels

    private func open(_ id: UUID) {
        guard let contact = contacts[id], contact.state == .connected, !contact.isOpen else { return }
        contacts[id]?.isOpen = true
        radio.open(id)
    }

    private func use(_ channel: (any ByteChannel)?, to id: UUID) {
        guard let key = contacts[id]?.key else {
            channel?.close()
            return
        }
        Task {
            var device: String?
            if let channel { device = await serve(channel, .caller(key)) { await self.know(id, isCaller: false, as: $0) } }
            await ended(id, hasMet: device != nil)
        }
    }

    private func know(_ id: UUID, isCaller: Bool, as device: String) async {
        guard !isCaller else { return callers[id] = device }
        guard contacts[id] != nil, contacts[id]?.key != plan.scanned else { return }
        contacts[id]?.device = device
        // The same device under an id that it had before.
        for (old, contact) in contacts where old != id && contact.device == device { forget(old) }
        look(isNew: false)
        guard !isHost else { return }
        await memory.save(Array(([id] + (await memory.load()).filter { $0 != id }).prefix(Self.memoryLimit)))
    }

    private func ended(_ id: UUID, hasMet: Bool) async {
        guard var contact = contacts[id] else { return }
        contact.isOpen = false
        contact.failures = hasMet ? 0 : contact.failures + 1
        contacts[id] = contact
        guard !plan.isResting, contact.state == .connected else { return }
        let wait = timing.retry * (1 << min(contact.failures, 6))
        try? await Task.sleep(for: wait, tolerance: .seconds(1))
        if !plan.isResting { open(id) }
    }

    // MARK: The doorbell

    func ring(except awake: Set<String>) async {
        for id in listeners where callers[id].map({ !awake.contains($0) }) ?? true { ring(id) }
    }

    /// A few changes usually come together. The first rings at once, the others once after the silence.
    private func ring(_ id: UUID) {
        guard let last = lastRings[id], last + timing.silence > .now else {
            lastRings[id] = .now
            return radio.ring(id)
        }
        guard ringing.insert(id).inserted else { return }
        Task {
            try? await Task.sleep(until: last + timing.silence)
            guard ringing.remove(id) != nil, listeners.contains(id) else { return }
            lastRings[id] = .now
            radio.ring(id)
        }
    }

    // MARK: State

    private var state: BluetoothState {
        guard isStarted, let power else { return .idle }
        switch power {
        case .off: return .off
        case .notAllowed: return .notAllowed
        case .unsupported: return .unsupported
        case .on: return called > 0 || contacts.values.contains { $0.state == .connected } ? .connected : .searching
        }
    }

    private var isTelling = false

    /// The last report is the newest state.
    private func tell() async {
        guard !isTelling else { return }
        isTelling = true
        defer { isTelling = false }
        while state != reported {
            reported = state
            await report(state)
        }
    }
}
