// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Async local persistence + indexed summaries for AI conversations

import Foundation
import CryptoKit

nonisolated enum AIConversationStoreError: LocalizedError {
    case conversationChangedDuringCompaction

    var errorDescription: String? {
        NSLocalizedString("对话已更改。请重新生成摘要。", comment: "Manual AI compaction conflicted with a conversation change")
    }
}

/// Each JSON codec owns a formatter. Lock access for its `@Sendable` date strategy.
private nonisolated final class AIConversationDateCodec: @unchecked Sendable {
    private let lock = NSLock()
    private let formatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    func string(from date: Date) -> String {
        lock.withLock { formatter.string(from: date) }
    }

    func date(from value: String) -> Date? {
        lock.withLock { formatter.date(from: value) }
    }
}

extension Notification.Name {
    /// A chat was saved, renamed or deleted. The object is its UUID, or nil when all were deleted.
    static let aiConversationChanged = Notification.Name("aiConversationChanged")
}

/// A chat file and its in-memory summary change in one actor turn, before notifying readers.
actor AIConversationStore {
    static let shared = AIConversationStore()

    private nonisolated let conversationsDirectory: URL
    private let indexFileName = "_index.json"
    private static let indexPersistDelay: Duration = .milliseconds(1_200)
    private var directoryPrepared = false

    private nonisolated struct IndexedSummary: Codable, Equatable, Sendable {
        let summary: AIConversationSummary
        let generation: Data?
        let hasTitle: Bool

        init(_ conversation: AIConversation, generation: Data?) {
            summary = conversation.summary()
            self.generation = generation
            hasTitle = conversation.resolvedTitle != nil
        }
    }

    private var summariesByID: [UUID: IndexedSummary] = [:]
    private var indexLoaded = false
    private var indexPersistTask: Task<Void, Never>?

    init(baseDirectory: URL? = nil) {
        let fileManager = FileManager.default
        if let baseDirectory {
            self.conversationsDirectory = baseDirectory.appendingPathComponent("AIConversations", isDirectory: true)
        } else {
            let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
            self.conversationsDirectory = appSupport
                .appendingPathComponent("Deck", isDirectory: true)
                .appendingPathComponent("AIConversations", isDirectory: true)
        }
    }

    func createConversation(provider: AIProviderType, model: String) async throws -> AIConversation {
        try await saveConversation(AIConversation(provider: provider, model: model))
    }

    /// The author of a turn owns its messages, while the title of an existing chat belongs to rename.
    @discardableResult
    func saveConversation(_ draft: AIConversation, replacing revision: SHA256.Digest? = nil) async throws -> AIConversation {
        let started = CFAbsoluteTimeGetCurrent()
        try ensureIndexLoaded()
        var conversation = draft
        if let current = summariesByID[conversation.id], current.hasTitle {
            conversation.title = current.summary.title
        }
        let folder = picturesURL(of: conversation.id)
        try Self.writePictures(of: conversation, to: folder)
        try commit(conversation, replacing: revision)
        Self.removePictures(notIn: conversation, from: folder)
        await Self.notifyChange(conversation.id)

        let elapsedMs = Int((CFAbsoluteTimeGetCurrent() - started) * 1000)
        await log.debug("AIConversationStore: saved \(conversation.id.uuidString) in \(elapsedMs)ms")
        return conversation
    }

    func loadConversation(id: UUID) throws -> AIConversation {
        try Task.checkCancellation()
        let data = try Data(contentsOf: fileURL(for: id))
        try Task.checkCancellation()
        return try Self.makeDecoder().decode(AIConversation.self, from: data)
    }

    func uniqueID(withPrefix prefix: String) throws -> UUID? {
        try ensureIndexLoaded()
        let prefix = prefix.uppercased()
        var match: UUID?
        for id in summariesByID.keys where id.uuidString.hasPrefix(prefix) {
            guard match == nil else { return nil }
            match = id
        }
        return match
    }

    func loadConversationForCompaction(id: UUID) throws -> (AIConversation, SHA256.Digest) {
        let data = try Data(contentsOf: fileURL(for: id))
        try Task.checkCancellation()
        return (try Self.makeDecoder().decode(AIConversation.self, from: data), SHA256.hash(data: data))
    }

    private func commit(_ conversation: AIConversation, replacing revision: SHA256.Digest? = nil) throws {
        let url = fileURL(for: conversation.id)
        let data = try Self.makeEncoder().encode(conversation)
        if let revision {
            try Task.checkCancellation()
            guard let current = try? Data(contentsOf: url), SHA256.hash(data: current) == revision else {
                throw AIConversationStoreError.conversationChangedDuringCompaction
            }
            try Task.checkCancellation()
        }
        try data.write(to: url, options: .atomic)
        summariesByID[conversation.id] = IndexedSummary(conversation, generation: Self.generation(of: url))
        scheduleIndexPersist()
    }

    @MainActor
    private static func notifyChange(_ id: UUID?) {
        NotificationCenter.default.post(name: .aiConversationChanged, object: id)
    }

    func listSummaries(
        query: String,
        cursor: AIConversationCursor?,
        limit: Int
    ) async -> AIConversationPage {
        let started = CFAbsoluteTimeGetCurrent()
        do {
            try Task.checkCancellation()
            let pageSize = max(1, min(limit, 100))
            let normalized = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

            let page: AIConversationPage
            if normalized.isEmpty {
                try ensureIndexLoaded()
                // The snapshot shares dictionary storage until the next mutation.
                let summaries = summariesByID
                page = try await Self.runIO(priority: .userInitiated) {
                    try Self.makeUnfilteredPage(from: summaries.values, cursor: cursor, pageSize: pageSize)
                }
            } else {
                try ensureDirectoryIfNeeded()
                page = try await Self.matchedPage(
                    in: conversationsDirectory,
                    excludingFileNamed: indexFileName,
                    query: normalized,
                    cursor: cursor,
                    pageSize: pageSize
                )
            }
            try Task.checkCancellation()

            let elapsedMs = Int((CFAbsoluteTimeGetCurrent() - started) * 1000)
            await log.debug("AIConversationStore: listed, query=\(normalized.isEmpty ? "<empty>" : normalized), count=\(page.items.count), hasMore=\(page.hasMore), time=\(elapsedMs)ms")

            return page
        } catch is CancellationError {
            return AIConversationPage(items: [], nextCursor: nil, hasMore: false)
        } catch {
            await log.error("AIConversationStore: listing failed: \(error.localizedDescription)")
            return AIConversationPage(items: [], nextCursor: nil, hasMore: false)
        }
    }

    func rename(id: UUID, newTitle: String) async throws {
        try ensureIndexLoaded()
        var conversation = try loadConversation(id: id)
        conversation.title = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        conversation.updatedAt = Date()
        try commit(conversation)
        await Self.notifyChange(id)
    }

    func delete(id: UUID) async throws {
        try ensureIndexLoaded()
        let url = fileURL(for: id)
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
        try? FileManager.default.removeItem(at: picturesURL(of: id))
        summariesByID.removeValue(forKey: id)
        scheduleIndexPersist()
        await Self.notifyChange(id)
    }

    func deleteAll() async throws {
        try ensureDirectoryIfNeeded()
        indexPersistTask?.cancel()
        indexPersistTask = nil
        for file in try Self.listFiles(in: conversationsDirectory, excludingFileNamed: indexFileName) {
            try? FileManager.default.removeItem(at: file)
        }
        try? FileManager.default.removeItem(at: picturesURL)
        try? FileManager.default.removeItem(at: indexFileURL())
        summariesByID.removeAll(keepingCapacity: false)
        indexLoaded = true
        await Self.notifyChange(nil)
    }

    // MARK: - Pictures

    private nonisolated var picturesURL: URL { conversationsDirectory.appendingPathComponent("Pictures", isDirectory: true) }

    /// The pictures of a chat lie together and go with it.
    private nonisolated func picturesURL(of chat: UUID) -> URL { picturesURL.appendingPathComponent(chat.uuidString, isDirectory: true) }

    nonisolated func url(of picture: AIPicture, in chat: UUID) -> URL {
        picturesURL(of: chat).appendingPathComponent(picture.fileName)
    }

    /// A saved picture.
    func data(of picture: AIPicture, in chat: UUID) async -> Data? {
        let url = url(of: picture, in: chat)
        return await Task.detached(priority: .userInitiated) { try? Data(contentsOf: url) }.value
    }

    private nonisolated static func writePictures(of conversation: AIConversation, to folder: URL) throws {
        for picture in conversation.messages.flatMap(\.content.attachments).compactMap(\.picture) {
            let url = folder.appendingPathComponent(picture.fileName)
            guard let data = picture.data, !FileManager.default.fileExists(atPath: url.path) else { continue }
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
        }
    }

    /// Pictures of messages that were edited or written again.
    private nonisolated static func removePictures(notIn conversation: AIConversation, from folder: URL) {
        guard let files = try? FileManager.default.contentsOfDirectory(atPath: folder.path), !files.isEmpty else { return }
        let used = Set(conversation.messages.flatMap(\.content.attachments).compactMap { $0.picture?.fileName })
        for file in files where !used.contains(file) { try? FileManager.default.removeItem(at: folder.appendingPathComponent(file)) }
    }

    // MARK: - Index

    /// The directory determines membership. A cached summary describes only the particular
    /// generation of its file, so an interrupted cache write cannot lose or revive a chat.
    private func ensureIndexLoaded() throws {
        guard !indexLoaded else { return }
        try ensureDirectoryIfNeeded()
        let decoder = Self.makeDecoder()
        let cached = (try? decoder.decode([UUID: IndexedSummary].self, from: Data(contentsOf: indexFileURL()))) ?? [:]
        let files = try Self.listFiles(in: conversationsDirectory, excludingFileNamed: indexFileName)
        for file in files {
            guard let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent) else { continue }
            let generation = Self.generation(of: file)
            if let generation, let entry = cached[id], entry.generation == generation {
                summariesByID[id] = entry
                continue
            }
            do {
                summariesByID[id] = try autoreleasepool {
                    let conversation = try decoder.decode(AIConversation.self, from: Data(contentsOf: file))
                    return IndexedSummary(conversation, generation: generation)
                }
            } catch {
                Task { await log.warn("AIConversationStore: skipped the damaged file \(file.lastPathComponent): \(error.localizedDescription)") }
            }
        }
        indexLoaded = true
        if cached != summariesByID { scheduleIndexPersist() }
    }

    private nonisolated static func generation(of file: URL) -> Data? {
        (try? file.resourceValues(forKeys: [.generationIdentifierKey]).generationIdentifier) as? Data
    }

    private func scheduleIndexPersist() {
        indexPersistTask?.cancel()
        indexPersistTask = Task(priority: .utility) { [weak self] in
            do {
                try await Task.sleep(for: Self.indexPersistDelay)
                try await self?.persistIndex()
            } catch is CancellationError {
                return
            } catch {
                await log.error("AIConversationStore: writing the index failed: \(error.localizedDescription)")
            }
        }
    }

    private func persistIndex() throws {
        try Task.checkCancellation()
        defer { indexPersistTask = nil }
        try Self.makeEncoder().encode(summariesByID).write(to: indexFileURL(), options: .atomic)
    }

    private nonisolated static func isAfter(updatedAt: Date, id: UUID, cursor: AIConversationCursor) -> Bool {
        if updatedAt < cursor.updatedAt { return true }
        if updatedAt > cursor.updatedAt { return false }
        return id.uuidString < cursor.id.uuidString
    }

    private nonisolated static func isNewer(_ date: Date, _ id: UUID, than otherDate: Date, _ otherID: UUID) -> Bool {
        date != otherDate ? date > otherDate : id.uuidString > otherID.uuidString
    }

    // MARK: - File helpers

    private func fileURL(for id: UUID) -> URL {
        conversationsDirectory.appendingPathComponent("\(id.uuidString).json")
    }

    private func indexFileURL() -> URL {
        conversationsDirectory.appendingPathComponent(indexFileName)
    }

    private func ensureDirectoryIfNeeded() throws {
        guard !directoryPrepared else { return }
        try FileManager.default.createDirectory(at: conversationsDirectory, withIntermediateDirectories: true)
        directoryPrepared = true
    }

    private nonisolated static func makePage(
        from sortedSummaries: [AIConversationSummary], cursor: AIConversationCursor?, pageSize: Int
    ) -> AIConversationPage {
        let pageSlice = sortedSummaries.lazy.filter { summary in
            guard let cursor else { return true }
            return isAfter(updatedAt: summary.updatedAt, id: summary.id, cursor: cursor)
        }.prefix(pageSize + 1)
        var items = Array(pageSlice)
        let hasMore = items.count > pageSize
        if hasMore { items.removeLast() }
        let nextCursor = hasMore ? items.last.map { AIConversationCursor(updatedAt: $0.updatedAt, id: $0.id) } : nil
        return AIConversationPage(items: items, nextCursor: nextCursor, hasMore: hasMore)
    }

    private nonisolated static func makeUnfilteredPage(
        from summaries: [UUID: IndexedSummary].Values,
        cursor: AIConversationCursor?,
        pageSize: Int
    ) throws -> AIConversationPage {
        let capacity = pageSize + 1
        if summaries.count <= capacity {
            return makePage(from: sortSummaries(summaries.map(\.summary)), cursor: cursor, pageSize: pageSize)
        }

        var selected: [AIConversationSummary] = []
        selected.reserveCapacity(capacity)
        for (offset, entry) in summaries.enumerated() {
            let summary = entry.summary
            if offset.isMultiple(of: 256) { try Task.checkCancellation() }
            if let cursor, !isAfter(updatedAt: summary.updatedAt, id: summary.id, cursor: cursor) {
                continue
            }

            if selected.count == capacity {
                let last = selected[capacity - 1]
                guard isNewer(summary.updatedAt, summary.id, than: last.updatedAt, last.id) else { continue }
                selected.removeLast()
            }

            var lower = selected.startIndex
            var upper = selected.endIndex
            while lower < upper {
                let midpoint = lower + (upper - lower) / 2
                let candidate = selected[midpoint]
                if isNewer(summary.updatedAt, summary.id, than: candidate.updatedAt, candidate.id) {
                    upper = midpoint
                } else {
                    lower = midpoint + 1
                }
            }
            selected.insert(summary, at: lower)
        }

        return makePage(from: selected, cursor: nil, pageSize: pageSize)
    }

    private nonisolated static func matchedPage(
        in directory: URL,
        excludingFileNamed excludedName: String,
        query: String,
        cursor: AIConversationCursor?,
        pageSize: Int
    ) async throws -> AIConversationPage {
        try await runIO(priority: .userInitiated) {
            let files = try listFiles(in: directory, excludingFileNamed: excludedName)
            let decoder = makeDecoder()
            var summaries: [AIConversationSummary] = []
            let capacity = pageSize + 1
            for file in files {
                try Task.checkCancellation()
                let summary = try autoreleasepool { () -> AIConversationSummary? in
                    guard let data = try? Data(contentsOf: file) else { return nil }
                    try Task.checkCancellation()
                    guard let conversation = try? decoder.decode(AIConversation.self, from: data) else { return nil }
                    try Task.checkCancellation()
                    if let cursor, !isAfter(updatedAt: conversation.updatedAt, id: conversation.id, cursor: cursor) {
                        return nil
                    }
                    if summaries.count == capacity, let last = summaries.last,
                       !isNewer(conversation.updatedAt, conversation.id, than: last.updatedAt, last.id) {
                        return nil
                    }
                    return conversation.matchesSearchQuery(query) ? conversation.summary() : nil
                }
                guard let summary else { continue }
                let index = summaries.firstIndex {
                    isNewer(summary.updatedAt, summary.id, than: $0.updatedAt, $0.id)
                } ?? summaries.endIndex
                if summaries.count == capacity { summaries.removeLast() }
                summaries.insert(summary, at: index)
            }
            return makePage(from: summaries, cursor: nil, pageSize: pageSize)
        }
    }

    private nonisolated static func sortSummaries(_ summaries: [AIConversationSummary]) -> [AIConversationSummary] {
        summaries.sorted { isNewer($0.updatedAt, $0.id, than: $1.updatedAt, $1.id) }
    }

    // MARK: - Codec

    private nonisolated static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        let dateCodec = AIConversationDateCodec()
        encoder.dateEncodingStrategy = .custom { date, enc in
            var container = enc.singleValueContainer()
            try container.encode(dateCodec.string(from: date))
        }
        return encoder
    }

    private nonisolated static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        let dateCodec = AIConversationDateCodec()
        decoder.dateDecodingStrategy = .custom { dec in
            let container = try dec.singleValueContainer()
            let value = try container.decode(String.self)
            if let date = dateCodec.date(from: value) {
                return date
            }
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Invalid ISO8601 date string: \(value)"
            )
        }
        return decoder
    }

    // MARK: - Background IO

    @concurrent
    private nonisolated static func runIO<T: Sendable>(
        priority: TaskPriority,
        operation: @escaping @Sendable () throws -> T
    ) async throws -> T {
        try Task.checkCancellation()
        let task = Task.detached(priority: priority) {
            try Task.checkCancellation()
            return try operation()
        }
        let result = try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
        try Task.checkCancellation()
        return result
    }

    private nonisolated static func listFiles(in directory: URL, excludingFileNamed excludedName: String) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.generationIdentifierKey],
            options: [.skipsHiddenFiles]
        )
        .filter { $0.lastPathComponent != excludedName && $0.pathExtension.lowercased() == "json" }
    }
}
