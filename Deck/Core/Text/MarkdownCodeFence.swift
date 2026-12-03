// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

nonisolated struct MarkdownCodeFence {
    private let marker: Character
    private let length: Int
    let info: Substring

    init?(opening line: String) {
        guard let marker = line.first, marker == "`" || marker == "~" else { return nil }
        let marks = line.prefix { $0 == marker }
        guard marks.count >= 3 else { return nil }
        let info = line[marks.endIndex...]
        guard marker != "`" || !info.contains("`") else { return nil }
        self.marker = marker
        self.length = marks.count
        self.info = info
    }

    func closes(on line: String) -> Bool {
        guard line.first == marker else { return false }
        let marks = line.prefix { $0 == marker }
        return marks.count >= length && line[marks.endIndex...].allSatisfy(\.isWhitespace)
    }
}
