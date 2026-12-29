// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

/// The previous release’s privacy boundary, kept only as an independent reference for regression tests.
nonisolated enum DiagnosticsLogSanitizer {
    private static let maxLinesPerFile = 200
    private static let isoWithFractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    private static let isoWithoutFractional = Date.ISO8601FormatStyle(includingFractionalSeconds: false)

    static func filterAndSanitizeLines(
        _ content: String,
        from: Date,
        to: Date
    ) -> (lines: [String], truncatedByCount: Bool) {
        let entry = #/\[([^\]]+)\] \[(ERROR|WARNING)\] \[([A-Za-z][A-Za-z0-9_+-]*\.swift):([0-9]+)\](?: code=(-?[0-9]+)$)?/#
        var matched: [String] = []
        for line in content.split(whereSeparator: \.isNewline) {
            guard let match = line.prefixMatch(of: entry) else { continue }
            let (_, time, level, source, number, code) = match.output
            let raw = String(time)
            guard let timestamp = (try? isoWithFractional.parse(raw)) ?? (try? isoWithoutFractional.parse(raw)),
                  timestamp >= from, timestamp <= to, let lineNumber = UInt(number) else { continue }
            var event = "[\(timestamp.ISO8601Format())] [\(level)] [\(source):\(lineNumber)]"
            if let code, let value = Int(code) { event += " code=\(value)" }
            matched.append(event)
        }
        return (Array(matched.suffix(maxLinesPerFile)), matched.count > maxLinesPerFile)
    }
}
