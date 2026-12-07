// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Combine
import Foundation
import SwiftUI

@MainActor
final class ClipboardRingViewModel: ObservableObject {
    static let maxVisibleCards = 9

    enum LoadState: Equatable {
        case idle
        case loading
        case loaded
        case empty
        case failed(String)
    }

    @Published private(set) var items: [DeckOrbitClipboardSummary] = []
    @Published var selectedIndex: Int = -1
    @Published var isExpanding = false
    @Published var isFullyExpanded = false
    @Published var cardAnimationProgress: [Double] = []
    @Published private(set) var cardDragStates: [String: CardDragState] = [:]
    @Published private(set) var cardDissolveProgress: [String: Double] = [:]
    @Published var airDropIndicatorState: AirDropIndicatorState = .hidden
    @Published var loadState: LoadState = .idle

    var onLoadFailure: (() -> Void)?

    private var isPresentationActive = false
    private var pendingStartAnimation = false

    private var airDropToBlackHoleTimer: Timer?
    private var activeDropId: String?

    private let bridgeClient = OrbitBridgeClient.shared
    private let decoder = JSONDecoder()

    private var visibleCount: Int {
        min(items.count, Self.maxVisibleCards)
    }

    var selectedItem: DeckOrbitClipboardSummary? {
        guard selectedIndex >= 0 && selectedIndex < items.count else { return nil }
        return items[selectedIndex]
    }

    func loadItemsForRing() {
        loadState = .loading
        pendingStartAnimation = false
        fetchItems(attempt: 0)
    }

    func resetState() {
        items = []
        selectedIndex = -1
        loadState = .idle
        isPresentationActive = false
        pendingStartAnimation = false
        resetAnimationState()
    }

    func activatePresentation() {
        isPresentationActive = true
        if pendingStartAnimation {
            pendingStartAnimation = false
            startExpandAnimation()
        }
    }

    func deactivatePresentation() {
        isPresentationActive = false
    }

    func startExpandAnimation() {
        isExpanding = true
        isFullyExpanded = false
        let count = visibleCount
        cardAnimationProgress = Array(repeating: 0, count: count)

        for i in 0 ..< count {
            let delay = Double(i) * OrbitConfig.cardStaggerDelay
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                withAnimation(.spring(response: 0.35, dampingFraction: 0.75)) {
                    self?.cardAnimationProgress[i] = 1.0
                }
            }
        }

