// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// What the command-line agents that carry an AI plan (Claude Code, Cursor CLI, Antigravity CLI)
// report during a turn, in one vocabulary for all of them.

import Foundation

nonisolated enum AgentEvent: Equatable, Sendable {
    /// Answer text as it arrives.
    case text(String)
    /// The agent started one of its tools; `name` is as the agent reports it.
    case toolStarted(id: String, name: String)
    /// The plan's allowance, when the agent reports it while it works.
    case planUsage(AIPlanUsage)
    /// How much of the context window the conversation fills.
    case contextUsage(used: Int, size: Int)
    /// The turn is over.
    case turnEnded(AgentTurnEnd)
}

nonisolated enum AgentTurnEnd: Equatable, Sendable {
    case completed
    /// Stopped because Deck asked the agent to stop.
    case cancelled
    /// Ended with an error worth showing as it is.
    case failed(String)
}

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
