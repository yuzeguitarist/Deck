// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

/// Finds the other devices on one way and connects to them.
protocol NearbyFinder: Sendable {
    /// Goes on with a new plan. An empty one ends everything.
    func follow(_ plan: FinderPlan) async

    /// There is something for the other devices, or they may have something. A device that is connected may be asleep.
    ///
    /// - Parameter sender: The one that the changes came from.
    func ring(forChanges: Bool, except sender: String?) async

    /// This device has something that is wanted here.
    ///
    /// - Returns: Whether it can be rung.
    func ring(_ device: String) async -> Bool

    /// A device has said that it has everything that was here before this time.
    func caughtUp(_ device: String, before: ContinuousClock.Instant) async

    /// The authenticated channel to this device ended, before the app hears that it has gone.
    ///
    /// - Parameter hasFinished: Not when the device fell silent in the middle.
    func closed(_ device: String, hasFinished: Bool) async
}

extension NearbyFinder {
    func ring(forChanges: Bool, except sender: String?) async {}
    func ring(_ device: String) async -> Bool { false }
    func caughtUp(_ device: String, before: ContinuousClock.Instant) async {}
    func closed(_ device: String, hasFinished: Bool) async {}
}

struct FinderPlan: Sendable, Equatable {
    /// The secrets that this device shares with others, the preferred one first.
    var keys: [VaultKey] = []
    /// The secret of a code that this device shows. It is announced, and nobody is called with it.
    var offered: VaultKey?
    /// The secret of a code that this device scanned. Who announces it is called.
    var scanned: VaultKey?
    /// The app is in the background.
    var isResting = false
    /// Ids of the Macs to find over Bluetooth. Nil when this device knows none and takes whoever is there.
    var sought: Set<String>? = []

    /// What other devices can find this one by.
    var announced: [VaultKey] { keys + (offered.map { [$0] } ?? []) }
    /// What this device looks for.
    var wanted: [VaultKey] { keys + (scanned.map { [$0] } ?? []) }
    var isEmpty: Bool { keys.isEmpty && offered == nil && scanned == nil }
}

/// Uses a channel until it is over, and returns the id of the device that was at the other end. `met`
/// is called with it as soon as that device has said who it is.
typealias ServeChannel = @Sendable (_ channel: any ByteChannel, _ role: NearbyConnection.Role?, _ met: @escaping @Sendable (String) async -> Void) async -> String?
