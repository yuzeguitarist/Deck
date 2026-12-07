// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import SwiftUI

private enum ASCIIAnimationScene {
    case idle           // Default: wave rows
    case empty          // Empty clipboard: slow checkerboard flash
    case newCopy        // New copy: sparkle
    case searching      // Searching: helix
    case tagSelected    // Tag selected: fast checkerboard flash
    case dataRich       // Data-rich: helix + checkerboard
}

// MARK: - Animation Engine

/// ASCII animation engine: pure functions mapping scene + tick + dynamic width to a single-line string.
private struct ASCIIAnimationEngine {
    // Uses the finer braille frame style from unicode-animations,
    // tiled across the current window width as one ambient bar.
    private static let waveRowsFrames: [String] = [
        "⠖⠉⠉⠑",
        "⡠⠖⠉⠉",
        "⣠⡠⠖⠉",
        "⣄⣠⡠⠖",
        "⠢⣄⣠⡠",
        "⠙⠢⣄⣠",
        "⠉⠙⠢⣄",
        "⠊⠉⠙⠢",
        "⠜⠊⠉⠙",
        "⡤⠜⠊⠉",
        "⣀⡤⠜⠊",
        "⢤⣀⡤⠜",
        "⠣⢤⣀⡤",
        "⠑⠣⢤⣀",
        "⠉⠑⠣⢤",
        "⠋⠉⠑⠣"
    ]

    private static let helixFrames: [String] = [
        "⢌⣉⢎⣉",
        "⣉⡱⣉⡱",
        "⣉⢎⣉⢎",
        "⡱⣉⡱⣉",
        "⢎⣉⢎⣉",
        "⣉⡱⣉⡱",
        "⣉⢎⣉⢎",
        "⡱⣉⡱⣉",
        "⢎⣉⢎⣉",
        "⣉⡱⣉⡱",
        "⣉⢎⣉⢎",
        "⡱⣉⡱⣉",
        "⢎⣉⢎⣉",
        "⣉⡱⣉⡱",
        "⣉⢎⣉⢎",
        "⡱⣉⡱⣉"
    ]

    private static let sparkleFrames: [String] = [
        "⡡⠊⢔⠡",
        "⠊⡰⡡⡘",
        "⢔⢅⠈⢢",
        "⡁⢂⠆⡍",
        "⢔⠨⢑⢐",
        "⠨⡑⡠⠊"
    ]

    private static let checkerboardFrames: [String] = [
        "⢕⢕⢕",
        "⡪⡪⡪",
        "⢊⠔⡡",
        "⡡⢊⠔"
    ]

    private static func frameIndex(_ rawValue: Int, in frames: [String]) -> Int {
        guard !frames.isEmpty else { return 0 }
        let normalized = rawValue % frames.count
        return normalized >= 0 ? normalized : normalized + frames.count
    }

    private static func lineByClamping(_ line: String, to width: Int) -> String {
        if line.count == width { return line }
        if line.count > width {
            return String(line.prefix(width))
        }
        return line + String(repeating: " ", count: width - line.count)
    }

    private static func tiledPatternLine(
        frames: [String],
        tick: Int,
        width: Int,
        speedDivisor: Int,
        phaseStride: Int
    ) -> String {
        let w = max(width, 20)
        guard !frames.isEmpty else { return String(repeating: " ", count: w) }

        let effectiveSpeed = max(speedDivisor, 1)
        let effectivePhase = max(phaseStride, 1)
        let tileWidth = max(frames[0].count, 1)
        let tileCount = max((w / tileWidth) + 3, 1)
        let baseIndex = tick / effectiveSpeed

        var line = String()
        line.reserveCapacity(tileCount * tileWidth)

        for tile in 0..<tileCount {
            let idx = frameIndex(baseIndex + tile * effectivePhase, in: frames)
            line += frames[idx]
        }

        return lineByClamping(line, to: w)
    }

