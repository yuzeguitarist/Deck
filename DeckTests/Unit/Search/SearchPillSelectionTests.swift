// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import Testing

/// In "ab [pill] cd", the pill reaches from 3 to 9.
@Suite("Insertion point and selection around search pills")
struct SearchPillSelectionTests {
    private let pills = [NSRange(location: 3, length: 6)]

    private func caret(_ proposed: Int, from previous: Int, isPointer: Bool = false) -> Int {
        SearchPillSelection.caret(proposed: proposed, previous: previous, pills: pills, isPointer: isPointer)
    }

    private func select(_ proposed: Range<Int>, from current: Range<Int>, isPointer: Bool = false) -> Range<Int> {
        let result = SearchPillSelection.selection(
            proposed: NSRange(proposed), current: NSRange(current), pills: pills, isPointer: isPointer
        )
        return result.location..<NSMaxRange(result)
    }

    @Test("Keys pass a pill at once, in both directions")
    func keysPass() {
        #expect(caret(8, from: 9) == 3)
        #expect(caret(4, from: 3) == 9)
        #expect(caret(5, from: 12) == 3)
    }

    @Test("Both ends and the text around a pill are open")
    func endsAreOpen() {
        for place in [0, 1, 2, 3, 9, 10, 12] { #expect(caret(place, from: 6) == place) }
    }

    @Test("A click goes to the nearer end, wherever the insertion point was")
    func clicks() {
        #expect(caret(4, from: 12, isPointer: true) == 3)
        #expect(caret(8, from: 0, isPointer: true) == 9)
    }

    @Test("No place that keys can reach lies in a pill")
    func neverInside() {
        for previous in 0...12 {
            for proposed in 0...12 {
                for isPointer in [false, true] {
                    let place = caret(proposed, from: previous, isPointer: isPointer)
                    #expect(place <= 3 || place >= 9)
                }
            }
        }
    }

    @Test("A selection takes a pill whole and lets go of it whole")
    func selections() {
        #expect(select(8..<9, from: 9..<9) == 3..<9)
        #expect(select(3..<4, from: 3..<3) == 3..<9)
        #expect(select(4..<9, from: 3..<9) == 9..<9)
        #expect(select(1..<8, from: 1..<9) == 1..<3)
        #expect(select(5..<11, from: 0..<12, isPointer: true) == 3..<11)
        #expect(select(0..<2, from: 0..<1) == 0..<2)
    }
}
