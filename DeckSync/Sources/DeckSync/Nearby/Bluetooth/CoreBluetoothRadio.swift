// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CoreBluetooth
import Foundation
import os

/// The radio of the device. The managers are made in `start`, which is when the system asks for the
/// permission.
final class CoreBluetoothRadio: NSObject, BluetoothRadio, @unchecked Sendable {
    private static let restoreIdentifier = "com.yuzeguitar.deck.nearby"

    /// Every device has these. The system does not say which of the devices that it is connected to offer Deck.
    private static let commonServices = ["1800", "1801", "180A"]

    private let queue = DispatchQueue(label: "deck.bluetooth", qos: .userInitiated)
    private let logger = Logger(subsystem: "com.yuzeguitar.Deck", category: "nearby")

    // Everything from here is used on the queue alone.
    private var handle: (@Sendable (RadioEvent) -> Void)?
    private var central: CBCentralManager?
    private var host: CBPeripheralManager?
    private var scanned: [BluetoothIDs] = []

    /// The system forgets a device that nobody keeps.
    private var peripherals: [UUID: CBPeripheral] = [:]
    private var wanted: [UUID: [BluetoothIDs]] = [:]
    private var channels: [UUID: CBL2CAPPSM] = [:]
    private var restored: [UUID] = []

    private struct Service {
        let service: CBMutableService
        let bell: CBMutableCharacteristic
    }
    private var advertised: (ids: [BluetoothIDs], name: String, isQuiet: Bool) = ([], "", false)
    private var channel: CBL2CAPPSM?
    private var services: [BluetoothIDs: Service] = [:]
    private var subscribers: [UUID: (central: CBCentral, bell: CBMutableCharacteristic)] = [:]
    private var waitingRings: Set<UUID> = []

    func start(_ handle: @escaping @Sendable (RadioEvent) -> Void) {
        queue.async { [self] in
            self.handle = handle
            var options: [String: Any] = [CBCentralManagerOptionShowPowerAlertKey: false]
            #if os(iOS)
            options[CBCentralManagerOptionRestoreIdentifierKey] = Self.restoreIdentifier
            #endif
            central = CBCentralManager(delegate: self, queue: queue, options: options)
        }
    }

    func stop() {
        queue.async { [self] in
            handle = nil
            if central?.state == .poweredOn {
                central?.stopScan()
                for peripheral in peripherals.values { central?.cancelPeripheralConnection(peripheral) }
            }
            if host?.state == .poweredOn {
                host?.stopAdvertising()
                host?.removeAllServices()
                if let channel { host?.unpublishL2CAPChannel(channel) }
            }
            (central, host, channel) = (nil, nil, nil)
            (peripherals, wanted, channels, services, subscribers) = ([:], [:], [:], [:], [:])
            (scanned, restored, waitingRings, advertised) = ([], [], [], ([], "", false))
        }
    }

    private func power(_ state: CBManagerState) -> RadioEvent.Power? {
        switch state {
        case .poweredOn: .on
        case .poweredOff, .resetting: .off
        case .unauthorized: .notAllowed
        case .unsupported: .unsupported
        default: nil
        }
    }
}

// MARK: - Looking for others

