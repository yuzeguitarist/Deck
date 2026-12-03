import AppKit
import Testing

/// Viewport highlighting scans only the visible window, resuming from a checkpoint.
/// These properties are what make that exactly equal to highlighting the whole text.
///
/// Definitions. Let T(s) be the token sequence of a full scan of text s, and C(s) the
/// checkpoints recorded during the checkpoint pass.
/// - P1 (no straddling): no token in T(s) strictly contains a checkpoint offset.
/// - P2 (resumability): scanning from checkpoint c with c.state yields exactly the
///   tokens of T(s) that start at or after c.offset.
/// - P3 (viewport equivalence): for any range r, coloring the planned window yields
///   exactly { t ∩ r : t ∈ T(s), t ∩ r ≠ ∅ } in order.
/// P3 assumes no whitespace run longer than the window's context/lookahead margins
/// (4096 units) borders the window; the corpus below satisfies that.
@Suite("Syntax highlighting viewport invariants")
struct SyntaxViewportTests {
    private struct Colored: Equatable {
        let range: NSRange
        let color: NSColor
    }

    private struct SplitMix64: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    private static let adversarial = """
    /* block /* nested */ still comment */ let a = "unterminated
    let b = \"\"\"
    multi "line" string
    \"\"\"
    // line comment with "quotes" and 'ticks'
    x = `template ${y} literal
    spanning lines`; s = 'it''s'; -- sql comment
    <div class="a" id='b'><!-- html comment --></div>
    #!/bin/sh
    echo "$HOME" # hash comment
    @decorator
    def f(x): return f'{x}'
    0x1F 3.14e-2 1_000_000 'c' '\\n'
    """

    /// Real code from this repository plus edge cases, so the scanner sees realistic input.
    private static let corpus: String = {
        let core = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Core")
        let files = ["Text/MarkdownPreviewRenderer.swift", "Storage/SQLiteIntegrity.swift", "Support/Float32LittleEndian.swift"]
        let sources = files.compactMap { try? String(contentsOf: core.appendingPathComponent($0), encoding: .utf8) }
        return ([adversarial] + sources + [adversarial]).joined(separator: "\n")
    }()

    private func fullColors(_ text: String, _ language: SmartTextService.CodeLanguage) -> [Colored] {
        var out: [Colored] = []
        SmartTextService.shared.enumerateSyntaxColors(in: text, language: language) { out.append(Colored(range: $0, color: $1)) }
        return out
    }

    private func windowColors(
        _ units: [UInt16],
        _ range: NSRange,
        _ checkpoints: [SmartTextService.SyntaxCheckpoint],
        _ language: SmartTextService.CodeLanguage
    ) -> [Colored] {
        let plan = SmartTextService.syntaxViewportWindow(for: range, checkpoints: checkpoints, documentLength: units.count)
        let window = Array(units[plan.units.location..<NSMaxRange(plan.units)])
        var out: [Colored] = []
        SmartTextService.shared.enumerateSyntaxColors(
            window: window, windowOffset: plan.units.location, from: plan.checkpoint, covering: range, language: language
        ) { out.append(Colored(range: $0, color: $1)) }
        return out
    }

    nonisolated static let languages = SmartTextService.CodeLanguage.allCases

    @Test("P1 and P2: checkpoints never split a token and resume exactly", arguments: languages)
    func checkpointsAreResumable(language: SmartTextService.CodeLanguage) {
        let text = Self.corpus
        let units = Array(text.utf16)
        let full = fullColors(text, language)
        let checkpoints = SmartTextService.shared.syntaxCheckpoints(in: units, language: language, interval: 997)
        #expect(checkpoints.first?.offset == 0)
        #expect(zip(checkpoints, checkpoints.dropFirst()).allSatisfy { $0.offset < $1.offset })
        #expect(checkpoints.count > 20)

        for checkpoint in checkpoints {
            let c = checkpoint.offset
            #expect(!full.contains { $0.range.location < c && c < NSMaxRange($0.range) }, "token straddles checkpoint \(c)")
        }
        for checkpoint in checkpoints.dropFirst().prefix(40) {
            let tail = NSRange(location: checkpoint.offset, length: units.count - checkpoint.offset)
            var resumed: [Colored] = []
            SmartTextService.shared.enumerateSyntaxColors(
                window: units, windowOffset: 0, from: checkpoint, covering: tail, language: language
            ) { resumed.append(Colored(range: $0, color: $1)) }
            #expect(resumed == full.filter { $0.range.location >= checkpoint.offset })
        }
    }

    @Test("P3: any viewport colors exactly like the full document", arguments: languages)
    func viewportMatchesFullScan(language: SmartTextService.CodeLanguage) {
        let text = Self.corpus
        let units = Array(text.utf16)
        let full = fullColors(text, language)
        let checkpoints = SmartTextService.shared.syntaxCheckpoints(in: units, language: language, interval: 1_499)
        var rng = SplitMix64(state: language.rawValue.utf8.reduce(1469598103934665603) { ($0 ^ UInt64($1)) &* 1099511628211 })

        var ranges = [NSRange(location: 0, length: min(units.count, 3_000)),
                      NSRange(location: max(0, units.count - 3_000), length: min(units.count, 3_000))]
        for _ in 0..<60 {
            let start = Int.random(in: 0..<units.count, using: &rng)
            let length = Int.random(in: 1...min(6_000, units.count - start), using: &rng)
            ranges.append(NSRange(location: start, length: length))
        }
        for range in ranges {
            let expected = full.compactMap { token -> Colored? in
                let clipped = NSIntersectionRange(token.range, range)
                return clipped.length > 0 ? Colored(range: clipped, color: token.color) : nil
            }
            #expect(windowColors(units, range, checkpoints, language) == expected, "range \(range)")
        }
    }

    @Test("Checkpoint pass over a large document stays cheap in memory")
    func checkpointDensity() {
        let units = Array(String(repeating: "let value = compute(42) // note\n", count: 20_000).utf16)
        let checkpoints = SmartTextService.shared.syntaxCheckpoints(in: units, language: .swift)
        // About one checkpoint per 8K units: O(n / interval), not O(tokens).
        #expect(checkpoints.count <= units.count / 8_192 + 2)
        #expect(checkpoints.count >= units.count / (8_192 * 5))
    }

    @Test("Cancelling the checkpoint pass stops early")
    func cancellation() {
        let units = Array(String(repeating: "x = 1\n", count: 200_000).utf16)
        var polls = 0
        let checkpoints = SmartTextService.shared.syntaxCheckpoints(in: units, language: .python) {
            polls += 1
            return polls > 1
        }
        #expect(checkpoints.last!.offset < units.count / 2)
    }
}
