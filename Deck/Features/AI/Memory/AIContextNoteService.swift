// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.
// Encrypted per-file session/project context notes (Skills-style frontmatter + body).

import CryptoKit
import Foundation

// MARK: - Public types

struct AIContextNoteReadResult: Sendable {
    let ok: Bool
    let reason: String
    let contextId: String?
    let title: String?
    let source: String?
    let body: String?
    let truncated: Bool
    let createdAt: Date?
    let expiresAt: Date?
}

struct AIContextNoteSaveOutcome: Sendable {
    let ok: Bool
    let saved: Bool
    let reason: String
    let contextId: String?
    let activeCount: Int
}

struct AIContextNoteDeleteOutcome: Sendable {
    let ok: Bool
    let deleted: Bool
    let reason: String
    let deletedCount: Int
    let activeCount: Int
    let deletedContextIds: [String]
}

struct AIContextNoteStats: Sendable {
    let activeCount: Int
    let expiredCount: Int
}

private struct AIContextIndexEntry: Codable, Sendable, Equatable {
    var id: UUID
    var title: String
    var source: String
    var createdAt: Date
    var expiresAt: Date
}

// MARK: - Service

actor AIContextNoteService {
    static let shared = AIContextNoteService()

    private let fileManager = FileManager.default

    /// Title: counted in characters if it contains Han characters, otherwise in English words.
    private let maxTitleUnits = 30
    /// Source info: same rule, capped at 150 units.
    private let maxSourceUnits = 150
    private let maxBodyCharacters = 100_000
    private let maxActiveNotes = 100
    private let maxInjectedIndexEntries = 50

    private let minTTLSeconds = 3_600
    private let maxTTLSeconds = 60 * 60 * 24 * 365 * 10
    private let defaultTTLSeconds = 60 * 60 * 24 * 365

    private let savesPerTurn = 1

    private var hasLoadedIndex = false
    private var indexCache: [AIContextIndexEntry] = []
    private var writeQuotaByTurn: [UUID: Int] = [:]

    private let ioDateFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private var rootDirectoryURL: URL {
        let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport
            .appendingPathComponent("Deck", isDirectory: true)
            .appendingPathComponent("AIContextNotes", isDirectory: true)
    }

    private var indexFileURL: URL {
        rootDirectoryURL.appendingPathComponent("index.enc", isDirectory: false)
    }

    private func noteFileURL(id: UUID) -> URL {
        rootDirectoryURL.appendingPathComponent("\(id.uuidString).enc", isDirectory: false)
    }

    // MARK: - Injected index (lightweight)

    /// Injected every turn: only id / title / source info / time; the body requires `read_session_context`.
    func runtimeSessionContextIndex() async -> String {
        guard await MainActor.run(resultType: Bool.self, body: { DeckUserDefaults.aiSessionContextEnabled }) else {
            return ""
        }

        let all = await readIndexEntries()
        let now = Date()
        let active = all
            .filter { $0.expiresAt > now }
            .sorted { lhs, rhs in
                if lhs.createdAt != rhs.createdAt {
                    return lhs.createdAt > rhs.createdAt
                }
                return lhs.id.uuidString > rhs.id.uuidString
            }

        guard !active.isEmpty else { return "" }

        let selected = Array(active.prefix(maxInjectedIndexEntries))
        var lines: [String] = []
        lines.append("<session_context_index>")
        lines.append("Durable task/project context stored on device (encrypted). Summary only — full body is NOT included. Call read_session_context with context_id when you need the full text.")
        lines.append("Naming: context_id is a storage UUID, not the current chat thread id.")
        for entry in selected {
            lines.append("- context_id: \(entry.id.uuidString)")
            lines.append("  title: \(entry.title)")
            lines.append("  source: \(entry.source)")
            lines.append("  created_at: \(ioDateFormatter.string(from: entry.createdAt))")
            lines.append("  expires_at: \(ioDateFormatter.string(from: entry.expiresAt))")
        }
        lines.append("</session_context_index>")
        return lines.joined(separator: "\n")
    }

    func beginTurn(_ turnID: UUID) {
        writeQuotaByTurn[turnID] = savesPerTurn
    }

    func endTurn(_ turnID: UUID) {
        writeQuotaByTurn.removeValue(forKey: turnID)
    }

    // MARK: - Save

    func saveFromTool(
        title rawTitle: String,
        source rawSource: String,
        body rawBody: String,
        ttlSeconds rawTTL: Int?,
        conversationID: UUID?,
        turnID: UUID?
    ) async -> AIContextNoteSaveOutcome {
        guard await MainActor.run(resultType: Bool.self, body: { DeckUserDefaults.aiSessionContextEnabled }) else {
            return AIContextNoteSaveOutcome(ok: false, saved: false, reason: "session_context_disabled", contextId: nil, activeCount: 0)
        }

        // Quota is checked here but only consumed after successful persistence (see below).
        if let turnID, turnWriteRemaining(for: turnID) <= 0 {
            let activeCount = await activeNoteCount()
            return AIContextNoteSaveOutcome(ok: false, saved: false, reason: "turn_limit_reached", contextId: nil, activeCount: activeCount)
        }

        guard let title = normalizedField(rawTitle, maxUnits: maxTitleUnits) else {
            let activeCount = await activeNoteCount()
            return AIContextNoteSaveOutcome(ok: false, saved: false, reason: "invalid_title", contextId: nil, activeCount: activeCount)
        }
        guard let source = normalizedField(rawSource, maxUnits: maxSourceUnits) else {
            let activeCount = await activeNoteCount()
            return AIContextNoteSaveOutcome(ok: false, saved: false, reason: "invalid_source", contextId: nil, activeCount: activeCount)
        }

        let body = rawBody
        guard body.count <= maxBodyCharacters else {
            let activeCount = await activeNoteCount()
            return AIContextNoteSaveOutcome(ok: false, saved: false, reason: "body_too_large", contextId: nil, activeCount: activeCount)
        }

        let ttlSeconds = normalizedTTL(rawTTL) ?? defaultTTLSeconds
        let now = Date()
        let expiresAt = now.addingTimeInterval(TimeInterval(ttlSeconds))

        var index = await readIndexEntries()
        let activeBefore = index.filter { $0.expiresAt > now }
        guard activeBefore.count < maxActiveNotes else {
            return AIContextNoteSaveOutcome(ok: false, saved: false, reason: "max_entries_reached", contextId: nil, activeCount: activeBefore.count)
        }

        let id = UUID()
        let plaintext = buildPlaintextDocument(
            title: title,
            source: source,
            body: body,
            createdAt: now,
            expiresAt: expiresAt,
            ttlSeconds: ttlSeconds,
            conversationID: conversationID
        )

        do {
            try ensureStorageDirectory()
            guard let key = await currentKey(),
                  let encrypted = encryptPlaintext(plaintext, with: key) else {
                return AIContextNoteSaveOutcome(ok: false, saved: false, reason: "encrypt_failed", contextId: nil, activeCount: activeBefore.count)
            }

            let fileURL = noteFileURL(id: id)
            try encrypted.write(to: fileURL, options: .atomic)
            try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)

            let entry = AIContextIndexEntry(
                id: id,
                title: title,
                source: source,
                createdAt: now,
                expiresAt: expiresAt
            )
            index.append(entry)
            index = pruneExpired(index, now: now)
            await writeIndexEntries(index)

            if let turnID {
                _ = consumeTurnQuota(for: turnID)
            }

            let activeCount = index.filter { $0.expiresAt > now }.count
            return AIContextNoteSaveOutcome(ok: true, saved: true, reason: "saved", contextId: id.uuidString, activeCount: activeCount)
        } catch {
            NSLog("AIContextNote: save failed %@", error.localizedDescription)
            let activeCount = await activeNoteCount()
            return AIContextNoteSaveOutcome(ok: false, saved: false, reason: "write_failed", contextId: nil, activeCount: activeCount)
        }
    }

    // MARK: - Read

    func readFullNote(id: UUID) async -> AIContextNoteReadResult {
        guard await MainActor.run(resultType: Bool.self, body: { DeckUserDefaults.aiSessionContextEnabled }) else {
            return AIContextNoteReadResult(
                ok: false,
                reason: "session_context_disabled",
                contextId: nil,
                title: nil,
                source: nil,
                body: nil,
                truncated: false,
                createdAt: nil,
                expiresAt: nil
            )
        }

        let index = await readIndexEntries()
        let now = Date()
        guard let meta = index.first(where: { $0.id == id && $0.expiresAt > now }) else {
            return AIContextNoteReadResult(
                ok: false,
                reason: "not_found_or_expired",
                contextId: id.uuidString,
                title: nil,
                source: nil,
                body: nil,
                truncated: false,
                createdAt: nil,
                expiresAt: nil
            )
        }

        let fileURL = noteFileURL(id: id)
        guard fileManager.fileExists(atPath: fileURL.path) else {
            return AIContextNoteReadResult(
                ok: false,
                reason: "file_missing",
                contextId: id.uuidString,
                title: meta.title,
                source: meta.source,
                body: nil,
                truncated: false,
                createdAt: meta.createdAt,
                expiresAt: meta.expiresAt
            )
        }

        do {
            let encrypted = try Data(contentsOf: fileURL, options: [.mappedIfSafe])
            guard let key = await currentKey(),
                  let plainData = decrypt(encrypted, with: key),
                  let plain = String(data: plainData, encoding: .utf8) else {
                return AIContextNoteReadResult(
                    ok: false,
                    reason: "decrypt_failed",
                    contextId: id.uuidString,
                    title: meta.title,
                    source: meta.source,
                    body: nil,
                    truncated: false,
                    createdAt: meta.createdAt,
                    expiresAt: meta.expiresAt
                )
            }

            let body = extractBody(fromPlaintext: plain) ?? ""
            return AIContextNoteReadResult(
                ok: true,
                reason: "ok",
                contextId: id.uuidString,
                title: meta.title,
                source: meta.source,
                body: body,
                truncated: false,
                createdAt: meta.createdAt,
                expiresAt: meta.expiresAt
            )
        } catch {
            return AIContextNoteReadResult(
                ok: false,
                reason: "read_failed",
                contextId: id.uuidString,
                title: meta.title,
                source: meta.source,
                body: nil,
                truncated: false,
                createdAt: meta.createdAt,
                expiresAt: meta.expiresAt
            )
        }
    }

    // MARK: - Stats & maintenance

    func contextNoteStats() async -> AIContextNoteStats {
        let all = await readIndexEntries()
        let now = Date()
        let active = all.filter { $0.expiresAt > now }.count
        let expired = max(all.count - active, 0)
        return AIContextNoteStats(activeCount: active, expiredCount: expired)
    }

    func cleanupExpiredNotes() async -> (removedCount: Int, remainingActive: Int) {
        var index = await readIndexEntries()
        let now = Date()
        let expired = index.filter { $0.expiresAt <= now }
        guard !expired.isEmpty else {
            let active = index.filter { $0.expiresAt > now }.count
            return (0, active)
        }
        for e in expired {
            try? fileManager.removeItem(at: noteFileURL(id: e.id))
        }
        index.removeAll { $0.expiresAt <= now }
        await writeIndexEntries(index)
        let remaining = index.filter { $0.expiresAt > now }.count
        return (expired.count, remaining)
    }

    // MARK: - Delete

    func deleteFromTool(ids rawIDs: [String]) async -> AIContextNoteDeleteOutcome {
        guard await MainActor.run(resultType: Bool.self, body: { DeckUserDefaults.aiSessionContextEnabled }) else {
            return AIContextNoteDeleteOutcome(
                ok: false,
                deleted: false,
                reason: "session_context_disabled",
                deletedCount: 0,
                activeCount: 0,
                deletedContextIds: []
            )
        }

        let uuidSet = Set(
            rawIDs
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .compactMap(UUID.init(uuidString:))
        )

        guard !uuidSet.isEmpty else {
            let activeCount = await activeNoteCount()
            return AIContextNoteDeleteOutcome(
                ok: false,
                deleted: false,
                reason: "no_selector",
                deletedCount: 0,
                activeCount: activeCount,
                deletedContextIds: []
            )
        }

        var index = await readIndexEntries()
        let matched = index.filter { uuidSet.contains($0.id) }
        guard !matched.isEmpty else {
            let activeCount = await activeNoteCount()
            return AIContextNoteDeleteOutcome(
                ok: false,
                deleted: false,
                reason: "not_found",
                deletedCount: 0,
                activeCount: activeCount,
                deletedContextIds: []
            )
        }

        for entry in matched {
            let url = noteFileURL(id: entry.id)
            try? fileManager.removeItem(at: url)
        }

        let removedIDs = Set(matched.map(\.id))
        index.removeAll { removedIDs.contains($0.id) }
        await writeIndexEntries(index)

        let now = Date()
        let activeCount = index.filter { $0.expiresAt > now }.count
        let deletedIds = matched.map(\.id.uuidString).sorted()
        return AIContextNoteDeleteOutcome(
            ok: true,
            deleted: true,
            reason: "deleted",
            deletedCount: deletedIds.count,
            activeCount: activeCount,
            deletedContextIds: deletedIds
        )
    }

    // MARK: - Storage

    private func readIndexEntries() async -> [AIContextIndexEntry] {
        if hasLoadedIndex { return indexCache }

        do {
            try ensureStorageDirectory()
            guard fileManager.fileExists(atPath: indexFileURL.path) else {
                indexCache = []
                hasLoadedIndex = true
                return []
            }
            let encrypted = try Data(contentsOf: indexFileURL, options: [.mappedIfSafe])
            guard !encrypted.isEmpty else {
                indexCache = []
                hasLoadedIndex = true
                return []
            }
            guard let key = await currentKey(),
                  let plainData = decrypt(encrypted, with: key) else {
                // Key/decrypt may succeed later; do not pin empty cache as loaded.
                return []
            }
            let decoded = try Self.decoder.decode([AIContextIndexEntry].self, from: plainData)
            indexCache = decoded
            hasLoadedIndex = true
            return decoded
        } catch {
            // Corrupt or schema-mismatch index; retry on next read after repair.
            indexCache = []
            return []
        }
    }

    private func writeIndexEntries(_ entries: [AIContextIndexEntry]) async {
        do {
            try ensureStorageDirectory()
            guard let key = await currentKey() else { return }
            let plainData = try Self.encoder.encode(entries)
            guard let encrypted = encryptData(plainData, with: key) else { return }
            try encrypted.write(to: indexFileURL, options: .atomic)
            try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: indexFileURL.path)
            indexCache = entries
            hasLoadedIndex = true
        } catch {
            NSLog("AIContextNote: index write failed %@", error.localizedDescription)
        }
    }

    private func ensureStorageDirectory() throws {
        let directory = rootDirectoryURL
        var isDir: ObjCBool = false
        let exists = fileManager.fileExists(atPath: directory.path, isDirectory: &isDir)

        if exists {
            if !isDir.boolValue {
                try fileManager.removeItem(at: directory)
                try fileManager.createDirectory(
                    at: directory,
                    withIntermediateDirectories: true,
                    attributes: [.posixPermissions: 0o700]
                )
            } else {
                try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
            }
            return
        }

        try fileManager.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
    }

    // MARK: - Crypto (same key as AIMemory)

    private func currentKey() async -> SymmetricKey? {
        guard let keyData = await MainActor.run(
            resultType: Data?.self,
            body: { AIMemoryKeychainService.shared.getOrCreateKeyData() }
        ) else { return nil }
        return SymmetricKey(data: keyData)
    }

    private func encryptData(_ data: Data, with key: SymmetricKey) -> Data? {
        do {
            let sealed = try AES.GCM.seal(data, using: key)
            return sealed.combined
        } catch {
            NSLog("AIContextNote: encrypt failed %@", error.localizedDescription)
            return nil
        }
    }

    private func encryptPlaintext(_ string: String, with key: SymmetricKey) -> Data? {
        guard let data = string.data(using: .utf8) else { return nil }
        return encryptData(data, with: key)
    }

    private func decrypt(_ data: Data, with key: SymmetricKey) -> Data? {
        do {
            let sealed = try AES.GCM.SealedBox(combined: data)
            return try AES.GCM.open(sealed, using: key)
        } catch {
            return nil
        }
    }

    // MARK: - Plaintext format

    private func buildPlaintextDocument(
        title: String,
        source: String,
        body: String,
        createdAt: Date,
        expiresAt: Date,
        ttlSeconds: Int,
        conversationID: UUID?
    ) -> String {
        var lines: [String] = ["---"]
        lines.append("title: \(yamlDoubleQuoted(title))")
        lines.append("source: \(yamlDoubleQuoted(source))")
        lines.append("created_at: \(yamlDoubleQuoted(ioDateFormatter.string(from: createdAt)))")
        lines.append("expires_at: \(yamlDoubleQuoted(ioDateFormatter.string(from: expiresAt)))")
        lines.append("ttl_seconds: \(ttlSeconds)")
        if let cid = conversationID {
            lines.append("conversation_id: \(yamlDoubleQuoted(cid.uuidString))")
        }
        lines.append("---")
        lines.append(body)
        return lines.joined(separator: "\n")
    }

    private func yamlDoubleQuoted(_ s: String) -> String {
        let escaped = s
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\r")
        return "\"\(escaped)\""
    }

    private func extractBody(fromPlaintext plain: String) -> String? {
        guard plain.hasPrefix("---\n") else {
            return plain
        }
        let rest = plain.dropFirst(4)
        guard let range = rest.range(of: "\n---\n") else {
            return String(rest)
        }
        let afterHeader = rest[range.upperBound...]
        return String(afterHeader)
    }

    // MARK: - Validation

    /// If the text contains CJK unified ideographs (Han), the whole string is counted in **characters**; otherwise in **words** (whitespace-separated).
    private func normalizedField(_ raw: String, maxUnits: Int) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        // `trimmingCharacters` only strips leading/trailing; internal line breaks remain and must be rejected
        // so YAML frontmatter single-line quoted values stay valid.
        if trimmed.rangeOfCharacter(from: .newlines) != nil {
            return nil
        }
        let units = measureUnits(trimmed)
        guard units <= maxUnits else { return nil }
        return trimmed
    }

    private func measureUnits(_ s: String) -> Int {
        if containsHanScript(s) {
            return s.count
        }
        return s.split { $0.isWhitespace || $0.isNewline }.filter { !$0.isEmpty }.count
    }

    private func containsHanScript(_ s: String) -> Bool {
        s.unicodeScalars.contains { scalar in
            switch scalar.value {
            case 0x4E00...0x9FFF, 0x3400...0x4DBF, 0x20000...0x2A6DF, 0x2A700...0x2B73F, 0x2B740...0x2B81F, 0x2B820...0x2CEAF, 0x2CEB0...0x2EBEF, 0x30000...0x3134F:
                return true
            default:
                return false
            }
        }
    }

    private func normalizedTTL(_ value: Int?) -> Int? {
        guard let value, value > 0 else { return nil }
        return max(minTTLSeconds, min(value, maxTTLSeconds))
    }

    private func pruneExpired(_ entries: [AIContextIndexEntry], now: Date) -> [AIContextIndexEntry] {
        entries.filter { $0.expiresAt > now }
    }

    private func activeNoteCount() async -> Int {
        let all = await readIndexEntries()
        let now = Date()
        return all.filter { $0.expiresAt > now }.count
    }

    /// Remaining saves for this turn (does not decrement). Used to gate attempts before validation.
    private func turnWriteRemaining(for turnID: UUID) -> Int {
        writeQuotaByTurn[turnID] ?? 0
    }

    /// Call only after a successful save so failed attempts do not burn the per-turn quota.
    private func consumeTurnQuota(for turnID: UUID) -> Bool {
        let remaining = writeQuotaByTurn[turnID] ?? 0
        guard remaining > 0 else { return false }
        writeQuotaByTurn[turnID] = remaining - 1
        return true
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .custom { date, enc in
            var container = enc.singleValueContainer()
            let formatter = ISO8601DateFormatter()
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            try container.encode(formatter.string(from: date))
        }
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { dec in
            let container = try dec.singleValueContainer()
            let value = try container.decode(String.self)
            let formatter = ISO8601DateFormatter()
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = formatter.date(from: value) {
                return date
            }
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Invalid ISO8601 date string: \(value)"
            )
        }
        return decoder
    }()
}
