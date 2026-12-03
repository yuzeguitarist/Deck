// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Combine
import Foundation
import SwiftUI

/// Main view model for Orbit: app list, selection and animation state.
@MainActor
final class OrbitViewModel: ObservableObject {
    @Published private(set) var apps: [AppInfo] = []

    @Published var selectedIndex: Int = -1

    @Published var isExpanding = false

    @Published var isFullyExpanded = false

    /// Per-card animation progress (0-1)
    @Published var cardAnimationProgress: [Double] = []

    @Published var anchorPosition: CGPoint = .zero

    private var letterMatchCache: [Character: [Int]] = [:]
    private var currentLetterIndex: [Character: Int] = [:]

    private var visibleCount: Int {
        min(apps.count, OrbitConfig.maxVisibleCards)
    }

    var selectedApp: AppInfo? {
        guard selectedIndex >= 0 && selectedIndex < apps.count else { return nil }
        return apps[selectedIndex]
    }

    var appCount: Int {
        apps.count
    }

    init() {}

    func refreshApps(excludingProcessIdentifier: pid_t? = nil) {
        apps = AppListService.shared.getRunningApps(excludingProcessIdentifier: excludingProcessIdentifier)
        selectedIndex = -1
        resetAnimationState()
        buildLetterCache()
    }

    func setAnchorPosition(_ position: CGPoint) {
        anchorPosition = position
    }

    func startExpandAnimation() {
        isExpanding = true
        isFullyExpanded = false
        let count = visibleCount
        cardAnimationProgress = Array(repeating: 0, count: count)

        for i in 0 ..< count {
            let delay = Double(i) * OrbitConfig.cardStaggerDelay
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self else { return }
                withAnimation(.spring(response: 0.35, dampingFraction: 0.75)) {
                    self.cardAnimationProgress[i] = 1.0
                }
            }
        }

        let totalDuration = 0.4 + Double(count) * OrbitConfig.cardStaggerDelay
        DispatchQueue.main.asyncAfter(deadline: .now() + totalDuration) { [weak self] in
            self?.isExpanding = false
            self?.isFullyExpanded = true
        }
    }

    func startCollapseAnimation(completion: @escaping () -> Void) {
        isFullyExpanded = false
        let count = visibleCount

        for i in (0 ..< count).reversed() {
            let delay = Double(count - 1 - i) * 0.02
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                    self?.cardAnimationProgress[i] = 0
                }
            }
        }

        let totalDuration = 0.35 + Double(count) * 0.02
        DispatchQueue.main.asyncAfter(deadline: .now() + totalDuration) {
            completion()
        }
    }

    // MARK: - Selection Methods

    func selectNext() {
        guard !apps.isEmpty else { return }
        if selectedIndex < 0 {
            selectedIndex = 0
            return
        }
        selectedIndex = (selectedIndex + 1) % apps.count
    }

    func selectPrevious() {
        guard !apps.isEmpty else { return }
        if selectedIndex < 0 {
            selectedIndex = apps.count - 1
            return
        }
        selectedIndex = (selectedIndex - 1 + apps.count) % apps.count
    }

    func selectByNumber(_ number: Int) {
        let index = number - 1
        guard index >= 0 && index < min(9, apps.count) else { return }
        selectedIndex = index
    }

    func selectByIndex(_ index: Int) {
        guard index >= 0 && index < apps.count else { return }
        selectedIndex = index
    }

    /// - Returns: Whether an app matched.
    func selectByLetter(_ letter: Character) -> Bool {
        let upperLetter = letter.uppercased().first ?? letter

        guard let matchingIndices = letterMatchCache[upperLetter], !matchingIndices.isEmpty else {
            return false
        }

        if OrbitConfig.enableLetterCycling {
            let currentCycleIndex = currentLetterIndex[upperLetter] ?? 0
            selectedIndex = matchingIndices[currentCycleIndex]
            currentLetterIndex[upperLetter] = (currentCycleIndex + 1) % matchingIndices.count
        } else {
            selectedIndex = matchingIndices[0]
        }
        return true
    }

    @discardableResult
    func activateSelectedApp() -> Bool {
        guard let app = selectedApp else { return false }
        return app.activate()
    }

    // MARK: - Keyboard Handling

    enum KeyPressResult {
        case unhandled
        case handled
        case activateAndDismiss
    }

    func handleKeyPress(
        _ keyCode: UInt16,
        characters: String?,
        charactersIgnoringModifiers: String?,
        modifierFlags: NSEvent.ModifierFlags
    ) -> KeyPressResult {
        // Esc
        if keyCode == 53 {
            return .unhandled // Let the caller handle closing
        }

        // Return
        if keyCode == 36 {
            activateSelectedApp()
            return .activateAndDismiss
        }

        // Tab
        if keyCode == 48 {
            if modifierFlags.contains(.shift) {
                selectPrevious()
            } else {
                selectNext()
            }
            return .handled
        }

        switch keyCode {
        case 123: // Left arrow
            selectPrevious()
            return .handled
        case 124: // Right arrow
            selectNext()
            return .handled
        case 125: // Down arrow
            selectNext()
            return .handled
        case 126: // Up arrow
            selectPrevious()
            return .handled
        default:
            break
        }

        // Prefer the character that ignores modifiers; with Option/Control the plain character is unstable
        let primaryChar = characters?.first
        let fallbackChar = charactersIgnoringModifiers?.first
        let char: Character? = {
            if let fallback = fallbackChar, (fallback.isLetter || fallback.wholeNumberValue != nil) {
                return fallback
            }
            if let primary = primaryChar, (primary.isLetter || primary.wholeNumberValue != nil) {
                return primary
            }
            return fallbackChar ?? primaryChar
        }()
        guard let char = char else { return .unhandled }

        if let number = char.wholeNumberValue, number >= 1 && number <= 9 {
            selectByNumber(number)
            return .handled
        }

        if char.isLetter {
            if selectByLetter(char) {
                return .handled
            }
            return .handled
        }

        return .unhandled
    }

    // MARK: - Card animation interface (called by the view)

    func getCardAnimationProgress(index: Int) -> Double {
        index < cardAnimationProgress.count ? cardAnimationProgress[index] : 0
    }

    // MARK: - Private Methods

    private func buildLetterCache() {
        letterMatchCache.removeAll()
        currentLetterIndex.removeAll()

        for (index, app) in apps.enumerated() {
            if let letter = app.firstLetter {
                if letterMatchCache[letter] == nil {
                    letterMatchCache[letter] = []
                }
                letterMatchCache[letter]?.append(index)
            }
        }
    }

    private func resetAnimationState() {
        cardAnimationProgress = Array(repeating: 0, count: visibleCount)
        isExpanding = false
        isFullyExpanded = false
    }
}
