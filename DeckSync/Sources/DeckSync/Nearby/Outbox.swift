// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

/// Messages on their way into frames. Over a slow connection a short message does not wait for a
/// long one: every lane has its own messages, and the next frame comes from the first lane that has
/// one.
struct Outbox {
    enum Lane: UInt8, CaseIterable {
        case short, live, bulk

        static func lane(for size: Int) -> Lane { size <= 4096 ? .short : .live }
    }

    private struct Item {
        let slot: String?
        var rest: Data
        var hasBegun = false
    }

    /// The last part of a message has this bit beside its lane.
    private static let end: UInt8 = 0x80

    let frameSize: Int
    private var lanes = [[Item]](repeating: [], count: Lane.allCases.count)
    private(set) var size = 0

    init(frameSize: Int) { self.frameSize = frameSize }

    /// - Parameter slot: A message takes the place of one with the same slot that has not begun.
    mutating func append(_ message: Data, _ lane: Lane, slot: String? = nil) {
        if let slot {
            for index in lanes.indices {
                lanes[index].removeAll {
                    guard $0.slot == slot, !$0.hasBegun else { return false }
                    size -= $0.rest.count
                    return true
                }
            }
        }
        lanes[Int(lane.rawValue)].append(Item(slot: slot, rest: message))
        size += message.count
    }

    /// The content of the next frame.
    mutating func next() -> Data? {
        guard let lane = lanes.firstIndex(where: { !$0.isEmpty }) else { return nil }
        let part = lanes[lane][0].rest.prefix(frameSize)
        lanes[lane][0].rest = lanes[lane][0].rest.dropFirst(part.count)
        lanes[lane][0].hasBegun = true
        size -= part.count
        let isLast = lanes[lane][0].rest.isEmpty
        if isLast { lanes[lane].removeFirst() }
        return Data([UInt8(lane) | (isLast ? Self.end : 0)]) + part
    }

    /// Puts frames together again.
    struct Inbox {
        private var lanes = [Data](repeating: Data(), count: Lane.allCases.count)

        /// Returns a message when this was the last part of it.
        mutating func take(_ frame: Data, limit: Int) throws(WireError) -> Data? {
            guard let first = frame.first, Int(first & ~Outbox.end) < lanes.count else { throw .malformed }
            let lane = Int(first & ~Outbox.end)
            guard lanes[lane].count + frame.count - 1 <= limit else { throw .malformed }
            lanes[lane].append(frame.dropFirst())
            guard first & Outbox.end != 0 else { return nil }
            defer { lanes[lane] = Data() }
            return lanes[lane]
        }
    }
}
