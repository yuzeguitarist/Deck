// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

/// The wave below the cards. It rests when nothing has happened for a while, so an open but untouched
/// panel keeps neither the main thread nor the compositor busy.
struct AmbientBarView: View {
    let selectedID: ClipboardItem.ID?
    @State private var vm = DeckViewModel.shared
    @State private var dataStore = DeckDataStore.shared
    @State private var isShowingCopy = false
    @State private var copies = 0
    @State private var copyTask: Task<Void, Never>?
    @State private var isResting = false
    @State private var restTask: Task<Void, Never>?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let restAfterInactivity: Duration = .seconds(60)

    private var scene: AmbientScene {
        if isShowingCopy { return .newCopy }
        if !vm.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .searching }
        return vm.selectedTagId == 1 ? .idle : .tagSelected
    }

    var body: some View {
        AmbientWave(
            scene: scene,
            copies: copies,
            isAnimating: dataStore.isPanelActive && !isResting && !reduceMotion,
            isDark: colorScheme == .dark
        )
        .frame(height: AmbientWave.height)
        .frame(height: 28)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onAppear { noteActivity() }
        .onChange(of: dataStore.items.count) { oldCount, newCount in
            // More history that loads while scrolling is not news.
            let change = dataStore.lastChangeType
            guard change != .loadMore, change != .loadPrevious else { return }
            noteActivity()
            if newCount > oldCount, oldCount > 0 { showCopy() }
        }
        .onChange(of: vm.query) { _, _ in noteActivity() }
        .onChange(of: vm.selectedTagId) { _, _ in noteActivity() }
        .onChange(of: selectedID) { _, _ in noteActivity() }
        .onChange(of: dataStore.isPanelActive) { _, isActive in
            if isActive { noteActivity() } else { restTask?.cancel() }
        }
        .onDisappear {
            restTask?.cancel()
            copyTask?.cancel()
        }
    }

    private func noteActivity() {
        restTask?.cancel()
        isResting = false
        restTask = Task {
            try? await Task.sleep(for: Self.restAfterInactivity)
            if !Task.isCancelled { isResting = true }
        }
    }

    private func showCopy() {
        copyTask?.cancel()
        isShowingCopy = true
        copies += 1
        copyTask = Task {
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { isShowingCopy = false }
        }
    }
}