        let totalDuration = 0.4 + Double(count) * OrbitConfig.cardStaggerDelay
        DispatchQueue.main.asyncAfter(deadline: .now() + totalDuration) { [weak self] in
            self?.isExpanding = false
            self?.isFullyExpanded = true
        }
    }

    private func fetchItems(attempt: Int) {
        bridgeClient.fetchRecentItems(limit: Self.maxVisibleCards) { [weak self] result in
            guard let self else { return }
            Task { @MainActor in
                switch result {
                case .success(let data):
                    do {
                        let decoded = try self.decoder.decode([DeckOrbitClipboardSummary].self, from: data)
                        self.items = decoded
                    } catch {
                        print("ClipboardRingViewModel: Failed to decode items: \(error)")
                        self.items = []
                        if attempt == 0 {
                            self.fetchItems(attempt: 1)
                            return
                        }
                        self.loadState = .failed(error.localizedDescription)
                        self.onLoadFailure?()
                        return
                    }
                case .failure(let error):
                    print("ClipboardRingViewModel: Failed to fetch items: \(error)")
                    self.items = []
                    if attempt == 0 {
                        self.fetchItems(attempt: 1)
                        return
                    }
                    self.loadState = .failed(error.localizedDescription)
                    self.onLoadFailure?()
                    return
                }

                if self.items.isEmpty {
                    self.selectedIndex = -1
                    self.loadState = .empty
                    self.resetAnimationState()
                    self.pendingStartAnimation = false
                    self.onLoadFailure?()
                    return
                }

                self.selectedIndex = 0
                self.loadState = .loaded
                self.resetAnimationState()
                if self.isPresentationActive {
                    self.startExpandAnimation()
                } else {
                    self.pendingStartAnimation = true
                }
            }
        }
    }

    enum KeyPressResult {
        case unhandled
        case handled
    }

    func handleKeyPress(
        _ keyCode: UInt16,
        characters: String?,
        charactersIgnoringModifiers: String?,
        modifierFlags: NSEvent.ModifierFlags
    ) -> KeyPressResult {
        if keyCode == 48 { // Tab
            if modifierFlags.contains(.shift) {
                selectPrevious()
            } else {
                selectNext()
            }
            return .handled
        }

        switch keyCode {
        case 123, 126: // Left / Up
            selectPrevious()
            return .handled
        case 124, 125: // Right / Down
            selectNext()
            return .handled
        default:
            break
        }

        let primaryChar = characters?.first
        let fallbackChar = charactersIgnoringModifiers?.first
        let char: Character? = {
            if let fallback = fallbackChar, fallback.wholeNumberValue != nil {
                return fallback
            }
            if let primary = primaryChar, primary.wholeNumberValue != nil {
                return primary
            }
            return fallbackChar ?? primaryChar
        }()
        guard let char else { return .unhandled }

        if let number = char.wholeNumberValue, number >= 1 && number <= 9 {
            selectByNumber(number)
            return .handled
        }

        return .unhandled
    }

    func selectNext() {
        guard !items.isEmpty else { return }
        if selectedIndex < 0 {
            selectedIndex = 0
            return
        }
        selectedIndex = (selectedIndex + 1) % items.count
    }

    func selectPrevious() {
        guard !items.isEmpty else { return }
        if selectedIndex < 0 {
            selectedIndex = items.count - 1
            return
        }
        selectedIndex = (selectedIndex - 1 + items.count) % items.count
    }

    func selectByNumber(_ number: Int) {
        let index = number - 1
        guard index >= 0 && index < min(Self.maxVisibleCards, items.count) else { return }
        selectedIndex = index
    }

    func selectByIndex(_ index: Int) {
        guard index >= 0 && index < items.count else { return }
        selectedIndex = index
    }

    func copySelectedItem(completion: @escaping (Bool) -> Void) {
        guard let item = selectedItem else {
            completion(false)
            return
        }

        bridgeClient.copyItem(item.uniqueId) { result in
            switch result {
            case .success(let success):
                completion(success)
            case .failure(let error):
                print("ClipboardRingViewModel: Copy failed: \(error)")
                completion(false)
            }
        }
    }

    func deleteSelectedItem() {
        guard let item = selectedItem else { return }
        let itemId = item.uniqueId
        deleteItems([itemId])
        let currentOffset = cardDragStates[itemId]?.offset ?? .zero
        cardDragStates[itemId] = .dissolving(offset: currentOffset)
        startDissolveAnimation(for: itemId) { [weak self] in
            guard let self else { return }
            withAnimation(.spring(response: 0.45, dampingFraction: 0.75)) {
                self.removeItem(withId: itemId)
            }
        }
    }

    // MARK: - Drag handling

    func getCardAnimationProgress(index: Int) -> Double {
        index < cardAnimationProgress.count ? cardAnimationProgress[index] : 0
    }

    func getCardDragState(itemId: String) -> CardDragState {
        cardDragStates[itemId] ?? .idle
    }

    func getCardDissolveProgress(itemId: String) -> Double {
        cardDissolveProgress[itemId] ?? 0
    }

    func updateCardDragState(itemId: String, state: CardDragState) {
        cardDragStates[itemId] = state

        switch state {
        case .idle:
            if activeDropId == itemId {
                resetDropIndicator()
            }
        case .dragging:
            if activeDropId == itemId {
                resetDropIndicator()
            }
        case .nearBlackHole:
            handleCardNearCenter(itemId: itemId)
        case .releasedInBlackHole(let offset):
            handleCardReleasedInCenter(itemId: itemId, finalOffset: offset)
        case .dissolving:
            break
        }
    }

    private func handleCardNearCenter(itemId: String) {
        if activeDropId == itemId, airDropIndicatorState != .hidden {
            return
        }

        activeDropId = itemId

        if airDropIndicatorState == .hidden {
            airDropIndicatorState = .airdrop
            startAirDropToBlackHoleTimer()
        }
    }

    private func handleCardReleasedInCenter(itemId: String, finalOffset: CGSize) {
        cancelAirDropToBlackHoleTimer()

        guard let index = items.firstIndex(where: { $0.uniqueId == itemId }) else {
            resetDropIndicator()
            return
        }

        enum DropAction {
            case share
            case delete
            case none
        }

        let action: DropAction
        switch airDropIndicatorState {
        case .morphingToBlackHole, .blackHole:
            action = .delete
        case .airdrop:
            action = .share
        case .hidden:
            action = .none
        }

        switch action {
        case .delete:
            deleteItems([items[index].uniqueId])
            airDropIndicatorState = .blackHole
            cardDragStates[itemId] = .dissolving(offset: finalOffset)
            startDissolveAnimation(for: itemId) { [weak self] in
                guard let self else { return }
                withAnimation(.spring(response: 0.45, dampingFraction: 0.75)) {
                    self.removeItem(withId: itemId)
                }
                if self.activeDropId == itemId {
                    self.resetDropIndicator()
                }
            }
        case .share:
            shareItem(at: index)
            resetDropIndicator()
            withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) {
                cardDragStates[itemId] = .idle
            }
        case .none:
            resetDropIndicator()
            withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) {
                cardDragStates[itemId] = .idle
            }
        }
    }

    private func shareItem(at index: Int) {
        let item = items[index]
        bridgeClient.fetchItemPayload(item.uniqueId) { [weak self] result in
            Task { @MainActor [weak self] in
                guard let self else { return }
                switch result {
                case .success(let data):
                    do {
                        let payload = try self.decoder.decode(DeckOrbitClipboardPayload.self, from: data)
                        ClipboardShareService.shared.share(payload: payload) { success in
                            if !success {
                                print("ClipboardRingViewModel: Share failed for \(payload.uniqueId)")
                            }
                        }
                    } catch {
                        print("ClipboardRingViewModel: Failed to decode payload: \(error)")
                    }
                case .failure(let error):
                    print("ClipboardRingViewModel: Fetch payload failed: \(error)")
                }
            }
        }
    }

    private func deleteItems(_ ids: [String]) {
        bridgeClient.deleteItems(ids) { result in
            if case .failure(let error) = result {
                print("ClipboardRingViewModel: Delete failed: \(error)")
            }
        }
    }

    private func startAirDropToBlackHoleTimer() {
        cancelAirDropToBlackHoleTimer()

        airDropToBlackHoleTimer = Timer.scheduledTimer(
            withTimeInterval: OrbitConfig.airDropToBlackHoleDelay,
            repeats: false
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.airDropIndicatorState = .morphingToBlackHole
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                    guard let self else { return }
                    self.airDropIndicatorState = .blackHole
                }
            }
        }
    }

    private func cancelAirDropToBlackHoleTimer() {
        airDropToBlackHoleTimer?.invalidate()
        airDropToBlackHoleTimer = nil
    }

    private func resetDropIndicator() {
        activeDropId = nil
        cancelAirDropToBlackHoleTimer()
        airDropIndicatorState = .hidden
    }

    private func startDissolveAnimation(for itemId: String, completion: @escaping @MainActor @Sendable () -> Void) {
        cardDissolveProgress[itemId] = 0

        let duration = OrbitConfig.dissolveDuration
        let startTime = CACurrentMediaTime()

        Timer.scheduledTimer(withTimeInterval: 1.0 / 60.0, repeats: true) { [weak self] timer in
            guard let self else {
                timer.invalidate()
                return
            }

            let elapsed = CACurrentMediaTime() - startTime
            let progress = min(1.0, elapsed / duration)

            Task { @MainActor in
                self.cardDissolveProgress[itemId] = progress
            }

            if progress >= 1.0 {
                timer.invalidate()
                Task { @MainActor in
                    completion()
                }
            }
        }
    }

    private func removeItem(withId itemId: String) {
        guard let index = items.firstIndex(where: { $0.uniqueId == itemId }) else { return }

        cardDragStates.removeValue(forKey: itemId)
        cardDissolveProgress.removeValue(forKey: itemId)
        if index < cardAnimationProgress.count {
            cardAnimationProgress.remove(at: index)
        }

        if activeDropId == itemId {
            activeDropId = nil
        }

        items.remove(at: index)

        if selectedIndex == index {
            selectedIndex = items.isEmpty ? -1 : min(index, items.count - 1)
        } else if selectedIndex > index {
            selectedIndex -= 1
        }

        syncVisibleCardAnimationProgress()
    }

    private func syncVisibleCardAnimationProgress() {
        let count = visibleCount
        guard cardAnimationProgress.count != count else { return }
        let value = isFullyExpanded ? 1.0 : 0.0
        cardAnimationProgress = Array(repeating: value, count: count)
    }

    private func resetAnimationState() {
        cardAnimationProgress = Array(repeating: 0, count: visibleCount)
        isExpanding = false
        isFullyExpanded = false
        cardDragStates.removeAll()
        cardDissolveProgress.removeAll()
        resetDropIndicator()
    }
}
