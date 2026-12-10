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
        /// How often each of these happened. `cards` counts the cards of others that it read.
        fileprivate(set) var starts = 0, scans = 0, rings = 0, opened = 0, cards = 0

        fileprivate init(_ ether: Ether) { self.ether = ether }

        var isScanning: Bool { ether.lock.withLock { !scanned.isEmpty } }
        var scannedIDs: [BluetoothIDs] { ether.lock.withLock { scanned } }
        var isAdvertising: BluetoothIDs? { ether.lock.withLock { advertised.first } }
        /// The name on its card.
        var cardName: String { ether.lock.withLock { name } }
        var links: Int { ether.lock.withLock { connected.count } }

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

        func connect(_ id: UUID, for ids: [BluetoothIDs]) { ether.change { wanted[id] = ids } }

        func disconnect(_ id: UUID) {
            ether.change {
                wanted[id] = nil
                ether.end(self, id)
            }
        }

        func open(_ id: UUID) {
            ether.change {
                guard connected[id] != nil, let other = ether.radio(id) else {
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
                guard let other = ether.radio(id), other.connected[self.id] != nil else { return }
                rings += 1
                other.handle?(.rang(self.id))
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

    private func end(_ radio: Radio, _ id: UUID) {
        guard let pipe = radio.connected.removeValue(forKey: id) else { return }
        pipe?.close()
        self.radio(id)?.handle?(.listening(radio.id, false))
    }

    private func settle() {
        for radio in radios where radio.handle != nil && radio.power == .on {
            for id in Array(radio.connected.keys) where isApart || self.radio(id)?.handle == nil || self.radio(id)?.power != .on {
                end(radio, id)
                radio.handle?(.disconnected(id))
            }
            guard !isApart else { continue }
            for other in radios where other !== radio && other.handle != nil && other.power == .on {
                if let shown = other.advertised.first, radio.scanned.contains(shown), radio.found.insert(other.id).inserted { radio.handle?(.found(other.id)) }
                guard let ids = radio.wanted[other.id], radio.connected[other.id] == nil, !other.advertised.isEmpty else { continue }
                if let common = other.advertised.first(where: ids.contains) {
                    radio.connected[other.id] = .some(nil)
                    radio.cards += 1
                    other.handle?(.listening(radio.id, true))
                    radio.handle?(.connected(other.id, service: common.service, name: other.name))
                } else {
                    radio.wanted[other.id] = nil
                    radio.handle?(.hasNothing(other.id))
                }
            }
        }
    }
}
