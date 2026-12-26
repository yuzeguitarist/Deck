// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Testing

@Suite("Expected look of the panel's background")
struct BackdropEvidenceTests {
    private func evidence(_ seen: [Bool]) -> BackdropEvidence {
        seen.reduce(into: BackdropEvidence()) { $0.note(isDark: $1) }
    }

    @Test("One dark window is no reason to open dark")
    func oneIsNotEnough() {
        #expect(evidence([]).isDark == nil)
        #expect(evidence([true]).isDark == nil)
        #expect(evidence([false, false, true]).isDark == nil)
    }

    @Test("What was seen twice in a row is expected again")
    func repeatedIsExpected() {
        #expect(evidence([true, true]).isDark == true)
        #expect(evidence([false, false]).isDark == false)
        #expect(evidence([false, false, false, true, true, true]).isDark == true)
    }

    @Test("One surprise takes a long habit back")
    func surpriseResets() {
        #expect(evidence(Array(repeating: true, count: 50) + [false]).isDark == nil)
    }

    @Test("A background between light and dark is no evidence")
    func middleIsNotClear() {
        #expect(BackdropAppearanceClassifier.isClear(0.2) && BackdropAppearanceClassifier.isClear(0.8))
        for luma in [0.38, 0.45, 0.52] { #expect(!BackdropAppearanceClassifier.isClear(luma)) }
    }

    @Test("The look that is shown stays unless the background clearly differs")
    func shownLookStays() {
        #expect(BackdropAppearanceClassifier.resolveDark(mode: .system, currentDark: false, systemDark: false, luma: 0.42) == false)
        #expect(BackdropAppearanceClassifier.resolveDark(mode: .system, currentDark: true, systemDark: false, luma: 0.48) == true)
    }
}