    private static func alternatingPatternLine(
        primaryFrames: [String],
        secondaryFrames: [String],
        tick: Int,
        width: Int,
        primarySpeedDivisor: Int,
        secondarySpeedDivisor: Int
    ) -> String {
        let w = max(width, 20)

        guard !primaryFrames.isEmpty else {
            return tiledPatternLine(
                frames: secondaryFrames,
                tick: tick,
                width: w,
                speedDivisor: secondarySpeedDivisor,
                phaseStride: 1
            )
        }

        guard !secondaryFrames.isEmpty else {
            return tiledPatternLine(
                frames: primaryFrames,
                tick: tick,
                width: w,
                speedDivisor: primarySpeedDivisor,
                phaseStride: 1
            )
        }

        let primaryBase = tick / max(primarySpeedDivisor, 1)
        let secondaryBase = tick / max(secondarySpeedDivisor, 1)

        var line = String()
        line.reserveCapacity(w + max(primaryFrames[0].count, secondaryFrames[0].count))

        var tile = 0
        while line.count < w {
            if tile.isMultiple(of: 2) {
                let idx = frameIndex(primaryBase + tile, in: primaryFrames)
                line += primaryFrames[idx]
            } else {
                let idx = frameIndex(secondaryBase + tile, in: secondaryFrames)
                line += secondaryFrames[idx]
            }
            tile += 1
        }

        return lineByClamping(line, to: w)
    }

    // MARK: Idle — flowing wave rows

    static func renderIdle(tick: Int, width: Int) -> String {
        tiledPatternLine(
            frames: waveRowsFrames,
            tick: tick,
            width: width,
            speedDivisor: 6,
            phaseStride: 2
        )
    }

    // MARK: Empty — slow checker pulse

    static func renderEmpty(tick: Int, width: Int) -> String {
        tiledPatternLine(
            frames: checkerboardFrames,
            tick: tick,
            width: width,
            speedDivisor: 15,
            phaseStride: 1
        )
    }

    // MARK: New Copy — sparkle burst

    static func renderNewCopy(tick: Int, width: Int) -> String {
        tiledPatternLine(
            frames: sparkleFrames,
            tick: tick,
            width: width,
            speedDivisor: 8,
            phaseStride: 2
        )
    }

    // MARK: Searching — helix drift

    static func renderSearching(tick: Int, width: Int) -> String {
        tiledPatternLine(
            frames: helixFrames,
            tick: tick,
            width: width,
            speedDivisor: 5,
            phaseStride: 1
        )
    }

    // MARK: Tag Selected — checkerboard shimmer

    static func renderTagSelected(tick: Int, width: Int) -> String {
        tiledPatternLine(
            frames: checkerboardFrames,
            tick: tick,
            width: width,
            speedDivisor: 10,
            phaseStride: 2
        )
    }

    // MARK: Data Rich — helix + checker hybrid

    static func renderDataRich(tick: Int, width: Int) -> String {
        alternatingPatternLine(
            primaryFrames: helixFrames,
            secondaryFrames: checkerboardFrames,
            tick: tick,
            width: width,
            primarySpeedDivisor: 5,
            secondarySpeedDivisor: 12
        )
    }

    static func render(scene: ASCIIAnimationScene, tick: Int, width: Int) -> String {
        let w = max(width, 20)
        switch scene {
        case .idle:        return renderIdle(tick: tick, width: w)
        case .empty:       return renderEmpty(tick: tick, width: w)
        case .newCopy:     return renderNewCopy(tick: tick, width: w)
        case .searching:   return renderSearching(tick: tick, width: w)
        case .tagSelected: return renderTagSelected(tick: tick, width: w)
        case .dataRich:    return renderDataRich(tick: tick, width: w)
        }
    }

