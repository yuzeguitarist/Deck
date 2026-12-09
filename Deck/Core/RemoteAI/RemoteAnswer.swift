// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

/// An answer as another device shows it: what the person asked, what was said and which tools were
/// used, in the order they came.
nonisolated struct RemoteAnswer: Equatable, Sendable {
    struct Entry: Equatable, Sendable {
        enum Role: Equatable, Sendable { case person, assistant, tool }
        enum Outcome: Equatable, Sendable { case running, done, failed, denied }

        /// Stays the same while the entry grows.
        var id: String
        var role: Role
        var text: String
        var detail: String?
        var tool: String?
        var outcome: Outcome?
    }

    private(set) var entries: [Entry] = []
    /// Where the calls of tools are, by the id that the model gave them.
    private var calls: [String: Int] = [:]

    var hasText: Bool { entries.contains { $0.role == .assistant } }

    mutating func ask(_ text: String, about detail: String? = nil) {
        entries = [Entry(id: "question", role: .person, text: text, detail: detail)]
    }

    /// A text goes on until a tool is used. What comes after the tool is a new one.
    mutating func write(_ delta: String) {
        if let last = entries.indices.last, entries[last].role == .assistant {
            entries[last].text += delta
        } else {
            let start = delta.drop(while: \.isWhitespace)
            guard !start.isEmpty else { return }
            entries.append(Entry(id: "text \(entries.count)", role: .assistant, text: String(start)))
        }
    }

    /// A tool that was called, or how far a call has got.
    mutating func use(_ tool: String, call: String, title: String, detail: String?, outcome: Entry.Outcome) {
        endText()
        // Some models use the same ids again in their next round.
        if let index = calls[call], entries[index].outcome == .running || outcome != .running {
            entries[index].text = title
            entries[index].detail = detail
            entries[index].outcome = outcome
        } else {
            calls[call] = entries.count
            entries.append(Entry(id: "tool \(entries.count)", role: .tool, text: title, detail: detail, tool: tool, outcome: outcome))
        }
    }

    /// Nothing more comes. Tools that did not get to an end are left out, as they are in the saved chat.
    mutating func end() {
        endText()
        entries.removeAll { $0.outcome == .running }
        calls = [:]
    }

    private mutating func endText() {
        guard let last = entries.indices.last, entries[last].role == .assistant else { return }
        while entries[last].text.last?.isWhitespace == true { entries[last].text.removeLast() }
    }

    // MARK: - Length

    /// What the entries take in JSON besides their texts.
    private static let frame = 120
    private static let mark = Entry(id: "cut", role: .assistant, text: "…")

    /// The newest entries, as many as fit into `limit` bytes of JSON. Where something is missing
    /// before them, a mark says so.
    static func newest(of entries: [Entry], limit: Int, most: Int = .max) -> [Entry] {
        var kept: [Entry] = []
        var left = limit - size(of: mark)
        for entry in entries.reversed() {
            guard kept.count < most else { break }
            let size = size(of: entry)
            if size <= left {
                kept.append(entry)
                left -= size
                continue
            }
            let room = left - (size - self.size(of: entry.text))
            if entry.role != .tool, room > 0 {
                var cut = entry
                cut.text = end(of: entry.text, limit: room)
                kept.append(cut)
                return [mark] + kept.reversed()
            }
            break
        }
        return kept.count < entries.count ? [mark] + kept.reversed() : entries
    }

    private static func size(of entry: Entry) -> Int {
        frame + [entry.id, entry.text, entry.detail ?? "", entry.tool ?? ""].map(size).reduce(0, +)
    }

    /// The bytes a text takes in a JSON string.
    static func size(of text: some StringProtocol) -> Int {
        text.utf8.reduce(0) { sum, byte in
            switch byte {
            case 0x08, 0x09, 0x0A, 0x0C, 0x0D, UInt8(ascii: "\""), UInt8(ascii: "\\"), UInt8(ascii: "/"): sum + 2
            case ..<0x20: sum + 6
            default: sum + 1
            }
        }
    }

    private static func end(of text: String, limit: Int) -> String {
        var left = limit
        var start = text.endIndex
        while start > text.startIndex {
            let before = text.index(before: start)
            left -= size(of: text[before..<start])
            guard left >= 0 else { break }
            start = before
        }
        return String(text[start...])
    }
}
