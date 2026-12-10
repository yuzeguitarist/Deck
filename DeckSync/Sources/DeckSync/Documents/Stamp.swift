// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

/// When and where a value was written. Stamps are unique and have one order on all devices.
public struct Stamp: Hashable, Comparable, Sendable {
    /// Milliseconds since 1970 in the upper 48 bits, a counter in the lower 16.
    public let time: UInt64
    public let device: UInt64

    public static let zero = Stamp(time: 0, device: 0)

    public init(time: UInt64, device: UInt64) {
        self.time = time
        self.device = device
    }

    public var milliseconds: UInt64 { time >> 16 }

    public static func < (lhs: Stamp, rhs: Stamp) -> Bool {
        lhs.time != rhs.time ? lhs.time < rhs.time : lhs.device < rhs.device
    }
}