    /// Per-character wipe transition: new scene on the left, old scene on the right.
    static func renderTransition(
        oldScene: ASCIIAnimationScene,
        newScene: ASCIIAnimationScene,
        tick: Int,
        width: Int,
        progress: CGFloat  // 0.0 → 1.0
    ) -> String {
        let w = max(width, 20)
        let oldStr = render(scene: oldScene, tick: tick, width: w)
        let newStr = render(scene: newScene, tick: tick, width: w)
        let cutoff = Int(CGFloat(w) * min(max(progress, 0), 1))
        var oldIndex = oldStr.startIndex
        var newIndex = newStr.startIndex
        var result = String()
        result.reserveCapacity(w)
        for i in 0..<w {
            result.append(i < cutoff ? newStr[newIndex] : oldStr[oldIndex])
            oldIndex = oldStr.index(after: oldIndex)
            newIndex = newStr.index(after: newIndex)
        }
        return result
    }
}

// MARK: - View

private final class ASCIIArtBarInteractionState {
    var sceneResolutionTask: Task<Void, Never>?
}

struct ASCIIArtBarView: View {
    @State private var vm = DeckViewModel.shared
    @State private var dataStore = DeckDataStore.shared
    @State private var frozenTick: Int = 0
    @State private var interaction = ASCIIArtBarInteractionState()

    @State private var scene: ASCIIAnimationScene = .idle
    /// Previous scene while a transition is running
    @State private var previousScene: ASCIIAnimationScene?
    @State private var transitionStart: Date?
    private static let transitionDuration: CGFloat = 0.3
    /// Coalesces decorative scene switches during continuous changes (search, tags) to avoid high-frequency transactions.
    private static let sceneResolutionDebounceInterval: TimeInterval = 0.12

    /// Recovery timer after a temporary newCopy trigger
    @State private var newCopyTimer: Task<Void, Never>?
    /// Item count at the last check (used to detect new copies)
    @State private var lastItemCount: Int = 0
    @State private var charColumns: Int = 120

    /// Approximate width of one character in an 11pt monospaced font
    private static let charWidth: CGFloat = 6.6
    /// Decorative animation is not worth 60fps text layout; 10fps keeps the feel while avoiding SwiftUI text-layout storms.
    private static let activeFrameInterval: TimeInterval = 1.0 / 10.0

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The decoration stops redrawing after this long without activity, so an open
    /// but untouched panel does not keep the main thread and compositor busy.
    private static let restAfterInactivity: UInt64 = 8_000_000_000
    @State private var isResting = false
    @State private var restTask: Task<Void, Never>?

    var body: some View {
        GeometryReader { geo in
            ambientContent
            .onAppear {
                updateCharColumns(for: geo.size.width)
                frozenTick = frameTick(from: Date())
            }
            .onChange(of: geo.size.width) { _, newWidth in
                updateCharColumns(for: newWidth)
            }
        }
        .frame(height: 28)
        .onAppear {
            lastItemCount = dataStore.items.count
            noteActivity()
            resolveScene()
        }
        .onChange(of: dataStore.items.count) { oldCount, newCount in
            noteActivity()
            if newCount > oldCount {
                triggerNewCopy()
            }
            lastItemCount = newCount
            if scene != .newCopy {
                scheduleSceneResolutionIfNeeded()
            }
        }
        .onChange(of: vm.query) { _, _ in
            noteActivity()
            if scene != .newCopy { scheduleSceneResolutionIfNeeded() }
        }
        .onChange(of: vm.selectedTagId) { _, _ in
            noteActivity()
            if scene != .newCopy { scheduleSceneResolutionIfNeeded() }
        }
        .onChange(of: dataStore.isPanelActive) { _, isActive in
            guard !isActive else { noteActivity(); return }
            restTask?.cancel()
            frozenTick = frameTick(from: Date())
        }
        .onDisappear {
            restTask?.cancel()
            restTask = nil
        }
    }

