// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Observation

/// The chats of the past, newest first, by day.
@Observable
final class AIChatHistory {
    struct Group: Identifiable {
        let title: String
        let chats: [AIConversationSummary]
        var id: String { title }
    }

    private(set) var chats: [AIConversationSummary] = [] { didSet { groups = Self.groups(of: visibleChats, now: Date()) } }
    private(set) var groups: [Group] = []
    private(set) var isLoading = false
    private(set) var hasMore = false
    /// A chat that was just deleted and can still be brought back.
    private(set) var deleted: AIConversationSummary? { didSet { groups = Self.groups(of: visibleChats, now: Date()) } }
    /// The chat the keyboard is on.
    var highlighted: UUID?
    /// The chat whose name is being written.
    var renamed: UUID?
    var query = "" {
        didSet {
            guard query != oldValue else { return }
            load(after: .milliseconds(200))
        }
    }

    @ObservationIgnored private var cursor: AIConversationCursor?
    @ObservationIgnored private var loading: Task<Void, Never>?
    @ObservationIgnored private var deletion: Task<Void, Never>?
    private let service: AIService
    private static let pageSize = 40

    init(service: AIService = .shared) {
        self.service = service
    }

    var visibleChats: [AIConversationSummary] {
        chats.filter { $0.id != deleted?.id }
    }

    func load(after delay: Duration = .zero) {
        loading?.cancel()
        loading = Task { [weak self] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled, let self else { return }
            if self.chats.isEmpty { self.isLoading = true }
            // As many as are shown now, so the list does not jump when a chat changes.
            let limit = min(100, max(Self.pageSize, self.query.isEmpty ? self.chats.count : Self.pageSize))
            let page = await self.service.listConversations(query: self.query.trimmingCharacters(in: .whitespacesAndNewlines), cursor: nil, limit: limit)
            guard !Task.isCancelled else { return }
            // A chat nothing was said in is not worth keeping in sight.
            self.chats = page.items.filter { $0.messageCount > 0 }
            (self.cursor, self.hasMore, self.isLoading) = (page.nextCursor, page.hasMore, false)
            if self.highlighted == nil || !self.chats.contains(where: { $0.id == self.highlighted }) { self.highlighted = nil }
        }
    }

    func loadMore() {
        guard hasMore, !isLoading, let cursor else { return }
        isLoading = true
        loading = Task { [weak self] in
            guard let self else { return }
            let page = await self.service.listConversations(query: self.query.trimmingCharacters(in: .whitespacesAndNewlines), cursor: cursor, limit: Self.pageSize)
            guard !Task.isCancelled else { return }
            let known = Set(self.chats.map(\.id))
            self.chats += page.items.filter { $0.messageCount > 0 && !known.contains($0.id) }
            (self.cursor, self.hasMore, self.isLoading) = (page.nextCursor, page.hasMore, false)
        }
    }

    func moveHighlight(by step: Int) {
        let chats = visibleChats
        guard !chats.isEmpty else { return }
        guard let current = chats.firstIndex(where: { $0.id == highlighted }) else {
            highlighted = (step > 0 ? chats.first : chats.last)?.id
            return
        }
        highlighted = chats[min(max(0, current + step), chats.count - 1)].id
        if current + step >= chats.count - 3 { loadMore() }
    }

    func rename(_ chat: AIConversationSummary, to title: String) {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, title != chat.title else { return }
        Task { try? await service.renameConversation(id: chat.id, newTitle: title) }
    }

    // MARK: - Deleting

    /// Takes the chat out of the list at once, and deletes it when the time to change one's mind is over.
    func delete(_ chat: AIConversationSummary) {
        finishDeleting()
        deleted = chat
        deletion = Task { [weak self] in
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled else { return }
            self?.finishDeleting()
        }
    }

    func undoDeleting() {
        deletion?.cancel()
        deletion = nil
        deleted = nil
    }

    func finishDeleting() {
        guard let chat = deleted else { return }
        deletion?.cancel()
        deletion = nil
        chats.removeAll { $0.id == chat.id }
        deleted = nil
        Task {
            do {
                try await service.deleteConversation(id: chat.id)
            } catch {
                // It is still there, so it is listed again.
                NSSound.beep()
                load()
            }
        }
    }

    // MARK: - Days

    private static func groups(of chats: [AIConversationSummary], now: Date) -> [Group] {
        var groups: [Group] = []
        for chat in chats {
            let title = title(for: chat.updatedAt, now: now)
            if groups.last?.title == title {
                groups[groups.count - 1] = Group(title: title, chats: groups[groups.count - 1].chats + [chat])
            } else {
                groups.append(Group(title: title, chats: [chat]))
            }
        }
        return groups
    }

    private static func title(for date: Date, now: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDate(date, inSameDayAs: now) || date > now { return NSLocalizedString("今天", comment: "AI chat history: today") }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        switch days {
        case ..<2: return NSLocalizedString("昨天", comment: "AI chat history: yesterday")
        case ..<8: return NSLocalizedString("过去 7 天", comment: "AI chat history: the last 7 days")
        case ..<31: return NSLocalizedString("过去 30 天", comment: "AI chat history: the last 30 days")
        default: return date.formatted(.dateTime.year().month(.wide))
        }
    }
}
