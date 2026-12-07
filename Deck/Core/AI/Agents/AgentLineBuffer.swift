// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Newline-delimited JSON, the framing both agent protocols use: a byte stream split into lines,
// and JSON objects written and read as single lines.

import Foundation

/// Splits a byte stream into lines, for protocols that send one JSON object per line.
nonisolated struct AgentLineBuffer: Sendable {
    private var pending = Data()

    /// Adds `chunk` and returns the lines it completed, without their line ends.
    mutating func append(_ chunk: Data) -> [Data] {
        guard !chunk.isEmpty else { return [] }
        let searchStart = pending.count
        pending.append(chunk)
        guard pending[pending.index(pending.startIndex, offsetBy: searchStart)...].contains(0x0A) else { return [] }
        var lines: [Data] = []
        var lineStart = pending.startIndex
        for index in pending.indices where pending[index] == 0x0A {
            var line = pending[lineStart..<index]
            if line.last == 0x0D { line = line.dropLast() }
            if !line.isEmpty { lines.append(Data(line)) }
            lineStart = pending.index(after: index)
        }
        pending = Data(pending[lineStart...])
        return lines
    }

    /// The unterminated last line when the stream ends, if there is one.
    mutating func finish() -> Data? {
        defer { pending = Data() }
        var line = pending
        if line.last == 0x0D { line = line.dropLast() }
        return line.isEmpty ? nil : Data(line)
    }
}

/// JSON objects written as single lines.
nonisolated enum AgentJSONLine {
    /// `object` as one line of JSON ending in a newline. Slashes are left unescaped.
    static func encode(_ object: [String: Any]) -> Data {
        var data = (try? JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes])) ?? Data("{}".utf8)
        data.append(0x0A)
        return data
    }

    static func decode(_ line: Data) -> [String: Any]? {
        try? JSONSerialization.jsonObject(with: line) as? [String: Any]
    }
}
