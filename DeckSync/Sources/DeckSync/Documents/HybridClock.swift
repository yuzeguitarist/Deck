// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

/// A clock that never goes back and never gives a time twice, also when the clock of the
/// device is wrong or is set back. What was seen from other devices counts as the past.
public struct HybridClock: Sendable {
    public let device: UInt64
    public private(set) var last: UInt64

    public init(device: UInt64, last: UInt64 = 0) {
        self.device = device
        self.last = last
    }

    public mutating func tick(milliseconds: UInt64) -> Stamp {
        last = max(last + 1, milliseconds << 16)
        return Stamp(time: last, device: device)
    }

    public mutating func observe(_ stamp: Stamp) {
        last = max(last, stamp.time)
    }
}
