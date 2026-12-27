// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import os

/// Finds devices over Bluetooth LE and opens L2CAP channels to them.
///
/// A Mac advertises. An iPhone or iPad looks for Macs, and so does a Mac. Of two Macs the one with
/// the smaller name opens the channel. While it shows a code, an iPhone in front advertises too.
///
/// An iPhone stays connected while it is in reach, also in the background. There it has no channel open,
/// because iOS does not wake a suspended app for what comes in over one. It does for the doorbell.
///
/// Two devices have one connection at most. The Mac of a person is connected to their iPhone by itself, and
/// then ignores a second connection that the iPhone asks for. The iPhone knows that Mac under two ids: the one
/// that advertises, which never connects, and the one that the system is connected to. It uses the second.
actor BluetoothFinder: NearbyFinder {
    struct Timing: Sendable {
        /// The search of a Mac, and the pause after it. The pause doubles up to the longest.
        var search = Duration.seconds(10)
        var pause = Duration.seconds(50)
        var longestPause = Duration.seconds(300)
        /// How long one secret is advertised when there are several. One advertisement has room for one id.
        var turn = Duration.seconds(20)
        /// Space between rings until the other device has answered and gone back to sleep.
        var silence = Duration.seconds(10)
        /// How long a device may take to come, also back after it left without everything. It doubles with each repeat.
        var answer = Duration.seconds(1)
        /// How often one that does not come for everything is rung again.
        var repeats = 7
        /// From when Deck is offered until it is advertised. The system of a device that is connected already hears a
        /// moment later what is new here. A phone that saw the advertisement before that would ask in vain, and not
        /// again until somebody opens Deck on it. Not longer: when Deck here ends, the app on the phone is woken by
        /// that, and stays awake for a few seconds.
        var hush = Duration.seconds(3)
        var retry = Duration.seconds(3)
        /// How long a device in reach may take to connect, in front and in the background. The system would try
        /// for ever.
        var patience = Duration.seconds(8)
        var restingPatience = Duration.seconds(4)
        /// A device that did not connect is left alone for this time. It doubles up to the longest.
        var avoidance = Duration.seconds(60)
        var longestAvoidance = Duration.seconds(900)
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
    /// The system listens for no more ids at a time.
    static let scanLimit = 9
    private static let renewalInterval = Duration.seconds(6 * 3600)

    private struct Contact {
        enum State { case connecting, connected, ignored }

        var state = State.connecting
        /// The services that the radio was asked to connect for. It may still tell of a connection that it was asked
        /// for before, for other keys.
        var services: Set<UUID> = []
        var service: UUID?
        var isListening = false
        /// The name of the other device today, once it is connected.
        var name: String?
        var key: VaultKey?
        /// Its id among the documents, once it has said it.
        var device: String?
        var isOpen = false
        /// The number of the channel that was opened last.
        var channel = 0
        var rangWhileOpen: ContinuousClock.Instant?
        var failures = 0
        /// The system was connected to it before this device asked.
        var isLinked = false
    }

    private struct Avoidance {
        var until: ContinuousClock.Instant
        var times: Int
        /// The devices whose advertisement has ended it early: see `handle`.
        var endedBy: Set<UUID> = []
    }

    private let radio: any BluetoothRadio
    private let isHost: Bool
    private let timing: Timing
    private let serve: ServeChannel
    private let wake: @Sendable () async -> Void
    private let report: @Sendable (BluetoothState) async -> Void
    private let memory: Memory
    private let logger = Logger(subsystem: "com.yuzeguitar.Deck", category: "nearby")

    private var plan = FinderPlan()
    private var names = NearbyNames(Date())
    private var isStarted = false
    private var power: RadioEvent.Power?
    private var contacts: [UUID: Contact] = [:]
    /// Devices in reach that did not connect.
    private var avoided: [UUID: Avoidance] = [:]
    /// Those of them that the system is connected to and that had no Deck.
    private var linkedWithoutDeck: Set<UUID> = []
    /// What ends the wait for a connection, or the time for which a device is left alone.
    private var timers: [UUID: Task<Void, Never>] = [:]
    /// Devices that listen to the doorbell.
    private var listeners: Set<UUID> = []
    /// Who the devices are that have called.
    private var callers: [UUID: String] = [:]
    /// What a device that listens is rung for. The steps are those of Spec/Bell.tla.
    private struct Bell {
        /// When something has changed here, or the device came, since it last said that it has everything.
        var changed: ContinuousClock.Instant?
        /// Since when a manual check or a message waits. A visit after that which the device ends by itself answers it.
        var wanted: ContinuousClock.Instant?
        /// When the device came, as long as it is here.
        var visit: ContinuousClock.Instant?
        var asked = ContinuousClock.now
        var last: ContinuousClock.Instant?
        /// Looks whether the device has come.
        var next: (time: ContinuousClock.Instant, task: Task<Void, Never>)?
        /// Since something was asked for.
        var rings = 0
        /// It did not get everything with all repeats. Until it has, a change is worth one ring.
        var hasGivenUp = false

        var isOwed: Bool { changed != nil || wanted != nil }
    }

    private var bells: [UUID: Bell] = [:]
    private var called = 0
    private var channels = 0
    private var events: Task<Void, Never>?
    private var search: Task<Void, Never>?
    private var isScanning = false
    private var turns: Task<Void, Never>?
    /// When the advertisement may begin.
    private var hushEnd = ContinuousClock.now
    private var renewal: Task<Void, Never>?
    private var reported = BluetoothState.idle

    /// - Parameter isHost: Whether this is a Mac.
    init(
        _ radio: any BluetoothRadio, isHost: Bool, timing: Timing = Timing(), memory: Memory = Memory(),
        wake: @escaping @Sendable () async -> Void = {}, serve: @escaping ServeChannel,
        report: @escaping @Sendable (BluetoothState) async -> Void
    ) {
        self.radio = radio
        self.isHost = isHost
        self.timing = timing
        self.memory = memory
        self.wake = wake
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
        if old.isResting, !plan.isResting {
            for id in contacts.keys {
                listen(id)
                open(id)
            }
        }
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
        for task in [events, search, turns, renewal] + Array(timers.values) { task?.cancel() }
        (events, search, turns, renewal) = (nil, nil, nil, nil)
        radio.stop()
        (isStarted, isScanning, power) = (false, false, nil)
        for bell in bells.values { bell.next?.task.cancel() }
        (contacts, listeners, callers, bells) = ([:], [], [:], [:])
        (avoided, timers, linkedWithoutDeck) = ([:], [:], [])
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
        // Whoever looks for a code waits for it.
        let isQuiet = plan.offered == nil && !ids.isEmpty && hushEnd > .now
        radio.advertise(ids, name: names.device, isQuiet: isQuiet)
        guard plan.offered == nil, isQuiet || ids.count > 1 else { return }
        turns = Task {
            if isQuiet {
                try? await Task.sleep(until: hushEnd)
                guard !Task.isCancelled else { return }
                return advertise()
            }
            var ids = ids
            while true {
                try? await Task.sleep(for: timing.turn, tolerance: timing.turn / 4)
                guard !Task.isCancelled else { return }
                ids.append(ids.removeFirst())
                radio.advertise(ids, name: names.device, isQuiet: false)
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

    /// The ids to listen for: those of today first, and of each secret in turn.
    private var soughtIDs: [BluetoothIDs] {
        let today = NearbyName.day(Date())
        let keys = plan.scanned.map { [$0] } ?? plan.keys
        let ids = ([0, -1] + Array(1...Self.daysAhead)).flatMap { day in keys.map { BluetoothIDs(key: $0, day: today + day) } }
        return Array(ids.prefix(Self.scanLimit))
    }

    /// The devices that are connected and have said who they are.
    private var here: Set<String> { Set(contacts.values.filter { $0.state == .connected }.compactMap(\.device)) }

    /// Whether somebody is missing who could be found.
    private var isMissingSomebody: Bool {
        if plan.scanned != nil { return true }
        guard let sought = plan.sought else { return here.isEmpty && !plan.isResting }
        return !sought.isSubset(of: here)
    }

    /// iOS decides itself how often it listens, and goes on while the app sleeps. A Mac would listen all
    /// the time, so it makes pauses.
    private func look(isNew: Bool) {
        guard isOn, isMissingSomebody else {
            search?.cancel()
            search = nil
            scan(false)
            // Everybody is here. Who was found and still waits to be connected is one of them under another id, and
            // an iPhone waits for nobody else.
            if isOn, !here.isEmpty {
                for (id, contact) in contacts where contact.state == .connecting && (!isHost || timers[id] != nil) { forget(id) }
            }
            return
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
        radio.scan(for: isScanning ? soughtIDs : [])
        if isScanning { radio.checkLinks(for: soughtIDs) }
    }

    // MARK: What the radio says

    private func handle(_ event: RadioEvent) async {
        guard isStarted else { return }
        switch event {
        case .power(let power):
            self.power = power
            if power == .on {
                hushEnd = .now + timing.hush
                advertise()
                look(isNew: true)
                for id in await memory.load() where contacts[id] == nil && isOn && !isHost { connect(id) }
            } else {
                timers.values.forEach { $0.cancel() }
                (contacts, listeners, isScanning, avoided, timers, linkedWithoutDeck) = ([:], [], false, [:], [:], [])
                for bell in bells.values { bell.next?.task.cancel() }
                (callers, bells) = ([:], [:])
            }
        case .restored(let ids): for id in ids where contacts[id] == nil { connect(id) }
        case .found(let id):
            // It is in reach. The system may be connected to it under another id, and may have said before that
            // there is no Deck: Deck was not running then. Each advertiser gets that device asked again once.
            for other in linkedWithoutDeck where avoided[other]?.endedBy.insert(id).inserted == true { avoided[other]?.until = .now }
            radio.checkLinks(for: soughtIDs)
            // A Mac that this one waits for may have started again under a larger name and wait for this one in
            // turn. Its card is read again.
            if contacts[id].map({ $0.state == .ignored }) ?? true, !isAvoided(id) { connect(id) }
            expect(id)
        case .linked(let id):
            guard contacts[id] == nil, !isAvoided(id) else { break }
            connect(id, isLinked: true)
            expect(id)
        case .connected(let id, let service, let name): meet(id, service, name)
        case .subscription(let id, let service, let active):
            guard let contact = contacts[id], contact.service == service else { return }
            contacts[id]?.isListening = active
            if active { timers.removeValue(forKey: id)?.cancel() }
            if !active && contact.isListening { listen(id) }
        case .disconnected(let id): lose(id)
        case .hasNothing(let id):
            // It is found again when Deck is. The system says of a device that it is connected to that Deck is
            // there, so that one would be asked again at once.
            let isLinked = contacts[id]?.isLinked == true
            forget(id)
            if isLinked {
                logger.info("Bluetooth: a device of the system has no Deck")
                linkedWithoutDeck.insert(id)
                avoid(id)
            }
            look(isNew: true)
        case .rang(let id):
            guard let contact = contacts[id], contact.state == .connected else { return }
            if contact.isOpen { contacts[id]?.rangWhileOpen = .now }
            open(id)
            // A second bell can arrive before the first channel has gone quiet.
            if !isHost, contact.device != nil { await wake() }
        case .opened(let id, let channel): use(channel, to: id)
        case .called(let id, let channel):
            called += 1
            Task {
                _ = await serve(channel, nil) { await self.know(id, isCaller: true, as: $0) }
                called -= 1
                await tell()
            }
        case .listening(let id, let isListening):
            if isListening {
                listeners.insert(id)
            } else {
                listeners.remove(id)
                bells[id]?.next?.task.cancel()
                bells[id] = bells[id]?.visit.map { Bell(visit: $0) }
            }
        }
        await tell()
    }

    private func connect(_ id: UUID, device: String? = nil, isLinked: Bool = false) {
        // The pause of a device that was given up may still run. `expect` takes any timer for the deadline.
        timers.removeValue(forKey: id)?.cancel()
        let ids = wantedIDs
        contacts[id] = Contact(services: Set(ids.map(\.service)), device: device, isLinked: isLinked)
        radio.connect(id, for: ids)
    }

    private func forget(_ id: UUID) {
        contacts[id] = nil
        timers.removeValue(forKey: id)?.cancel()
        radio.disconnect(id)
    }

    // MARK: Devices that do not connect

    private func isAvoided(_ id: UUID) -> Bool { avoided[id].map { $0.until > .now } ?? false }

    /// A device in reach connects within moments.
    private func expect(_ id: UUID) {
        guard contacts[id]?.state == .connecting, timers[id] == nil else { return }
        let patience = plan.isResting ? timing.restingPatience : timing.patience
        timers[id] = Task {
            try? await Task.sleep(for: patience)
            guard !Task.isCancelled else { return }
            timers[id] = nil
            guard contacts[id]?.state == .connecting else { return }
            giveUp(id)
        }
    }

    private func giveUp(_ id: UUID) {
        logger.info("Bluetooth: a device in reach did not connect")
        forget(id)
        avoid(id)
        // It may be the one that the system is connected to, and the system knows by now what it offers.
        radio.checkLinks(for: soughtIDs)
    }

    /// Looks again when the time is over.
    private func avoid(_ id: UUID) {
        let times = (avoided[id]?.times ?? 0) + 1
        let time = min(timing.avoidance * (1 << min(times - 1, 6)), timing.longestAvoidance)
        avoided[id] = Avoidance(until: .now + time, times: times, endedBy: avoided[id]?.endedBy ?? [])
        timers[id]?.cancel()
        timers[id] = Task {
            try? await Task.sleep(for: time)
            guard !Task.isCancelled else { return }
            timers[id] = nil
            look(isNew: true)
        }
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
        contacts[id]?.service = service
        contacts[id]?.isListening = false
        contacts[id]?.name = name
        contacts[id]?.key = key
        timers.removeValue(forKey: id)?.cancel()
        avoided[id] = nil
        linkedWithoutDeck.remove(id)
        listen(id)
        // In the background it opens one too: the app may have been away for long.
        open(id)
    }

    /// The other device is out of reach. The radio connects again when it comes back. It may have a new id
    /// by then, so it is looked for as well.
    private func lose(_ id: UUID) {
        guard let contact = contacts[id], contact.state != .ignored else { return }
        // It was in reach and never connected: the radio says so before the deadline. It is given up as if it had
        // stayed silent, and not asked again at once.
        if contact.state == .connecting, timers[id] != nil { return giveUp(id) }
        contacts = contacts.filter { $0.value.state != .ignored || $0.value.name != contact.name }
        if contact.state == .connected { logger.info("Bluetooth: a connection ended") }
        timers.removeValue(forKey: id)?.cancel()
        // Whoever did not connect because of this connection can now.
        (avoided, linkedWithoutDeck) = ([:], [])
        connect(id, device: contact.device, isLinked: contact.isLinked)
        look(isNew: true)
    }

    // MARK: Channels

    private func open(_ id: UUID) {
        guard let contact = contacts[id], contact.state == .connected, !contact.isOpen else { return }
        channels += 1
        contacts[id]?.isOpen = true
        contacts[id]?.channel = channels
        radio.open(id)
    }

    private func use(_ channel: (any ByteChannel)?, to id: UUID) {
        guard let contact = contacts[id], let key = contact.key else {
            channel?.close()
            return
        }
        Task {
            var device: String?
            if let channel { device = await serve(channel, .caller(key)) { await self.know(id, isCaller: false, as: $0) } }
            await ended(id, contact.channel, hasMet: device != nil)
        }
    }

    private func know(_ id: UUID, isCaller: Bool, as device: String) async {
        guard !isCaller else {
            callers[id] = device
            return came(id)
        }
        guard contacts[id] != nil, contacts[id]?.key != plan.scanned else { return }
        contacts[id]?.device = device
        if contacts[id]?.isLinked == true {
            logger.info("Bluetooth: connected, over a connection of the system")
        } else {
            logger.info("Bluetooth: connected")
        }
        // The same device under an id that it had before.
        for (old, contact) in contacts where old != id && contact.device == device { forget(old) }
        look(isNew: false)
        guard !isHost else { return }
        await memory.save(Array(([id] + (await memory.load()).filter { $0 != id }).prefix(Self.memoryLimit)))
    }

    /// An older channel can end after a new one has opened. It says nothing about that one.
    private func ended(_ id: UUID, _ channel: Int, hasMet: Bool) async {
        guard var contact = contacts[id], contact.channel == channel else { return }
        let rang = contact.rangWhileOpen
        contact.rangWhileOpen = nil
        contact.isOpen = false
        contact.failures = hasMet ? 0 : contact.failures + 1
        contacts[id] = contact
        // The bell can arrive while a quiet channel is closing. Give it one new channel
        // if the old one ended without even a full quiet interval since the bell.
        if let rang, .now < rang + NearbyLink.restingPatience { return open(id) }
        guard !plan.isResting, contact.state == .connected else { return }
        let wait = timing.retry * (1 << min(contact.failures, 6))
        try? await Task.sleep(for: wait, tolerance: .seconds(1))
        if !plan.isResting, contacts[id]?.channel == channel { open(id) }
    }

    // MARK: The doorbell

    /// A card can be read even when notifications fail. Keep the data channel usable while retrying.
    private func listen(_ id: UUID) {
        guard let contact = contacts[id], let service = contact.service, !contact.isListening, timers[id] == nil else { return }
        radio.listen(id, service: service)
        timers[id] = Task {
            for delay in [timing.retry, timing.retry * 2] {
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled else { return }
                radio.listen(id, service: service)
            }
            timers[id] = nil
        }
    }

    func ring(forChanges: Bool, except sender: String?) async {
        for id in listeners where sender == nil || callers[id] != sender {
            if forChanges { bells[id, default: Bell()].changed = .now } else { bells[id, default: Bell()].wanted = .now }
            ring(id)
        }
    }

    func ring(_ device: String) async -> Bool {
        let ids = listeners.filter { callers[$0] == device }
        for id in ids {
            bells[id, default: Bell()].wanted = .now
            ring(id)
        }
        return !ids.isEmpty
    }

    func caughtUp(_ device: String, before: ContinuousClock.Instant) async {
        for (id, caller) in callers where caller == device {
            guard let changed = bells[id]?.changed, changed <= before else { continue }
            bells[id]?.changed = nil
            bells[id]?.hasGivenUp = false
        }
    }

    /// What it does not have yet may be older than this link. So every visit has to end with its word.
    private func came(_ id: UUID) {
        var bell = bells[id] ?? Bell()
        bell.visit = .now
        if bell.changed == nil { bell.changed = .now }
        bells[id] = bell
    }

    func closed(_ device: String, hasFinished: Bool) async {
        for (id, caller) in callers where caller == device {
            guard var bell = bells[id] else { continue }
            // An app that slept with an open channel only closes it when it is woken, and cannot open another at once.
            // One that was awake stays for longer than this.
            let wasAwake = bell.last.map { $0 + NearbyLink.restingPatience < .now } ?? false
            if hasFinished, let wanted = bell.wanted, wasAwake || bell.visit.map({ $0 > wanted }) == true { bell.wanted = nil }
            // A new copy rings at once.
            (bell.visit, bell.last) = (nil, nil)
            guard bell.isOwed, listeners.contains(id) else {
                bell.next?.task.cancel()
                bells[id] = nil
                continue
            }
            bells[id] = bell
            look(after: id, at: .now + timing.answer * (1 << max(0, bell.rings - 1)))
        }
    }

    /// A few changes usually come together. The first rings at once, the others once after the silence.
    private func ring(_ id: UUID) {
        bells[id]?.rings = 0
        bells[id]?.asked = .now
        guard let last = bells[id]?.last, last + timing.silence > .now else { return ringNow(id) }
        // The next look can be far away by now.
        let due = last + timing.silence
        if bells[id]?.next.map({ $0.time > due }) ?? true { look(after: id, at: due) }
    }

    private func ringNow(_ id: UUID) {
        guard let bell = bells[id] else { return }
        bells[id]?.last = .now
        bells[id]?.rings = bell.rings + 1
        radio.ring(id)
        look(after: id, at: .now + timing.answer * (1 << bell.rings))
    }

    private func look(after id: UUID, at time: ContinuousClock.Instant) {
        bells[id]?.next?.task.cancel()
        bells[id]?.next = (time, Task {
            try? await Task.sleep(until: time)
            if !Task.isCancelled { look(after: id) }
        })
    }

    /// Rings once more for a device that has not come, or has left without everything. One that is here is asked again
    /// only for what is newer than the last ring: it may have fallen asleep.
    private func look(after id: UUID) {
        bells[id]?.next = nil
        guard let bell = bells[id], bell.isOwed, listeners.contains(id) else { return }
        if bell.visit == nil {
            guard bell.rings < (bell.hasGivenUp && bell.wanted == nil ? 1 : timing.repeats + 1) else {
                bells[id]?.hasGivenUp = bell.changed != nil
                return
            }
            if bell.rings > 1 { logger.notice("Bluetooth: ring \(bell.rings + 1) for a device that has not come for everything") }
            ringNow(id)
        } else if let last = bell.last, bell.asked > last {
            if last + timing.silence > .now { look(after: id, at: last + timing.silence) } else { ringNow(id) }
        }
    }

    // MARK: State

    private var state: BluetoothState {
        guard isStarted, let power else { return .idle }
        switch power {
        case .off: return .off
        case .notAllowed: return .notAllowed
        case .unsupported: return .unsupported
        case .on: return called > 0 || contacts.values.contains { $0.state == .connected && (isHost || $0.isListening) } ? .connected : .searching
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