    private func noteActivity() {
        restTask?.cancel()
        if isResting { isResting = false }
        restTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: Self.restAfterInactivity)
            guard !Task.isCancelled else { return }
            frozenTick = frameTick(from: Date())
            isResting = true
        }
    }

    // MARK: - Scene Resolution

    private func resolveScene() {
        let target = computeTargetScene()
        if target != scene {
            switchScene(to: target)
        }
    }

    private func computeTargetScene() -> ASCIIAnimationScene {
        if dataStore.items.isEmpty {
            return .empty
        } else if !vm.query.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines).isEmpty {
            return .searching
        } else if vm.selectedTagId != 1 {
            return .tagSelected
        } else if dataStore.items.count > 50 {
            return .dataRich
        } else {
            return .idle
        }
    }

    private func switchScene(to target: ASCIIAnimationScene) {
        noteActivity()
        previousScene = scene
        transitionStart = Date()
        scene = target
    }

    private func clearTransition() {
        previousScene = nil
        transitionStart = nil
    }

    private func cancelSceneResolutionTask() {
        interaction.sceneResolutionTask?.cancel()
        interaction.sceneResolutionTask = nil
    }

    private func scheduleSceneResolutionIfNeeded() {
        let target = computeTargetScene()
        guard target != scene else {
            cancelSceneResolutionTask()
            return
        }

        cancelSceneResolutionTask()
        interaction.sceneResolutionTask = Task { @MainActor in
            defer { interaction.sceneResolutionTask = nil }
            try? await Task.sleep(nanoseconds: UInt64(Self.sceneResolutionDebounceInterval * 1_000_000_000))
            guard !Task.isCancelled, scene != .newCopy else { return }

            let latestTarget = computeTargetScene()
            guard latestTarget != scene else { return }
            switchScene(to: latestTarget)
        }
    }

    // MARK: - Render Frame

    @ViewBuilder
    private var ambientContent: some View {
        if dataStore.isPanelActive, !isResting, !reduceMotion {
            TimelineView(.periodic(from: .now, by: Self.activeFrameInterval)) { context in
                ambientText(rendered: renderFrame(date: context.date))
            }
        } else {
            ambientText(rendered: renderInactiveFrame())
        }
    }

    private func ambientText(rendered: String) -> some View {
        Text(rendered)
            .font(.system(size: 11, design: .monospaced))
            .foregroundStyle(colorScheme == .dark ? Color.white.opacity(0.35) : Color.black.opacity(0.3))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .frame(maxWidth: .infinity, alignment: .leading)
            .clipped()
            .offset(y: 4)
    }

    private func renderInactiveFrame() -> String {
        ASCIIAnimationEngine.render(scene: scene, tick: frozenTick, width: charColumns)
    }

    private func updateCharColumns(for width: CGFloat) {
        charColumns = max(Int(width / Self.charWidth), 20)
    }

    /// Extracted so the TimelineView closure stays simple enough to avoid compiler type-check timeouts.
    private func renderFrame(date: Date) -> String {
        let tick = frameTick(from: date)

        guard let oldScene = previousScene, let start = transitionStart else {
            return ASCIIAnimationEngine.render(scene: scene, tick: tick, width: charColumns)
        }

        let elapsed = CGFloat(date.timeIntervalSince(start))
        let progress = elapsed / Self.transitionDuration

        if progress >= 1.0 {
            DispatchQueue.main.async { clearTransition() }
            return ASCIIAnimationEngine.render(scene: scene, tick: tick, width: charColumns)
        }

        return ASCIIAnimationEngine.renderTransition(
            oldScene: oldScene,
            newScene: scene,
            tick: tick,
            width: charColumns,
            progress: progress
        )
    }

    private func triggerNewCopy() {
        cancelSceneResolutionTask()
        newCopyTimer?.cancel()
        switchScene(to: .newCopy)
        newCopyTimer = Task { @MainActor in
            try? await Task.sleep(for: .seconds(3))
            if !Task.isCancelled {
                resolveScene()
            }
        }
    }

    /// Converts the current time to a tick count (60fps base, 2x speed multiplier).
    private func frameTick(from date: Date) -> Int {
        Int(date.timeIntervalSinceReferenceDate * 60)
    }
}

#Preview("ASCII Art Bar") {
    VStack {
        Spacer()
        ASCIIArtBarView()
    }
    .frame(width: 800, height: 100)
}