extension CoreBluetoothRadio: CBCentralManagerDelegate, CBPeripheralDelegate {
    func scan(for ids: [BluetoothIDs]) {
        queue.async { [self] in
            scanned = ids
            guard let central, central.state == .poweredOn else { return }
            if ids.isEmpty {
                central.stopScan()
            } else {
                central.scanForPeripherals(withServices: ids.map { CBUUID(nsuuid: $0.service) }, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
            }
        }
    }

    func checkLinks(for ids: [BluetoothIDs]) {
        queue.async { [self] in
            guard let central, central.state == .poweredOn, !ids.isEmpty else { return }
            let ours = central.retrieveConnectedPeripherals(withServices: ids.map { CBUUID(nsuuid: $0.service) })
            let all = central.retrieveConnectedPeripherals(withServices: Self.commonServices.map { CBUUID(string: $0) })
            logger.info("Bluetooth: the system is connected to \(all.count) devices, \(ours.count) with Deck")
            for peripheral in ours + all.filter({ other in !ours.contains { $0.identifier == other.identifier } }) {
                if peripherals[peripheral.identifier] == nil { peripherals[peripheral.identifier] = peripheral }
                handle?(.linked(peripheral.identifier))
            }
        }
    }

    func connect(_ id: UUID, for ids: [BluetoothIDs]) {
        queue.async { [self] in
            guard let central, central.state == .poweredOn, let peripheral = peripherals[id] ?? central.retrievePeripherals(withIdentifiers: [id]).first
            else { return }
            peripherals[id] = peripheral
            wanted[id] = ids
            peripheral.delegate = self
            if peripheral.state == .connected { explore(peripheral) } else { central.connect(peripheral) }
        }
    }

    func listen(_ id: UUID, service: UUID) {
        queue.async { [self] in
            guard let peripheral = peripherals[id], peripheral.state == .connected,
                let ids = wanted[id]?.first(where: { $0.service == service }),
                let card = peripheral.services?.first(where: { $0.uuid == CBUUID(nsuuid: service) }),
                let bell = card.characteristics?.first(where: { $0.uuid == CBUUID(nsuuid: ids.bell) })
            else { return }
            if bell.isNotifying {
                handle?(.subscription(id, service: service, active: true))
            } else {
                peripheral.setNotifyValue(true, for: bell)
            }
        }
    }

    func disconnect(_ id: UUID) {
        queue.async { [self] in
            wanted[id] = nil
            channels[id] = nil
            if let peripheral = peripherals.removeValue(forKey: id), central?.state == .poweredOn { central?.cancelPeripheralConnection(peripheral) }
        }
    }

    func open(_ id: UUID) {
        queue.async { [self] in
            guard let peripheral = peripherals[id], peripheral.state == .connected, let channel = channels[id] else {
                handle?(.opened(id, nil))
                return
            }
            peripheral.openL2CAPChannel(channel)
        }
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard let power = power(central.state) else { return }
        if power != .on { (peripherals, wanted, channels) = ([:], [:], [:]) }
        handle?(.power(power))
        if power == .on, !restored.isEmpty {
            handle?(.restored(restored))
            restored = []
        }
    }

    /// Called first when the system starts the app for something that the app had waited for.
    func centralManager(_ central: CBCentralManager, willRestoreState state: [String: Any]) {
        let kept = state[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral] ?? []
        for peripheral in kept {
            peripherals[peripheral.identifier] = peripheral
            peripheral.delegate = self
        }
        restored = kept.map(\.identifier)
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String: Any], rssi: NSNumber) {
        if peripherals[peripheral.identifier] == nil { peripherals[peripheral.identifier] = peripheral }
        handle?(.found(peripheral.identifier))
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) { explore(peripheral) }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: (any Error)?) {
        if wanted[peripheral.identifier] != nil { handle?(.disconnected(peripheral.identifier)) }
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: (any Error)?) {
        channels[peripheral.identifier] = nil
        if wanted[peripheral.identifier] != nil { handle?(.disconnected(peripheral.identifier)) }
    }

    /// Finds the card and the doorbell.
    private func explore(_ peripheral: CBPeripheral) {
        guard let ids = wanted[peripheral.identifier] else { return }
        peripheral.discoverServices(ids.map { CBUUID(nsuuid: $0.service) })
    }

    private func ids(of service: CBService?, at peripheral: CBPeripheral) -> BluetoothIDs? {
        wanted[peripheral.identifier]?.first { CBUUID(nsuuid: $0.service) == service?.uuid }
    }

    /// The ids of a Mac change every day.
    func peripheral(_ peripheral: CBPeripheral, didModifyServices invalidated: [CBService]) { explore(peripheral) }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: (any Error)?) {
        guard let wanted = wanted[peripheral.identifier] else { return }
        // The other device has a service for each of its secrets. The preferred one is first in the list.
        let pairs = wanted.lazy.compactMap { ids in peripheral.services?.first { $0.uuid == CBUUID(nsuuid: ids.service) }.map { (ids, $0) } }
        guard let (ids, service) = pairs.first else {
            handle?(.hasNothing(peripheral.identifier))
            return
        }
        peripheral.discoverCharacteristics([CBUUID(nsuuid: ids.card), CBUUID(nsuuid: ids.bell)], for: service)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: (any Error)?) {
        guard let ids = ids(of: service, at: peripheral) else { return }
        for characteristic in service.characteristics ?? [] {
            if characteristic.uuid == CBUUID(nsuuid: ids.card) { peripheral.readValue(for: characteristic) }
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: (any Error)?) {
        guard let ids = ids(of: characteristic.service, at: peripheral), characteristic.uuid == CBUUID(nsuuid: ids.bell) else { return }
        handle?(.subscription(peripheral.identifier, service: ids.service, active: error == nil && characteristic.isNotifying))
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: (any Error)?) {
        guard error == nil, let ids = ids(of: characteristic.service, at: peripheral), let value = characteristic.value else { return }
        if characteristic.uuid == CBUUID(nsuuid: ids.bell) {
            handle?(.rang(peripheral.identifier))
        } else if characteristic.uuid == CBUUID(nsuuid: ids.card), let card = BluetoothCard(value) {
            channels[peripheral.identifier] = card.channel
            handle?(.connected(peripheral.identifier, service: ids.service, name: card.name))
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didOpen channel: CBL2CAPChannel?, error: (any Error)?) {
        handle?(.opened(peripheral.identifier, channel.flatMap(StreamChannel.init)))
    }
}

// MARK: - Being found

extension CoreBluetoothRadio: CBPeripheralManagerDelegate {
    func advertise(_ ids: [BluetoothIDs], name: String, isQuiet: Bool) {
        queue.async { [self] in
            advertised = (ids, name, isQuiet)
            if host == nil, !ids.isEmpty, central != nil {
                host = CBPeripheralManager(delegate: self, queue: queue, options: [CBPeripheralManagerOptionShowPowerAlertKey: false])
            }
            install()
        }
    }

    func ring(_ id: UUID) {
        queue.async { [self] in
            guard let host, let (central, bell) = subscribers[id] else { return }
            if !host.updateValue(Data([1]), for: bell, onSubscribedCentrals: [central]) { waitingRings.insert(id) }
        }
    }

    func peripheralManagerDidUpdateState(_ host: CBPeripheralManager) {
        if host.state == .poweredOn {
            // Without pairing: what goes over the channel is encrypted by `NearbySession`.
            if channel == nil { host.publishL2CAPChannel(withEncryption: false) }
        } else {
            (channel, services, subscribers, waitingRings) = (nil, [:], [:], [])
        }
    }

    func peripheralManager(_ host: CBPeripheralManager, didPublishL2CAPChannel channel: CBL2CAPPSM, error: (any Error)?) {
        guard error == nil else { return }
        self.channel = channel
        install()
    }

    private func install() {
        guard let host, host.state == .poweredOn, let channel else { return }
        host.stopAdvertising()
        for (ids, service) in services where !advertised.ids.contains(ids) {
            host.remove(service.service)
            services[ids] = nil
        }
        for ids in advertised.ids where services[ids] == nil {
            let card = CBMutableCharacteristic(
                type: CBUUID(nsuuid: ids.card), properties: .read, value: BluetoothCard(channel: channel, name: advertised.name).data, permissions: .readable)
            let bell = CBMutableCharacteristic(type: CBUUID(nsuuid: ids.bell), properties: .notify, value: nil, permissions: .readable)
            let service = CBMutableService(type: CBUUID(nsuuid: ids.service), primary: true)
            service.characteristics = [card, bell]
            services[ids] = Service(service: service, bell: bell)
            host.add(service)
        }
        guard let first = advertised.ids.first, !advertised.isQuiet else { return }
        host.startAdvertising([CBAdvertisementDataServiceUUIDsKey: [CBUUID(nsuuid: first.service)]])
    }

    func peripheralManager(_ host: CBPeripheralManager, central: CBCentral, didSubscribeTo characteristic: CBCharacteristic) {
        guard let bell = services.values.first(where: { $0.bell.uuid == characteristic.uuid })?.bell else { return }
        subscribers[central.identifier] = (central, bell)
        handle?(.listening(central.identifier, true))
    }

    func peripheralManager(_ host: CBPeripheralManager, central: CBCentral, didUnsubscribeFrom characteristic: CBCharacteristic) {
        guard subscribers[central.identifier]?.bell.uuid == characteristic.uuid else { return }
        subscribers[central.identifier] = nil
        handle?(.listening(central.identifier, false))
    }

    func peripheralManagerIsReady(toUpdateSubscribers host: CBPeripheralManager) {
        let waiting = waitingRings
        waitingRings = []
        for id in waiting { ring(id) }
    }

    func peripheralManager(_ host: CBPeripheralManager, didOpen channel: CBL2CAPChannel?, error: (any Error)?) {
        guard let channel, let peer = channel.peer, let opened = StreamChannel(channel) else { return }
        handle?(.called(peer.identifier, opened))
    }
}

extension StreamChannel {
    fileprivate convenience init?(_ channel: CBL2CAPChannel) {
        guard let input = channel.inputStream, let output = channel.outputStream else { return nil }
        self.init(input, output, way: .bluetooth, owner: channel)
    }
}

/// What a Mac says to whoever asks: where to open a channel, and its random name of the day.
struct BluetoothCard: Equatable {
    let channel: UInt16
    let name: String

    init(channel: UInt16, name: String) {
        self.channel = channel
        self.name = name
    }

    init?(_ data: Data) {
        guard data.count == 2 + NearbyName.deviceLength, let name = String(data: data.dropFirst(2), encoding: .utf8) else { return nil }
        self.init(channel: UInt16(data[data.startIndex]) | UInt16(data[data.startIndex + 1]) << 8, name: name)
    }

    var data: Data { Data([UInt8(truncatingIfNeeded: channel), UInt8(channel >> 8)]) + Data(name.utf8) }
}
