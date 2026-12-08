// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

@testable import DeckSync

/// Numbers that look random and are the same in every run.
struct Dice: RandomNumberGenerator {
    private var state: UInt64

    init(_ seed: Int) { state = UInt64(bitPattern: Int64(seed)) &* 0x9E37_79B9_7F4A_7C15 &+ 1 }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var mixed = state
        mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
        mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
        return mixed ^ (mixed >> 31)
    }

    mutating func roll(_ sides: Int) -> Int { Int.random(in: 0..<sides, using: &self) }
    mutating func chance(_ percent: Int) -> Bool { roll(100) < percent }
}

extension Document {
    static func random(_ dice: inout Dice) -> Document {
        func stamp(_ dice: inout Dice) -> Stamp { Stamp(time: UInt64(dice.roll(6)), device: UInt64(dice.roll(3))) }
        let fields = (0..<dice.roll(4)).map { _ in
            Field(key: UInt8(1 + dice.roll(3)), stamp: stamp(&dice), value: Data([UInt8(dice.roll(3))]))
        }
        return Document(floor: stamp(&dice), fields: fields)
    }
}
