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
        [\(tooOld)] [ERROR] [Source.swift:1] Old error outside 24h window
        [\(inWindow)] [INFO] [Source.swift:2] Informational line should be ignored
        [\(inWindow)] [WARNING] [Source.swift:3] Valid warning in window
        [ERROR] [Source.swift:4] Missing timestamp line must be dropped
        [\(exactEnd)] [ERROR] [Source.swift:5] Crash in window
        [\(future)] [ERROR] [Source.swift:6] Future timestamp outside window
        """

        let result = DiagnosticsLogSanitizer.filterAndSanitizeLines(content, from: from, to: to)
        #expect(result.truncatedByCount == false)
        #expect(result.lines.count == 2)
        #expect(result.lines == ["[\(inWindow)] [WARNING] [Source.swift:3]", "[\(exactEnd)] [ERROR] [Source.swift:5]"])
    }

    @Test("Scrubs macOS user home paths and bearer tokens from uploaded log lines")
    func scrubsUserPathsAndBearerTokens() {
        let now = Date(timeIntervalSince1970: 1_765_400_000)
        let from = now.addingTimeInterval(-3600)
        let ts = now.ISO8601Format()

        let content = """
        [\(ts)] [ERROR] [Source.swift:1] Failed reading /Users/example/Documents/secret.txt and file:///Users/username/Library/Deck
        [\(ts)] [WARNING] [Source.swift:2] Upstream rejected Authorization: Bearer sk-live-secret1234567890
        [\(ts)] [WARNING] [Source.swift:3] Short token rejected Authorization: Bearer secret
        """

        let result = DiagnosticsLogSanitizer.filterAndSanitizeLines(content, from: from, to: now)
        #expect(result.lines == [
            "[\(ts)] [ERROR] [Source.swift:1]",
            "[\(ts)] [WARNING] [Source.swift:2]",
            "[\(ts)] [WARNING] [Source.swift:3]"
        ])
    }

    @Test("Reports retain only the source location and numeric error code")
    func omitsMessageBodies() {
        let now = Date(timeIntervalSince1970: 1_765_400_000)
        let ts = now.ISO8601Format()
        let content = """
        [\(ts)] [ERROR] [SmartRulesView.swift:174] handleImport(_:) - Import failed for Private.txt: file:///Volumes/Data/Private.txt
        [\(ts)] [WARNING] [DataExportService.swift:223] export - Export failed at /Users/example/Documents/Private.zip
        [\(ts)] [ERROR] [AppDelegate+OpenURL.swift:74] open - Unknown deck://save?text=Private
        [\(ts)] [ERROR] [SmartRulesView.swift:173] code=-260
        """
        let result = DiagnosticsLogSanitizer.filterAndSanitizeLines(content, from: now, to: now)
        #expect(result.lines == [
            "[\(ts)] [ERROR] [SmartRulesView.swift:174]",
            "[\(ts)] [WARNING] [DataExportService.swift:223]",
            "[\(ts)] [ERROR] [AppDelegate+OpenURL.swift:74]",
            "[\(ts)] [ERROR] [SmartRulesView.swift:173] code=-260"
        ])
    }

    @Test("Caps retained lines to 200 most recent entries")
    func capsToTwoHundredLines() {
        let now = Date(timeIntervalSince1970: 1_765_400_000)
        let from = now.addingTimeInterval(-3600)
        let ts = now.ISO8601Format()

        let lines = (0..<250).map { "[\(ts)] [ERROR] [Source.swift:\($0)]" }.joined(separator: "\n")
        let result = DiagnosticsLogSanitizer.filterAndSanitizeLines(lines, from: from, to: now)
        #expect(result.truncatedByCount == true)
        #expect(result.lines.count == 200)
        #expect(result.lines.first?.hasSuffix("[Source.swift:50]") == true)
        #expect(result.lines.last?.hasSuffix("[Source.swift:249]") == true)
    }
}
