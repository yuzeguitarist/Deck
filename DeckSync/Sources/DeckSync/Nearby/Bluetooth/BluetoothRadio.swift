// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

/// How far Bluetooth is, in the terms in which the settings of the apps explain it.
public enum BluetoothState: Sendable, Equatable {
    /// Not in use.
    case idle
    /// Switched off on this device.
    case off
    /// The person or a profile does not allow it for Deck.
    case notAllowed
    case unsupported
    /// In use, and nobody is connected.
    case searching
    case connected
}

/// What `BluetoothFinder` needs of the radio. CoreBluetooth is behind it in the apps, and a room in
/// memory in the tests.
///
/// Other devices are named by the ids that CoreBluetooth gives them. They belong to this device, and a
/// device can get a new one.
protocol BluetoothRadio: Sendable {
    /// Nothing happens before, and the system does not ask for the permission.
    func start(_ handle: @escaping @Sendable (RadioEvent) -> Void)
    func stop()

    /// Offers the L2CAP channel under these ids, and advertises the first of them. An empty list ends
    /// both.
    ///
    /// - Parameter isQuiet: Offers it without advertising.
    func advertise(_ ids: [BluetoothIDs], name: String, isQuiet: Bool)
    /// Tells a device that listens to the doorbell.
    func ring(_ central: UUID)

    /// An empty list ends the search. Whoever was found is not found again before the next call.
    func scan(for ids: [BluetoothIDs])
    /// Tells of the devices that the system is connected to already, for whoever: those that it knows to offer one
    /// of these ids, and every other one too. It does not know of each what it offers before Deck is connected.
    func checkLinks(for ids: [BluetoothIDs])
    /// Connects as soon as the device is in reach, however long that takes, and reads its card.
    func connect(_ peripheral: UUID, for ids: [BluetoothIDs])
    func listen(_ peripheral: UUID, service: UUID)
    func disconnect(_ peripheral: UUID)
    /// Opens an L2CAP channel to a device that is connected.
    func open(_ peripheral: UUID)
}

enum RadioEvent: Sendable {
    enum Power: Sendable { case on, off, notAllowed, unsupported }

    case power(Power)
    /// Devices that the system kept connected, or kept trying to connect, while the app was not running.
    case restored([UUID])
    case found(UUID)
    /// The system is connected to the device already. It may be one that was found under another id.
    case linked(UUID)
    case connected(UUID, service: UUID, name: String)
    case subscription(UUID, service: UUID, active: Bool)
    case disconnected(UUID)
    /// The device is there, and Deck on it is not.
    case hasNothing(UUID)
    case rang(UUID)
    /// A channel that this device has opened, or nil when that failed.
    case opened(UUID, (any ByteChannel)?)
    /// A channel that another device has opened.
    case called(UUID, any ByteChannel)
    /// Another device listens to the doorbell, or no longer does.
    case listening(UUID, Bool)
}
