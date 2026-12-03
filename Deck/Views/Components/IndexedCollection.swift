// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI
import Foundation
import AppKit
import Carbon

nonisolated struct IndexedCollection<Base: RandomAccessCollection>: RandomAccessCollection {
    typealias Index = Base.Index
    typealias Element = (index: Base.Index, element: Base.Element)

    let base: Base

    init(_ base: Base) {
        self.base = base
    }

    var startIndex: Base.Index { base.startIndex }
    var endIndex: Base.Index { base.endIndex }

    func index(after i: Base.Index) -> Base.Index { base.index(after: i) }
    func index(before i: Base.Index) -> Base.Index { base.index(before: i) }
    func index(_ i: Base.Index, offsetBy distance: Int) -> Base.Index { base.index(i, offsetBy: distance) }
    func distance(from start: Base.Index, to end: Base.Index) -> Int { base.distance(from: start, to: end) }

    subscript(position: Base.Index) -> Element {
        (index: position, element: base[position])
    }
}
