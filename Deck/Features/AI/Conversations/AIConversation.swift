// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

nonisolated struct CompactBoundary: Codable, Sendable, Identifiable, Equatable {
    var id: UUID
    var messageIndex: Int
    var summarizedMessageCount: Int
    var timestamp: Date
    var compressedCount: Int
    var summary: String
    var toolHistorySummary: String?
    var preTokenEstimate: Int
    var postTokenEstimate: Int

    init(
        id: UUID = UUID(),
        messageIndex: Int,
        summarizedMessageCount: Int,
        timestamp: Date = Date(),
        compressedCount: Int,
        summary: String,
        toolHistorySummary: String? = nil,
        preTokenEstimate: Int,
        postTokenEstimate: Int
    ) {
        self.id = id
        self.messageIndex = messageIndex
        self.summarizedMessageCount = summarizedMessageCount
        self.timestamp = timestamp
        self.compressedCount = compressedCount
        self.summary = summary
        self.toolHistorySummary = toolHistorySummary
        self.preTokenEstimate = preTokenEstimate
        self.postTokenEstimate = postTokenEstimate
    }
}

nonisolated struct AIConversation: Codable, Sendable, Identifiable {
    private static let summarySearchTextLimit = 1600
    private static let summarySearchMessageLimit = 6
    private static var defaultTitle: String {
        NSLocalizedString("新对话", comment: "Default AI conversation title")
    }

    var id: UUID
    /// Only an unnamed chat is waiting for its first words. The placeholder is display text.
    private(set) var resolvedTitle: String?
    var title: String {
        get { resolvedTitle ?? Self.defaultTitle }
        set { resolvedTitle = newValue }
    }
    var createdAt: Date
    var updatedAt: Date
    var provider: AIProviderType
    var model: String
    var messages: [AIMessage]
    var compactBoundaries: [CompactBoundary]
    /// What tools returned in the messages before this one is no longer sent to the model.
    var toolResultsSentFrom: Int

    /// The folders the person attached anywhere in the chat.
    var folders: [URL] {
        var seen = Set<String>()
        let paths = messages.filter { $0.role == .user }.flatMap(\.content.attachments).filter { $0.type == .folder }.compactMap(\.path)
        return paths.filter { seen.insert($0).inserted }.map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    init(
        id: UUID = UUID(),
        title: String? = nil,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        provider: AIProviderType,
        model: String,
        messages: [AIMessage] = [],
        compactBoundaries: [CompactBoundary] = [],
        toolResultsSentFrom: Int = 0
    ) {
        self.id = id
        self.resolvedTitle = title
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.provider = provider
        self.model = model
        self.messages = messages
        self.toolResultsSentFrom = toolResultsSentFrom
        self.compactBoundaries = compactBoundaries.sorted {
            if $0.messageIndex == $1.messageIndex {
                return $0.timestamp < $1.timestamp
            }
            return $0.messageIndex < $1.messageIndex
        }
        refreshTitleIfNeeded()
    }

    enum CodingKeys: String, CodingKey {
        case id
        case title
        case hasTitle
        case createdAt
        case updatedAt
        case provider
        case model
        case messages
        case compactBoundaries
        case toolResultsSentFrom
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        let savedTitle = try container.decode(String.self, forKey: .title)
        // Earlier files used the displayed placeholder to encode an unnamed chat.
        let hasTitle = try container.decodeIfPresent(Bool.self, forKey: .hasTitle)
            ?? (!savedTitle.isEmpty && savedTitle != Self.defaultTitle)
        resolvedTitle = hasTitle ? savedTitle : nil
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        updatedAt = try container.decode(Date.self, forKey: .updatedAt)
        provider = try container.decode(AIProviderType.self, forKey: .provider)
        model = try container.decode(String.self, forKey: .model)
        messages = try container.decode([AIMessage].self, forKey: .messages)
        compactBoundaries = try container.decodeIfPresent([CompactBoundary].self, forKey: .compactBoundaries) ?? []
        toolResultsSentFrom = min(try container.decodeIfPresent(Int.self, forKey: .toolResultsSentFrom) ?? 0, messages.count)
        refreshTitleIfNeeded()
        pruneCompactBoundariesForCurrentMessages()
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(title, forKey: .title)
        try container.encode(resolvedTitle != nil, forKey: .hasTitle)
        try container.encode(createdAt, forKey: .createdAt)
        try container.encode(updatedAt, forKey: .updatedAt)
        try container.encode(provider, forKey: .provider)
        try container.encode(model, forKey: .model)
        try container.encode(messages, forKey: .messages)
        try container.encode(compactBoundaries, forKey: .compactBoundaries)
        if toolResultsSentFrom > 0 { try container.encode(toolResultsSentFrom, forKey: .toolResultsSentFrom) }
    }

    /// Lets go of its pictures, which are saved beside it.
    mutating func releasePictures() {
        for message in messages.indices {
            for attachment in messages[message].content.attachments.indices where messages[message].content.attachments[attachment].picture?.data != nil {
                messages[message].content.attachments[attachment].picture?.data = nil
            }
        }
    }

    mutating func append(_ message: AIMessage) {
        messages.append(message)
        updatedAt = Date()
        refreshTitleIfNeeded()
    }

    mutating func append(contentsOf newMessages: [AIMessage]) {
        guard !newMessages.isEmpty else { return }
        messages.append(contentsOf: newMessages)
        updatedAt = Date()
        refreshTitleIfNeeded()
    }

    mutating func replaceMessages(_ newMessages: [AIMessage]) {
        messages = newMessages
        toolResultsSentFrom = min(toolResultsSentFrom, newMessages.count)
        pruneCompactBoundariesForCurrentMessages()
        updatedAt = Date()
        refreshTitleIfNeeded()
    }

    mutating func appendCompactBoundary(_ boundary: CompactBoundary) {
        compactBoundaries.append(boundary)
        compactBoundaries.sort {
            if $0.messageIndex == $1.messageIndex {
                return $0.timestamp < $1.timestamp
            }
            return $0.messageIndex < $1.messageIndex
        }
        pruneCompactBoundariesForCurrentMessages()
        updatedAt = Date()
    }

    var latestCompactBoundary: CompactBoundary? {
        compactBoundaries.max { lhs, rhs in
            if lhs.summarizedMessageCount == rhs.summarizedMessageCount {
                return lhs.timestamp < rhs.timestamp
            }
            return lhs.summarizedMessageCount < rhs.summarizedMessageCount
        }
    }

    var searchableText: String {
        messages
            .filter(\.isVisibleToUser)
            .map(\.content.text)
            .joined(separator: "\n")
    }

    func matchesSearchQuery(_ query: String) -> Bool {
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedQuery.isEmpty else { return true }

        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        if title.range(of: trimmedQuery, options: options) != nil {
            return true
        }

        for message in messages where message.isVisibleToUser {
            if message.content.text.range(of: trimmedQuery, options: options) != nil {
                return true
            }
        }

        return false
    }

    func summary() -> AIConversationSummary {
        var visibleMessageCount = 0
        var lastSnippet = ""
        var recentSearchSnippets: [String] = []
        recentSearchSnippets.reserveCapacity(Self.summarySearchMessageLimit)
        for message in messages.reversed() where message.isVisibleToUser {
            visibleMessageCount += 1
            if visibleMessageCount <= Self.summarySearchMessageLimit {
                let trimmed = message.content.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if visibleMessageCount == 1 {
                    lastSnippet = Self.makeSnippet(from: trimmed, maxLength: 80)
                }
                recentSearchSnippets.append(Self.makeSnippet(from: trimmed, maxLength: 240))
            }
        }
        return AIConversationSummary(
            id: id,
            title: title,
            createdAt: createdAt,
            updatedAt: updatedAt,
            provider: provider,
            model: model,
            messageCount: visibleMessageCount,
            lastSnippet: lastSnippet,
            searchText: Self.makeSummarySearchText(title: title, recentSearchSnippets: recentSearchSnippets)
        )
    }

    private mutating func refreshTitleIfNeeded() {
        guard resolvedTitle == nil else { return }

        // A picture without a word is named by what was said about it.
        let texts = [AIMessageRole.user, .assistant].compactMap { role in messages.first { $0.role == role && $0.isVisibleToUser }?.content.text }
        resolvedTitle = texts.lazy.compactMap(Self.makeTitle(from:)).first
    }

    /// The first line that says something, cut at a word.
    private static func makeTitle(from userText: String) -> String? {
        let line = userText.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty }
        guard let line else { return nil }
        let limit = 40
        guard line.count > limit else { return line }
        let cut = line.prefix(limit)
        let atWord = cut.lastIndex(of: " ").map { cut[..<$0] } ?? cut
        return (atWord.count > limit / 2 ? atWord : cut).trimmingCharacters(in: .whitespaces) + "…"
    }

    private static func makeSnippet(from trimmed: String, maxLength: Int) -> String {
        guard let end = trimmed.index(trimmed.startIndex, offsetBy: maxLength, limitedBy: trimmed.endIndex),
              end != trimmed.endIndex else {
            return trimmed
        }
        return String(trimmed[..<end]) + "..."
    }

    private static func makeSummarySearchText(title: String, recentSearchSnippets: [String]) -> String {
        var parts: [String] = []
        parts.reserveCapacity(summarySearchMessageLimit + 1)

        func appendPart(_ raw: String) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            parts.append(trimmed)
        }

        appendPart(title)
        for snippet in recentSearchSnippets.reversed() {
            appendPart(snippet)
        }

        let combined = parts.joined(separator: "\n")
        if combined.count <= summarySearchTextLimit {
            return combined
        }
        return String(combined.prefix(summarySearchTextLimit))
    }

    private mutating func pruneCompactBoundariesForCurrentMessages() {
        guard !compactBoundaries.isEmpty else { return }

        compactBoundaries = compactBoundaries.filter { boundary in
            let hasValidMarkerIndex = boundary.messageIndex >= 0 && boundary.messageIndex < messages.count
            let hasValidSummaryCoverage = boundary.summarizedMessageCount > 0 && boundary.summarizedMessageCount <= messages.count
            return hasValidMarkerIndex && hasValidSummaryCoverage
        }
    }
}
