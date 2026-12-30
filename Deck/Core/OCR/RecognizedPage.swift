// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CoreGraphics
import Foundation

/// The recognized text of a picture as it lies in a view, and what lies between two characters of it.
nonisolated struct RecognizedPage {
    struct Place: Comparable {
        var line: Int
        var character: Int

        static func < (left: Self, right: Self) -> Bool { (left.line, left.character) < (right.line, right.character) }
    }

    /// Characters of one line.
    struct Part: Equatable {
        var text: String
        var box: CGRect
    }

    /// In reading order: row by row, and from left to right in a row.
    let lines: [RecognizedLine]

    init(_ lines: [RecognizedLine]) {
        var rows: [[RecognizedLine]] = []
        for line in lines.filter({ !$0.box.isNull }).sorted(by: { $0.box.midY < $1.box.midY }) {
            if let first = rows.last?.first, line.box.midY < first.box.maxY {
                rows[rows.count - 1].append(line)
            } else {
                rows.append([line])
            }
        }
        self.lines = rows.flatMap { $0.sorted { $0.box.minX < $1.box.minX } }
    }

    /// The character nearest to a point of a view of this size, from its top left corner.
    func nearestCharacter(to point: CGPoint, in size: CGSize) -> Place? {
        func gap(_ box: CGRect) -> CGFloat {
            box.isNull ? .infinity : max(box.minX * size.width - point.x, 0, point.x - box.maxX * size.width)
        }
        let distances = lines.map { hypot(gap($0.box), point.y - $0.box.midY * size.height) }
        guard let line = distances.indices.min(by: { distances[$0] < distances[$1] }) else { return nil }
        let gaps = lines[line].boxes.map(gap)
        return gaps.indices.min { gaps[$0] < gaps[$1] }.map { Place(line: line, character: $0) }
    }

    func isText(at point: CGPoint, in size: CGSize) -> Bool {
        lines.contains { $0.box.contains(CGPoint(x: point.x / size.width, y: point.y / size.height)) }
    }

    /// The first and the last character of the word that a character belongs to.
    func word(at place: Place) -> (Place, Place) {
        let text = lines[place.line].text
        let index = text.index(text.startIndex, offsetBy: place.character)
        var word = index..<text.index(after: index)
        text.enumerateSubstrings(in: text.startIndex..., options: [.byWords, .substringNotRequired]) { _, range, _, stop in
            if range.contains(index) { (word, stop) = (range, true) }
        }
        let first = text.distance(from: text.startIndex, to: word.lowerBound)
        let count = text.distance(from: word.lowerBound, to: word.upperBound)
        return (Place(line: place.line, character: first), Place(line: place.line, character: first + count - 1))
    }

    /// The text from one character to another, both included, line by line. Lines in between that stand in another
    /// column are left out.
    func parts(from start: Place, to end: Place) -> [Part] {
        let (first, last) = (min(start, end), max(start, end))
        let column = lines[first.line].box.union(lines[last.line].box)
        return (first.line...last.line).compactMap { index -> Part? in
            let line = lines[index]
            let isEnd = index == first.line || index == last.line
            guard isEnd || (line.box.minX < column.maxX && line.box.maxX > column.minX) else { return nil }
            let from = index == first.line ? line.sharing(first.character).lowerBound : 0
            let to = index == last.line ? line.sharing(last.character).upperBound : line.boxes.count - 1
            return Part(
                text: String(line.text.dropFirst(from).prefix(to - from + 1)),
                box: line.boxes[from...to].reduce(CGRect.null) { $0.union($1) }
            )
        }
    }
}
