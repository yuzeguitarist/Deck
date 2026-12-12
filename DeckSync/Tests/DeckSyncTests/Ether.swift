// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

@testable import DeckSync

/// Stands in for CoreBluetooth and the air between the devices.
final class Ether: @unchecked Sendable {
    final class Radio: BluetoothRadio, @unchecked Sendable {
        fileprivate let ether: Ether
        fileprivate(set) var id = UUID()
        fileprivate var handle: (@Sendable (RadioEvent) -> Void)?
        fileprivate var power = RadioEvent.Power.on
        fileprivate var advertised: [BluetoothIDs] = []
        fileprivate var name = ""
        fileprivate var scanned: [BluetoothIDs] = []
        fileprivate var found: Set<UUID> = []
        fileprivate var wanted: [UUID: [BluetoothIDs]] = [:]
        fileprivate var connected: [UUID: Pipe?] = [:]
        var failedSubscriptions = 0
        private var attemptsToListen = 0
        var subscriptions: Int { ether.lock.withLock { attemptsToListen } }
        /// The radios that the system of this one is connected to already, under the ids that it has for them.
        fileprivate var linked: [UUID: Radio] = [:]
        /// How often each of these happened. `cards` counts the cards of others that it read.
        fileprivate(set) var starts = 0, scans = 0, rings = 0, opened = 0, cards = 0
        /// How often it was asked to connect to each id.
        fileprivate var asked: [UUID: Int] = [:]

        fileprivate init(_ ether: Ether) { self.ether = ether }

        var isScanning: Bool { ether.lock.withLock { !scanned.isEmpty } }
        var scannedIDs: [BluetoothIDs] { ether.lock.withLock { scanned } }
        var isAdvertising: BluetoothIDs? { ether.lock.withLock { advertised.first } }
        /// The name on its card.
        var cardName: String { ether.lock.withLock { name } }
        var links: Int { ether.lock.withLock { connected.count } }
        /// The ids that it waits to be connected to.
        var waiting: Set<UUID> { ether.lock.withLock { Set(wanted.keys).subtracting(connected.keys) } }
        func attempts(_ id: UUID) -> Int { ether.lock.withLock { asked[id, default: 0] } }

        fileprivate func other(_ id: UUID) -> Radio? { linked[id] ?? ether.radio(id) }

        func start(_ handle: @escaping @Sendable (RadioEvent) -> Void) {
            ether.change {
                starts += 1
                self.handle = handle
                handle(.power(power))
            }
        }

        func stop() {
            ether.change {
                for id in connected.keys { ether.end(self, id) }
                (handle, advertised, scanned, wanted, connected) = (nil, [], [], [:], [:])
            }
        }

        func advertise(_ ids: [BluetoothIDs], name: String) { ether.change { (advertised, self.name) = (ids, name) } }

        func scan(for ids: [BluetoothIDs]) {
            ether.change {
                if !ids.isEmpty { scans += 1 }
                (scanned, found) = (ids, [])
            }
        }

        func checkLinks(for ids: [BluetoothIDs]) {
            ether.change {
                // The system does not say which of them offer Deck.
                for id in linked.keys where !ether.isApart && !ids.isEmpty { handle?(.linked(id)) }
            }
        }

        func connect(_ id: UUID, for ids: [BluetoothIDs]) {
            ether.change {
                asked[id, default: 0] += 1
                wanted[id] = ids
            }
        }

        func listen(_ id: UUID, service: UUID) {
            ether.change {
                guard connected[id] != nil, let other = other(id) else { return }
                attemptsToListen += 1
                let active = attemptsToListen > failedSubscriptions
                if active { other.handle?(.listening(self.id, true)) }
                handle?(.subscription(id, service: service, active: active))
            }
        }

        func disconnect(_ id: UUID) {
            ether.change {
                wanted[id] = nil
                ether.end(self, id)
            }
        }

