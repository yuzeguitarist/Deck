// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import Testing

@Suite("Diagnostics log sanitizer security")
struct DiagnosticsSecurityTests {
    @Test("Filters strictly to the requested 24-hour time window and drops undated lines")
    func filtersStrictlyByWindow() {
        let to = Date(timeIntervalSince1970: 1_765_400_000)
        let from = to.addingTimeInterval(-86_400)

        let tooOld = from.addingTimeInterval(-10).ISO8601Format()
        let inWindow = from.addingTimeInterval(3_600).ISO8601Format()
        let exactEnd = to.ISO8601Format()
        let future = to.addingTimeInterval(10).ISO8601Format()

        let content = """
        [\(tooOld)] [ERROR] Old error outside 24h window
        [\(inWindow)] [INFO] Informational line should be ignored
        [\(inWindow)] [WARNING] Valid warning in window
        [ERROR] Missing timestamp line must be dropped
        [\(exactEnd)] [ERROR] Crash in window
        [\(future)] [ERROR] Future timestamp outside window
        """

        let result = DiagnosticsLogSanitizer.filterAndSanitizeLines(content, from: from, to: to)
        #expect(result.truncatedByCount == false)
        #expect(result.lines.count == 2)
        #expect(result.lines[0].contains("Valid warning in window"))
        #expect(result.lines[1].contains("Crash in window"))
    }

    @Test("Scrubs macOS user home paths and bearer tokens from uploaded log lines")
    func scrubsUserPathsAndBearerTokens() {
        let now = Date(timeIntervalSince1970: 1_765_400_000)
        let from = now.addingTimeInterval(-3600)
        let ts = now.ISO8601Format()

        let content = """
        [\(ts)] [ERROR] Failed reading /Users/example/Documents/secret.txt and file:///Users/username/Library/Deck
        [\(ts)] [WARNING] Upstream rejected Authorization: Bearer sk-live-secret1234567890
        [\(ts)] [WARNING] Short token rejected Authorization: Bearer secret
        """

        let result = DiagnosticsLogSanitizer.filterAndSanitizeLines(content, from: from, to: now)
        #expect(result.lines.count == 3)
        #expect(!result.lines[0].contains("/Users/example"))
        #expect(!result.lines[0].contains("/Users/username"))
        #expect(result.lines[0].contains("~/Documents/secret.txt"))
        #expect(result.lines[0].contains("file://~/Library/Deck"))
        #expect(!result.lines[1].contains("sk-live-secret1234567890"))
        #expect(result.lines[1].contains("Bearer <redacted>"))
        #expect(!result.lines[2].contains("secret"))
        #expect(result.lines[2].contains("Bearer <redacted>"))
    }

    @Test("Caps retained lines to 200 most recent entries")
    func capsToTwoHundredLines() {
        let now = Date(timeIntervalSince1970: 1_765_400_000)
        let from = now.addingTimeInterval(-3600)
        let ts = now.ISO8601Format()

        let lines = (0..<250).map { "[\(ts)] [ERROR] Entry \($0)" }.joined(separator: "\n")
        let result = DiagnosticsLogSanitizer.filterAndSanitizeLines(lines, from: from, to: now)
        #expect(result.truncatedByCount == true)
        #expect(result.lines.count == 200)
        #expect(result.lines.first?.contains("Entry 50") == true)
        #expect(result.lines.last?.contains("Entry 249") == true)
    }
}
