// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import SwiftUI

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
    /// Item count and head item identity at the last check (so pagination appends do not trigger newCopy).
    @State private var lastItemCount: Int = 0
    @State private var lastHeadItemID: String?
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
    /// The moment the shown frame belongs to. A timer moves it ten times a second while the bar animates;
    /// a periodic TimelineView would keep the display link, and with it the whole panel, at 120 Hz.
    @State private var frameDate = Date()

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
        .allowsHitTesting(false)
        .onAppear {
            lastItemCount = dataStore.items.count
            lastHeadItemID = dataStore.items.first?.uniqueId
            noteActivity()
            resolveScene()
        }
        .onChange(of: dataStore.items.count) { oldCount, newCount in
            let changeType = dataStore.lastChangeType
            let headID = dataStore.items.first?.uniqueId
            let isPagination = changeType == .loadMore || changeType == .loadPrevious
            lastItemCount = newCount
            lastHeadItemID = headID

            // Ignore pagination appends while scrolling so loading more history never restarts the 3s 10Hz animation.
            if isPagination {
                if scene != .newCopy && scene != .dataRich {
                    scheduleSceneResolutionIfNeeded()
                }
                return
            }

            noteActivity()
            if newCount > oldCount, oldCount > 0, headID != nil {
                triggerNewCopy()
            }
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
            newCopyTimer?.cancel()
            newCopyTimer = nil
            cancelSceneResolutionTask()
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

    private var isAnimating: Bool {
        dataStore.isPanelActive && !isResting && !reduceMotion
    }

    @ViewBuilder
    private var ambientContent: some View {
        Group {
            if isAnimating {
                ambientText(rendered: renderFrame(date: max(frameDate, transitionStart ?? .distantPast)))
            } else {
                ambientText(rendered: renderInactiveFrame())
            }
        }
        .task(id: isAnimating) {
            guard isAnimating else { return }
            while !Task.isCancelled {
                if !CardTextSurfacePool.shared.isActivelyScrolling {
                    frameDate = Date()
                }
                try? await Task.sleep(for: .seconds(Self.activeFrameInterval), tolerance: .milliseconds(5))
            }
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

    /// Extracted so the view builder stays simple enough to avoid compiler type-check timeouts.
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