        func open(_ id: UUID) {
            ether.change {
                guard connected[id] != nil, let other = other(id) else {
                    handle?(.opened(id, nil))
                    return
                }
                opened += 1
                let (a, b) = Pipe.pair(.bluetooth, room: 4096)
                connected[id] = a
                handle?(.opened(id, a))
                other.handle?(.called(self.id, b))
            }
        }

        func ring(_ id: UUID) {
            ether.change {
                guard let other = ether.radio(id), let known = other.connected.keys.first(where: { other.other($0) === self }) else { return }
                rings += 1
                other.handle?(.rang(known))
            }
        }
    }

    fileprivate let lock = NSRecursiveLock()
    private var radios: [Radio] = []
    private var isApart = false

    func radio() -> Radio {
        lock.withLock {
            radios.append(Radio(self))
            return radios[radios.count - 1]
        }
    }

    /// Takes all devices out of reach of each other, or back.
    func setApart(_ isApart: Bool) { change { self.isApart = isApart } }

    /// The system of `radio` is connected to `other`, as that of an iPhone is to the Mac of the same person. `radio`
    /// has a second id for `other`, which this returns, and cannot connect to the one that it finds.
    @discardableResult func link(_ radio: Radio, to other: Radio) -> UUID {
        let id = UUID()
        change { radio.linked[id] = other }
        return id
    }

    /// The connection of the system ends.
    func unlink(_ radio: Radio, from other: Radio) {
        change {
            for (id, linked) in radio.linked where linked === other {
                radio.linked[id] = nil
                if radio.connected[id] != nil {
                    end(radio, id, to: other)
                    radio.handle?(.disconnected(id))
                }
            }
        }
    }

    /// A device gets a new address now and then. Connections stay, and others know it by a new id.
    func renew(_ radio: Radio) { change { radio.id = UUID() } }

    func setPower(_ radio: Radio, _ power: RadioEvent.Power) {
        change {
            radio.power = power
            for id in radio.connected.keys { end(radio, id) }
            if power != .on { (radio.advertised, radio.scanned, radio.wanted, radio.connected) = ([], [], [:], [:]) }
            radio.handle?(.power(power))
        }
    }

    private func radio(_ id: UUID) -> Radio? { radios.first { $0.id == id } }

    private func change(_ work: () -> Void) {
        lock.withLock {
            work()
            settle()
        }
    }

    private func end(_ radio: Radio, _ id: UUID, to other: Radio? = nil) {
        guard let pipe = radio.connected.removeValue(forKey: id) else { return }
        pipe?.close()
        (other ?? radio.other(id))?.handle?(.listening(radio.id, false))
    }

    private func settle() {
        for radio in radios where radio.handle != nil && radio.power == .on {
            for id in Array(radio.connected.keys) where isApart || radio.other(id)?.handle == nil || radio.other(id)?.power != .on {
                end(radio, id)
                radio.handle?(.disconnected(id))
            }
            guard !isApart else { continue }
            // Deck does not run on a device that the system is connected to.
            for (id, other) in radio.linked where radio.wanted[id] != nil && radio.connected[id] == nil && (other.handle == nil || other.advertised.isEmpty) {
                radio.wanted[id] = nil
                radio.handle?(.hasNothing(id))
            }
            for other in radios where other !== radio && other.handle != nil && other.power == .on {
                if let shown = other.advertised.first, radio.scanned.contains(shown), radio.found.insert(other.id).inserted { radio.handle?(.found(other.id)) }
                // A device that the system is connected to answers under the id of that connection alone.
                let known = radio.linked.filter { $0.value === other }.map(\.key)
                for id in known.isEmpty ? [other.id] : known {
                    guard let ids = radio.wanted[id], radio.connected[id] == nil, !other.advertised.isEmpty else { continue }
                    if let common = other.advertised.first(where: ids.contains) {
                        radio.connected[id] = .some(nil)
                        radio.cards += 1
                        radio.handle?(.connected(id, service: common.service, name: other.name))
                    } else {
                        radio.wanted[id] = nil
                        radio.handle?(.hasNothing(id))
                    }
                }
            }
        }
    }
}
