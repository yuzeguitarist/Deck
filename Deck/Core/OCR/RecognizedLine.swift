// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CoreGraphics

/// A line of text that was recognized in a picture, and where its characters stand.
nonisolated struct RecognizedLine: Sendable, Equatable {
    var text: String
    /// One for each character of the text, in parts of the picture's size, from its top left corner. The letters of a
    /// word share one place, as Vision knows no other. A space has none.
    var boxes: [CGRect]

    var box: CGRect { boxes.reduce(CGRect.null) { $0.union($1) } }

    init(text: String, boxes: [CGRect]) {
        self.text = text
        self.boxes = boxes
    }

    /// `place` tells where a part of the line stands.
    init(_ text: String, place: (Range<String.Index>) -> CGRect) {
        self.text = text
        boxes = []
        var start = 0
        for index in text.indices {
            let box = text[index].isWhitespace ? CGRect.null : place(index..<text.index(after: index))
            if let last = boxes.last, last.minX <= box.midX, box.midX <= last.maxX {
                let shared = last.union(box)
                for other in start..<boxes.count { boxes[other] = shared }
                boxes.append(shared)
            } else {
                start = boxes.count
                boxes.append(box)
            }
        }
    }

    /// The characters that share the place of this one.
    func sharing(_ character: Int) -> ClosedRange<Int> {
        var (first, last) = (character, character)
        while first > 0, boxes[first - 1] == boxes[character] { first -= 1 }
        while last + 1 < boxes.count, boxes[last + 1] == boxes[character] { last += 1 }
        return first...last
    }
}
