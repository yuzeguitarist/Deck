// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Testing

@Suite("Undoing a bounded history of deletions")
struct DeletionHistoryTests {
    struct Mismatch: Error {
        let state: Int
        let cost: Int
        let expectedID: Int?
        let actualID: Int?
        let expectedBytes: Int
        let actualBytes: Int
    }

    /// Each set bit is a cumulative byte count, starting with the newest gesture.
    /// Differences between the counts are all ordered lists of positive costs up to the limit,
    /// exactly once. Adding a new gesture translates the cuts and drops those beyond the limit.
    static func checkAll(limit: Int) throws -> Int {
        let states = 1 << limit
        for state in 0..<states {
            var history = DeletionHistory<Int>(byteLimit: limit)
            var cuts = state
            while cuts != 0 {
                let end = Int.bitWidth - cuts.leadingZeroBitCount
                cuts ^= 1 << (end - 1)
                let start = Int.bitWidth - cuts.leadingZeroBitCount
                history.record(end, bytes: end - start)
            }
            for cost in 0...limit {
                var test = history
                if cost > 0 { test.record(0, bytes: cost) }
                var expected = state & ((states >> cost) - 1)
                var offset = -cost
                while true {
                    let id = offset < 0 ? 0 : (expected == 0 ? nil : expected.trailingZeroBitCount + 1)
                    let bytes = Int.bitWidth - expected.leadingZeroBitCount - offset
                    guard test.last == id, test.bytes == bytes else {
                        throw Mismatch(state: state, cost: cost, expectedID: id, actualID: test.last,
                                       expectedBytes: bytes, actualBytes: test.bytes)
                    }
                    guard let id else { break }
                    test.didRestore()
                    if id > 0 { expected &= expected - 1 }
                    offset = expected == 0 ? 0 : id
                }
            }
            history.clear()
            guard history.last == nil, history.bytes == 0 else {
                throw Mismatch(state: state, cost: 0, expectedID: nil, actualID: history.last,
                               expectedBytes: 0, actualBytes: history.bytes)
            }
        }
        return states * (limit + 2)
    }

    @Test("Every history through 16 units, every next gesture, undo to empty and discard")
    func exhaustive() throws {
        #expect(try Self.checkAll(limit: 16) == 1_179_648)
    }

    @Test("Capacity arithmetic cannot overflow, including a full replacement")
    func largeCosts() {
        var history = DeletionHistory<String>(byteLimit: .max)
        history.record("a", bytes: .max - 1)
        history.record("b", bytes: 1)
        #expect(history.bytes == .max)
        history.record("c", bytes: .max)
        #expect(history.last == "c")
        history.didRestore()
        #expect(history.bytes == 0)
        #expect(history.last == nil)
    }

    @Test("Expiry revokes whole affected gestures and releases exactly their bytes")
    func expiry() {
        for expired in 0..<16 {
            var history = DeletionHistory<Int>(byteLimit: 10)
            for id in 0..<4 { history.record(id, bytes: id + 1) }
            history.discard { expired & (1 << $0) != 0 }
            let kept = (0..<4).filter { expired & (1 << $0) == 0 }
            #expect(history.bytes == kept.reduce(0) { $0 + $1 + 1 })
            for id in kept.reversed() {
                #expect(history.last == id)
                history.didRestore()
            }
            #expect(history.last == nil && history.bytes == 0)
        }
    }
}
