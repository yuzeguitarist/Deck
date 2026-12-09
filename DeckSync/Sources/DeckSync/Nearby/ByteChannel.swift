// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

/// How two devices are connected directly. The better way is the greater one.
public enum NearbyWay: Int, Sendable, Comparable, CaseIterable {
    case bluetooth, network

    public static func < (lhs: NearbyWay, rhs: NearbyWay) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// Carries bytes between two devices, in order and unprotected. One caller reads and one writes at a
/// time.
protocol ByteChannel: Sendable {
    var way: NearbyWay { get }

    /// Returns exactly so many bytes, and takes no more than these from the other side.
    func read(_ count: Int) async throws -> Data

    /// Returns when there is room for more.
    func write(_ data: Data) async throws

    /// Ends the connection. What waits for it throws.
    func close()
}

enum ChannelError: Error {
    case closed
    /// The other side takes nothing any more.
    case stuck
}
