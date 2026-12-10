// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Newline-delimited JSON, the framing both agent protocols use: a byte stream split into lines,
// and JSON objects written and read as single lines.

import Foundation

/// Splits a byte stream into lines, for protocols that send one JSON object per line.
nonisolated struct AgentLineBuffer: Sendable {
    static let defaultMaxLineBytes = 4 * 1024 * 1024

    let maxLineBytes: Int
    private var pending = Data()
    private var discardingOversizedLine = false

    init(maxLineBytes: Int = defaultMaxLineBytes) {
        self.maxLineBytes = max(1, maxLineBytes)
    }

    /// Adds `chunk` and returns the lines it completed, without their line ends.
    /// Any single line exceeding `maxLineBytes` is discarded until the next newline to prevent OOM (CLI-11).
    mutating func append(_ chunk: Data) -> [Data] {
        guard !chunk.isEmpty else { return [] }
        var lines: [Data] = []
        var cursor = chunk.startIndex

        while cursor < chunk.endIndex {
            if let nl = chunk[cursor...].firstIndex(of: 0x0A) {
                if discardingOversizedLine {
                    discardingOversizedLine = false
                    pending.removeAll(keepingCapacity: false)
                } else {
                    let segment = chunk[cursor..<nl]
                    if pending.count + segment.count <= maxLineBytes {
                        var line: Data
                        if pending.isEmpty {
                            line = Data(segment)
                        } else {
                            line = pending
                            line.append(segment)
                            pending.removeAll(keepingCapacity: true)
                        }
                        if line.last == 0x0D { line.removeLast() }
                        if !line.isEmpty { lines.append(line) }
                    } else {
                        pending.removeAll(keepingCapacity: false)
                    }
                }
                cursor = chunk.index(after: nl)
            } else {
                if !discardingOversizedLine {
                    let remainder = chunk[cursor...]
                    if pending.count + remainder.count > maxLineBytes {
                        discardingOversizedLine = true
                        pending.removeAll(keepingCapacity: false)
                    } else {
                        pending.append(remainder)
                    }
                }
                break
            }
        }
        return lines
    }

    /// The unterminated last line when the stream ends, if there is one.
    mutating func finish() -> Data? {
        defer {
            pending.removeAll(keepingCapacity: false)
            discardingOversizedLine = false
        }
        guard !discardingOversizedLine else { return nil }
        var line = pending
        if line.last == 0x0D { line.removeLast() }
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
