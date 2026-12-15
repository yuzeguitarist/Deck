// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

/// A clock that never goes back and never gives a time twice, also when the clock of the
/// device is wrong or is set back. What was seen from other devices counts as the past.
public struct HybridClock: Sendable {
    /// Maximum allowed drift of a remote stamp ahead of the local wall clock (24 hours, in milliseconds).
    public static let maxDriftMilliseconds: UInt64 = 24 * 3600 * 1000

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

    /// Advances the clock only when `stamp` is within `maxDriftMilliseconds` ahead of `milliseconds`.
    @discardableResult
    public mutating func observe(_ stamp: Stamp, now milliseconds: UInt64) -> Bool {
        guard Self.isWithinDrift(stamp, now: milliseconds) else { return false }
        last = max(last, stamp.time)
        return true
    }

    public static func isWithinDrift(_ stamp: Stamp, now milliseconds: UInt64) -> Bool {
        let (limit, overflow) = milliseconds.addingReportingOverflow(maxDriftMilliseconds)
        return overflow || stamp.milliseconds <= limit
    }
}
