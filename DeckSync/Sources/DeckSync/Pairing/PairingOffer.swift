// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

/// A code that a host shows right now, and who may have the key for it. The steps are those of
/// Spec/Pairing.tla.
///
/// Whoever sees the code can connect. The first guest takes the offer, and only this guest can ask
/// again when its connection ended too early. Somebody who photographed the code could also pretend
/// to be the host, pass everything on and have the key in the end, while both devices say that it
/// worked. The fingerprint in the code prevents that: a guest says nothing to a host that has not
/// signed this connection with the keys of the device that shows the code.
struct PairingOffer: Sendable {
    let code: PairingCode
    /// By a clock that nobody can set.
    private let end: ContinuousClock.Instant

    private enum State: Equatable { case open, taken(guest: Data, device: String), closed }
    private var state = State.open

    init(host: IdentityCard, lasting time: Duration, now: ContinuousClock.Instant = .now, date: Date = Date()) {
        code = PairingCode(host: host, expires: date + TimeInterval(time.components.seconds))
        end = now + time
    }

    func isOver(at now: ContinuousClock.Instant = .now) -> Bool { state == .closed || now >= end }

    /// Whether a guest may have the key. If so, nobody else may from now on, also when the key does not
    /// arrive.
    ///
    /// - Parameter guest: A random number that the guest made when it scanned the code.
    mutating func take(_ guest: Data, device: String, at now: ContinuousClock.Instant = .now) -> Bool {
        guard !isOver(at: now), guest.count == 16 else { return false }
        switch state {
        case .open:
            state = .taken(guest: guest, device: device)
            return true
        case .taken(guest, device): return true
        case .taken, .closed: return false
        }
    }

    /// The device that has the key, or is about to get it.
    var device: String? {
        if case .taken(_, let device) = state { device } else { nil }
    }

    mutating func close() { state = .closed }
}
