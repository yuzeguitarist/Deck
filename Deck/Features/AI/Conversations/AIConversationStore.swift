// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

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

@MainActor
final class AIConversationStore {
    static let shared = AIConversationStore()
    private nonisolated static let conversationFileMutationLock = NSLock()

    private let conversationsDirectory: URL
    private let indexFileName = "_index.json"
    private let indexPersistDelayNanoseconds: UInt64 = 1_200_000_000
    private let indexWriter = IndexWriter()

    private var summariesByID: [UUID: AIConversationSummary] = [:]
    private var indexLoaded = false
    private var indexLoadTask: Task<Void, Error>?
    private var directoryPrepared = false
    private var indexPersistTask: Task<Void, Never>?
    private var indexPersistSequence: UInt64 = 0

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
        var conversation = AIConversation(provider: provider, model: model, messages: [])
        conversation.title = NSLocalizedString("新对话", comment: "Default AI conversation title")
        try await saveConversation(conversation)
        return conversation
    }

    func saveConversation(_ conversation: AIConversation, replacing revision: SHA256.Digest? = nil) async throws {
        let started = CFAbsoluteTimeGetCurrent()
        try await ensureDirectoryIfNeeded()

        try await Self.writePictures(of: conversation, to: picturesURL(of: conversation.id))
        let summary = try await Self.writeConversation(conversation, to: fileURL(for: conversation.id), replacing: revision)
        await Self.removePictures(notIn: conversation, from: picturesURL(of: conversation.id))

        try await ensureIndexLoaded()
        summariesByID[conversation.id] = summary
        scheduleIndexPersist()
        NotificationCenter.default.post(name: .aiConversationChanged, object: conversation.id)

        let elapsedMs = Int((CFAbsoluteTimeGetCurrent() - started) * 1000)
        await log.debug("AIConversationStore: saved \(conversation.id.uuidString) in \(elapsedMs)ms")
    }

    func loadConversation(id: UUID) async throws -> AIConversation {
        try await ensureDirectoryIfNeeded()
        return try await Self.readConversation(at: fileURL(for: id))
    }

    func loadConversationForCompaction(id: UUID) async throws -> (AIConversation, SHA256.Digest) {
        try await ensureDirectoryIfNeeded()
        let url = fileURL(for: id)
        return try await Self.runIO(priority: .userInitiated) {
            try autoreleasepool {
                let data = try Data(contentsOf: url)
                try Task.checkCancellation()
                let conversation = try Self.makeDecoder().decode(AIConversation.self, from: data)
                return (conversation, SHA256.hash(data: data))
            }
        }
    }

    func listSummaries(
        query: String,
        cursor: AIConversationCursor?,
        limit: Int
    ) async -> AIConversationPage {
        let started = CFAbsoluteTimeGetCurrent()
        do {
            try Task.checkCancellation()
            try await ensureIndexLoaded()
            try Task.checkCancellation()
            let pageSize = max(1, min(limit, 100))
            let normalized = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

            let page: AIConversationPage
            if normalized.isEmpty {
                // The snapshot shares dictionary storage until the next mutation.
                let summaries = summariesByID
                page = try await Self.runIO(priority: .userInitiated) {
                    try Self.makeUnfilteredPage(from: summaries.values, cursor: cursor, pageSize: pageSize)
                }
            } else {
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
        var conversation = try await loadConversation(id: id)
        conversation.title = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        conversation.updatedAt = Date()
        try await saveConversation(conversation)
    }

    func delete(id: UUID) async throws {
        try await ensureDirectoryIfNeeded()
        let url = fileURL(for: id)
        try await Self.removeItemIfExists(at: url)
        try? await Self.removeItemIfExists(at: picturesURL(of: id))
        try await ensureIndexLoaded()
        summariesByID.removeValue(forKey: id)
        scheduleIndexPersist()
        NotificationCenter.default.post(name: .aiConversationChanged, object: id)
    }

    func deleteAll() async throws {
        _ = try? await indexLoadTask?.value
        cancelScheduledIndexPersist()
        try await ensureDirectoryIfNeeded()
        let files = try await conversationFiles()
        for file in files {
            try? await Self.removeItemIfExists(at: file)
        }
        try? await Self.removeItemIfExists(at: picturesURL)
        try? await indexWriter.remove(at: indexFileURL())
        summariesByID.removeAll(keepingCapacity: false)
        indexLoaded = true
        NotificationCenter.default.post(name: .aiConversationChanged, object: nil)
    }

    // MARK: - Pictures

    private var picturesURL: URL { conversationsDirectory.appendingPathComponent("Pictures", isDirectory: true) }

    /// The pictures of a chat lie together and go with it.
    private func picturesURL(of chat: UUID) -> URL { picturesURL.appendingPathComponent(chat.uuidString, isDirectory: true) }

    func url(of picture: AIPicture, in chat: UUID) -> URL {
        picturesURL(of: chat).appendingPathComponent(picture.fileName)
    }

    /// A saved picture.
    func data(of picture: AIPicture, in chat: UUID) async -> Data? {
        let url = url(of: picture, in: chat)
        return await Task.detached(priority: .userInitiated) { try? Data(contentsOf: url) }.value
    }

    @concurrent
    private nonisolated static func writePictures(of conversation: AIConversation, to folder: URL) async throws {
        for picture in conversation.messages.flatMap(\.content.attachments).compactMap(\.picture) {
            let url = folder.appendingPathComponent(picture.fileName)
            guard let data = picture.data, !FileManager.default.fileExists(atPath: url.path) else { continue }
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
        }
    }

    /// Pictures of messages that were edited or written again.
    @concurrent
    private nonisolated static func removePictures(notIn conversation: AIConversation, from folder: URL) async {
        guard let files = try? FileManager.default.contentsOfDirectory(atPath: folder.path), !files.isEmpty else { return }
        let used = Set(conversation.messages.flatMap(\.content.attachments).compactMap { $0.picture?.fileName })
        for file in files where !used.contains(file) { try? FileManager.default.removeItem(at: folder.appendingPathComponent(file)) }
    }

    // MARK: - Index

    private func ensureIndexLoaded() async throws {
        guard !indexLoaded else { return }
        if let indexLoadTask {
            return try await indexLoadTask.value
        }

        // Keep cold index preparation shared across readers and committed writes.
        let task = Task {
            defer { indexLoadTask = nil }
            try await loadIndex()
        }
        indexLoadTask = task
        try await task.value
    }

    private func loadIndex() async throws {
        try await ensureDirectoryIfNeeded()
        let indexURL = indexFileURL()

        if let summaries = try? await Self.readIndex(at: indexURL) {
            applySummaries(summaries)
            indexLoaded = true
            return
        }

        let rebuilt = try await Task.detached(priority: .utility) { [conversationsDirectory, indexFileName] in
            try await Self.scanConversationFiles(in: conversationsDirectory, excludingFileNamed: indexFileName, query: nil)
        }.value
        applySummaries(rebuilt)
        try await persistIndexNow()
        indexLoaded = true
    }

    private func persistIndexNow() async throws {
        try await indexWriter.write(summariesByID, to: indexFileURL())
    }

    /// Serializes atomic replacements so an in-flight index cannot overwrite a newer snapshot.
    private actor IndexWriter {
        func write(_ summaries: [UUID: AIConversationSummary], to url: URL) throws {
            try Task.checkCancellation()
            let data = try makeEncoder().encode(sortSummaries(Array(summaries.values)))
            try Task.checkCancellation()
            try data.write(to: url, options: .atomic)
        }

        func remove(at url: URL) throws {
            try FileManager.default.removeItem(at: url)
        }
    }

    private func scheduleIndexPersist() {
        indexPersistTask?.cancel()
        indexPersistSequence &+= 1

        let sequence = indexPersistSequence
        let delay = indexPersistDelayNanoseconds

        indexPersistTask = Task(priority: .utility) { [weak self] in
            do {
                try await Task.sleep(nanoseconds: delay)
                try await self?.persistIndexNow()
            } catch is CancellationError {
                return
            } catch {
                await log.error("AIConversationStore: writing the index failed: \(error.localizedDescription)")
            }

            if self?.indexPersistSequence == sequence {
                self?.indexPersistTask = nil
            }
        }
    }

    private func cancelScheduledIndexPersist() {
        indexPersistTask?.cancel()
        indexPersistTask = nil
    }

    private func applySummaries(_ summaries: [AIConversationSummary]) {
        var index = [UUID: AIConversationSummary](minimumCapacity: summaries.count)
        for summary in summaries {
            if let existing = index[summary.id], existing.updatedAt >= summary.updatedAt {
                continue
            }
            index[summary.id] = Self.compactSummary(summary)
        }
        summariesByID = index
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

    private func conversationFiles() async throws -> [URL] {
        try await Self.contentsOfDirectory(at: conversationsDirectory, excludingFileNamed: indexFileName)
    }

    private func fileURL(for id: UUID) -> URL {
        conversationsDirectory.appendingPathComponent("\(id.uuidString).json")
    }

    private func indexFileURL() -> URL {
        conversationsDirectory.appendingPathComponent(indexFileName)
    }

    private func ensureDirectoryIfNeeded() async throws {
        guard !directoryPrepared else { return }
        try await Self.createDirectoryIfNeeded(at: conversationsDirectory)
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
        from summaries: [UUID: AIConversationSummary].Values,
        cursor: AIConversationCursor?,
        pageSize: Int
    ) throws -> AIConversationPage {
        let capacity = pageSize + 1
        if summaries.count <= capacity {
            return makePage(from: sortSummaries(Array(summaries)), cursor: cursor, pageSize: pageSize)
        }

        var selected: [AIConversationSummary] = []
        selected.reserveCapacity(capacity)
        for (offset, summary) in summaries.enumerated() {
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
            let summaries = try await scanConversationFiles(
                in: directory, excludingFileNamed: excludedName, query: query, cursor: cursor, capacity: pageSize + 1
            )
            return makePage(from: summaries, cursor: nil, pageSize: pageSize)
        }
    }

    private nonisolated static func scanConversationFiles(
        in directory: URL, excludingFileNamed excludedName: String, query: String?,
        cursor: AIConversationCursor? = nil, capacity: Int? = nil
    ) async throws -> [AIConversationSummary] {
        let files = try listFiles(in: directory, excludingFileNamed: excludedName)
        let decoder = makeDecoder()
        var summaries: [AIConversationSummary] = []

        for file in files where file.pathExtension.lowercased() == "json" {
            try Task.checkCancellation()
            do {
                let summary = try autoreleasepool { () -> AIConversationSummary? in
                    let data = try Data(contentsOf: file)
                    try Task.checkCancellation()
                    let conversation = try decoder.decode(AIConversation.self, from: data)
                    try Task.checkCancellation()
                    if let cursor, !isAfter(updatedAt: conversation.updatedAt, id: conversation.id, cursor: cursor) {
                        return nil
                    }
                    if let capacity, summaries.count == capacity, let last = summaries.last,
                       !isNewer(conversation.updatedAt, conversation.id, than: last.updatedAt, last.id) {
                        return nil
                    }
                    if let query, !conversation.matchesSearchQuery(query) { return nil }
                    return conversation.summary()
                }
                if let summary {
                    if let capacity {
                        // Strict comparison retains directory order within an equal date/ID tie.
                        let index = summaries.firstIndex {
                            isNewer(summary.updatedAt, summary.id, than: $0.updatedAt, $0.id)
                        } ?? summaries.endIndex
                        if summaries.count == capacity { summaries.removeLast() }
                        summaries.insert(compactSummary(summary), at: index)
                    } else {
                        summaries.append(summary)
                    }
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if query == nil {
                    await log.warn("AIConversationStore: skipped the damaged file \(file.lastPathComponent): \(error.localizedDescription)")
                }
            }
        }

        return summaries
    }

    private nonisolated static func compactSummary(_ summary: AIConversationSummary) -> AIConversationSummary {
        let trimmed = summary.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > 1600 else { return summary }

        var compacted = summary
        compacted.searchText = String(trimmed.prefix(1600))
        return compacted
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
    private nonisolated static func writeConversation(
        _ conversation: AIConversation,
        to url: URL,
        replacing revision: SHA256.Digest?
    ) async throws -> AIConversationSummary {
        if let revision {
            // Keep the caller's cancellation state until the conditional write commits.
            try Task.checkCancellation()
            return try writeConversationFile(conversation, to: url, replacing: revision)
        }
        return try await Task.detached(priority: .utility) {
            try writeConversationFile(conversation, to: url, replacing: nil)
        }.value
    }

    private nonisolated static func writeConversationFile(
        _ conversation: AIConversation,
        to url: URL,
        replacing revision: SHA256.Digest?
    ) throws -> AIConversationSummary {
        try autoreleasepool {
            let data = try makeEncoder().encode(conversation)
            let summary = conversation.summary()
            try conversationFileMutationLock.withLock {
                if let revision {
                    try Task.checkCancellation()
                    guard let currentData = try? Data(contentsOf: url),
                          SHA256.hash(data: currentData) == revision else {
                        throw AIConversationStoreError.conversationChangedDuringCompaction
                    }
                    try Task.checkCancellation()
                }
                try data.write(to: url, options: .atomic)
            }
            return summary
        }
    }

    private nonisolated static func readConversation(at url: URL) async throws -> AIConversation {
        try await runIO(priority: .userInitiated) {
            try autoreleasepool {
                let data = try Data(contentsOf: url)
                try Task.checkCancellation()
                return try makeDecoder().decode(AIConversation.self, from: data)
            }
        }
    }

    private nonisolated static func readIndex(at url: URL) async throws -> [AIConversationSummary]? {
        try await Task.detached(priority: .utility) {
            guard FileManager.default.fileExists(atPath: url.path) else { return nil }
            return try makeDecoder().decode([AIConversationSummary].self, from: Data(contentsOf: url))
        }.value
    }

    private nonisolated static func runIO<T: Sendable>(
        priority: TaskPriority,
        operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try Task.checkCancellation()
        let task = Task.detached(priority: priority) {
            try Task.checkCancellation()
            return try await operation()
        }
        let result = try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
        try Task.checkCancellation()
        return result
    }

    private nonisolated static func removeItemIfExists(at url: URL) async throws {
        try await Task.detached(priority: .utility) {
            try conversationFileMutationLock.withLock {
                let fileManager = FileManager.default
                guard fileManager.fileExists(atPath: url.path) else { return }
                try fileManager.removeItem(at: url)
            }
        }.value
    }

    private nonisolated static func createDirectoryIfNeeded(at url: URL) async throws {
        try await Task.detached(priority: .utility) {
            let fileManager = FileManager.default
            if fileManager.fileExists(atPath: url.path) { return }
            try fileManager.createDirectory(at: url, withIntermediateDirectories: true, attributes: nil)
        }.value
    }

    private nonisolated static func contentsOfDirectory(at url: URL, excludingFileNamed excludedName: String) async throws -> [URL] {
        try await Task.detached(priority: .utility) {
            try listFiles(in: url, excludingFileNamed: excludedName)
        }.value
    }

    private nonisolated static func listFiles(in directory: URL, excludingFileNamed excludedName: String) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        )
        .filter { $0.lastPathComponent != excludedName }
    }
}
