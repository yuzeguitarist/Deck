// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Combine
import DeckSync
import Foundation

/// Tells the other devices which models and chats this Mac has: at once, and whenever that changes.
@MainActor
final class RemoteAIDesk {
    private static let mostChats = 40
    /// Messages in iCloud are deleted after a day.
    private static let renewal: TimeInterval = 12 * 3600

    private var last: RelayDesk?
    private var pace = ReportPace()
    private let send: (RelayDesk) async -> Void
    private let change: AsyncStream<Void>.Continuation
    private var subscriptions: Set<AnyCancellable> = []

    init(timing: RemoteAIService.Timing, send: @escaping (RelayDesk) async -> Void) {
        self.send = send
        // Several changes usually come together.
        let (changes, change) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        self.change = change
        NotificationCenter.default.publisher(for: .aiConversationChanged).sink { _ in change.yield() }.store(in: &subscriptions)
        AIAccountStore.shared.objectWillChange.sink { change.yield() }.store(in: &subscriptions)
        // Defaults notifications arrive on the writer's queue. Only the stream consumer needs the main actor.
        NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification).sink { @Sendable _ in change.yield() }.store(in: &subscriptions)
        Timer.publish(every: Self.renewal, tolerance: Self.renewal / 10, on: .main, in: .common).autoconnect()
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.sendAgain() } }.store(in: &subscriptions)
        let work = Task { [weak self] in
            await self?.post()
            for await _ in changes {
                guard let pace = self?.pace else { return }
                try? await Task.sleep(for: max(timing.deskDelay, pace.wait(at: .now, pause: timing.deskPause)))
                guard !Task.isCancelled else { return }
                await self?.post()
            }
        }
        AnyCancellable(work.cancel).store(in: &subscriptions)
    }

    /// Although nothing has changed.
    func sendAgain() {
        last = nil
        change.yield()
    }

    private func post() async {
        let desk = await Self.current()
        guard desk != last, !Task.isCancelled else { return }
        last = desk
        pace.sent(at: .now)
        await send(desk)
    }

    /// Account catalogs supersede old defaults. A custom API may use an unlisted deployment name.
    static func currentModel(_ model: String, for provider: AIProviderType) -> String {
        switch provider {
        case .chatgpt, .claude, .cursor, .gemini:
            let choices = AIAccountStore.shared.models(for: provider)
            guard let first = choices.first, !choices.contains(where: { $0.id == model }) else { return model }
            return first.id
        case .openaiAPI, .anthropic, .openRouter, .compatible, .ollama:
            return model
        }
    }

    static func current() async -> RelayDesk {
        let store = AIAccountStore.shared
        var models = store.providers.filter(store.isUsable).flatMap { provider in
            store.models(for: provider).map { RelayModel(provider: provider.rawValue, model: $0.id, name: $0.name, providerName: provider.displayName) }
        }
        var selected: RelayModel?
        if store.isUsable(store.selection.provider), !store.selection.model.isEmpty {
            let provider = store.selection.provider
            let model = currentModel(store.selection.model, for: provider)
            selected = models.first { $0.provider == provider.rawValue && $0.model == model }
            if selected == nil {
                let custom = RelayModel(provider: provider.rawValue, model: model, name: model, providerName: provider.displayName)
                models.append(custom)
                selected = custom
            }
        }
        var efforts: [String: [String]] = [:]
        for provider in store.providers.filter(store.isUsable) {
            for model in store.models(for: provider) where !model.efforts.isEmpty {
                efforts[RelayModel(provider: provider.rawValue, model: model.id, name: "", providerName: "").id] = model.efforts
            }
        }
        let effort = selected.flatMap { efforts[$0.id]?.contains(store.selection.effort) == true ? store.selection.effort : nil }
        let chats = await AIService.shared.listConversations(query: "", cursor: nil, limit: mostChats).items
        return RelayDesk(
            models: models, selected: selected,
            chats: chats.map { RelayDesk.Chat(id: $0.id.uuidString, title: $0.title, updated: $0.updatedAt) },
            modes: AIPermissionMode.allCases.compactMap { RelayMode(rawValue: $0.rawValue) },
            mode: RelayMode(rawValue: DeckUserDefaults.aiPermissionMode.rawValue), canChangeMode: true,
            efforts: efforts, effort: effort)
    }
}
