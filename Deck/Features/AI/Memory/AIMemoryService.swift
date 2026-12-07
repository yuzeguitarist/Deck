// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Cross-window AI memory with app-internal encryption (no biometric prompt).

import Foundation
import CryptoKit
import Security

struct AIMemoryRecord: Codable, Sendable, Identifiable, Equatable {
    var id: UUID
    var content: String
    var createdAt: Date
    var ttlSeconds: Int
    var expiresAt: Date
    var sourceConversationId: UUID?

    init(
        id: UUID = UUID(),
        content: String,
        createdAt: Date = Date(),
        ttlSeconds: Int,
        sourceConversationId: UUID? = nil
    ) {
        self.id = id
        self.content = content
        self.createdAt = createdAt
        self.ttlSeconds = ttlSeconds
        self.expiresAt = createdAt.addingTimeInterval(TimeInterval(ttlSeconds))
        self.sourceConversationId = sourceConversationId
    }

    func isExpired(at now: Date) -> Bool {
        expiresAt <= now
    }
}

struct AIMemoryStats: Sendable {
    let totalCount: Int
    let activeCount: Int
    let expiredCount: Int
}

struct AIMemoryCleanupResult: Sendable {
    let removedCount: Int
    let remainingCount: Int
}

struct AIMemoryWriteOutcome: Sendable {
    let ok: Bool
    let saved: Bool
    let reason: String
    let memory: String?
    let activeCount: Int
}

struct AIMemoryDeleteOutcome: Sendable {
    let ok: Bool
    let deleted: Bool
    let reason: String
    let deletedCount: Int
    let activeCount: Int
    let deletedMemoryIDs: [String]
}

final class AIMemoryKeychainService {
    static let shared = AIMemoryKeychainService()

    private let keychainService = "com.deck.ai-memory"
    private let keychainAccount = "memory-master-key-v1"

    private init() {}

    func getOrCreateKeyData() -> Data? {
        if let existing = readKeyData() {
            return existing
        }

        var randomBytes = [UInt8](repeating: 0, count: 32)
        let randomStatus = SecRandomCopyBytes(kSecRandomDefault, randomBytes.count, &randomBytes)
        guard randomStatus == errSecSuccess else {
            log.error("AIMemory: key generation failed with status=\(randomStatus)")
            return nil
        }

        let keyData = Data(randomBytes)
        guard saveKeyData(keyData) else { return nil }
        return keyData
    }

    private func readKeyData() -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]

        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess else {
            if status != errSecItemNotFound {
                log.error("AIMemory: keychain read failed status=\(status)")
            }
            return nil
        }
        return result as? Data
    }

    private func saveKeyData(_ keyData: Data) -> Bool {
        let baseQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount
        ]
        let updateAttributes: [String: Any] = [
            kSecValueData as String: keyData,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        let updateStatus = SecItemUpdate(baseQuery as CFDictionary, updateAttributes as CFDictionary)
        if updateStatus == errSecSuccess {
            return true
        }
        if updateStatus != errSecItemNotFound {
            log.error("AIMemory: keychain update failed status=\(updateStatus)")
            return false
        }

        var saveQuery = baseQuery
        saveQuery.merge([
            kSecValueData as String: keyData,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]) { _, new in new }

        let status = SecItemAdd(saveQuery as CFDictionary, nil)
        guard status == errSecSuccess else {
            log.error("AIMemory: keychain write failed status=\(status)")
            return false
        }
        return true
    }
}

actor AIMemoryService {
    static let shared = AIMemoryService()

    private let fileManager = FileManager.default
    private let maxMemoryChars = 30
    private let maxActiveMemories = 100
    private let maxInjectedMemories = 100
    private let minTTLSeconds = 3_600
    private let maxTTLSeconds = 60 * 60 * 24 * 365 * 10
    private let defaultTTLSeconds = 60 * 60 * 24 * 180
    private let memoryWritesPerTurn = 1

    private var hasLoadedCache = false
    private var memoryCache: [AIMemoryRecord] = []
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
            .appendingPathComponent("AIMemory", isDirectory: true)
    }

    private var storageFileURL: URL {
        rootDirectoryURL.appendingPathComponent("memories.enc", isDirectory: false)
    }

    func runtimeMemoryContext() async -> String {
        guard await MainActor.run(resultType: Bool.self, body: { DeckUserDefaults.aiMemoryEnabled }) else { return "" }

        let all = await readMemories()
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
        let selected = Array(active.prefix(maxInjectedMemories))

        var lines: [String] = []
        lines.append("<memory_context>")
        lines.append("Long-term user memory. If conflict exists, follow the latest user message.")
        for memory in selected {
            lines.append("- id: \(memory.id.uuidString)")
            lines.append("  created_at: \(ioDateFormatter.string(from: memory.createdAt))")
            lines.append("  expires_at: \(ioDateFormatter.string(from: memory.expiresAt))")
            lines.append("  content: \(memory.content)")
        }
        lines.append("</memory_context>")
        return lines.joined(separator: "\n")
    }

    func beginTurn(_ turnID: UUID) {
        writeQuotaByTurn[turnID] = memoryWritesPerTurn
    }

    func endTurn(_ turnID: UUID) {
        writeQuotaByTurn.removeValue(forKey: turnID)
    }

    // MARK: - Tool-facing write API

    func saveMemoryFromTool(
        content rawContent: String,
        ttlSeconds rawTTL: Int?,
        conversationID: UUID?,
        turnID: UUID?
    ) async -> AIMemoryWriteOutcome {
        guard await MainActor.run(resultType: Bool.self, body: { DeckUserDefaults.aiMemoryEnabled }) else {
            return AIMemoryWriteOutcome(
                ok: false,
                saved: false,
                reason: "memory_disabled",
                memory: nil,
                activeCount: 0
            )
        }

        if let turnID, !consumeTurnQuota(for: turnID) {
            let activeCount = await activeMemoryCount()
            return AIMemoryWriteOutcome(
                ok: false,
                saved: false,
                reason: "turn_limit_reached",
                memory: nil,
                activeCount: activeCount
            )
        }

        guard let content = normalizedMemoryContent(rawContent) else {
            let activeCount = await activeMemoryCount()
            return AIMemoryWriteOutcome(
                ok: false,
                saved: false,
                reason: "invalid_memory_content",
                memory: nil,
                activeCount: activeCount
            )
        }

        let ttlSeconds = normalizedTTL(rawTTL) ?? defaultTTLSeconds
        let now = Date()

        var next = await readMemories()
        if let existingIndex = next.firstIndex(where: { $0.content == content && $0.expiresAt > now }) {
            next[existingIndex].createdAt = now
            next[existingIndex].ttlSeconds = ttlSeconds
            next[existingIndex].expiresAt = now.addingTimeInterval(TimeInterval(ttlSeconds))
            next[existingIndex].sourceConversationId = conversationID
        } else {
            let newRecord = await MainActor.run {
                AIMemoryRecord(
                    content: content,
                    createdAt: now,
                    ttlSeconds: ttlSeconds,
                    sourceConversationId: conversationID
                )
            }
            next.append(newRecord)
        }

        next = enforceActiveLimit(next, now: now)
        await writeMemories(next)

        let activeCount = next.filter { $0.expiresAt > now }.count
        return AIMemoryWriteOutcome(
            ok: true,
            saved: true,
            reason: "saved",
            memory: content,
            activeCount: activeCount
        )
    }

    // MARK: - Management

    func memoryStats() async -> AIMemoryStats {
        let all = await readMemories()
        let now = Date()
        let active = all.filter { $0.expiresAt > now }.count
        return AIMemoryStats(
            totalCount: all.count,
            activeCount: active,
            expiredCount: max(all.count - active, 0)
        )
    }

    func cleanupExpiredMemories() async -> AIMemoryCleanupResult {
        let all = await readMemories()
        let now = Date()
        let remaining = all.filter { $0.expiresAt > now }
        let removed = max(all.count - remaining.count, 0)
        await writeMemories(remaining)
        return AIMemoryCleanupResult(removedCount: removed, remainingCount: remaining.count)
    }

    func deleteMemoriesFromTool(
        memoryIDs rawMemoryIDs: [String],
        contents rawContents: [String]
    ) async -> AIMemoryDeleteOutcome {
        let idCandidates = rawMemoryIDs
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let normalizedIDs = Set(idCandidates.compactMap(UUID.init(uuidString:)))
        let normalizedContents = Set(rawContents.compactMap { normalizedMemoryContent($0) })

        guard !normalizedIDs.isEmpty || !normalizedContents.isEmpty else {
            let activeCount = await activeMemoryCount()
            return AIMemoryDeleteOutcome(
                ok: false,
                deleted: false,
                reason: "no_selector",
                deletedCount: 0,
                activeCount: activeCount,
                deletedMemoryIDs: []
            )
        }

        var all = await readMemories()
        let matchedIDs = Set(all.filter { item in
            normalizedIDs.contains(item.id) || normalizedContents.contains(item.content)
        }.map(\.id))

        guard !matchedIDs.isEmpty else {
            let activeCount = await activeMemoryCount()
            return AIMemoryDeleteOutcome(
                ok: false,
                deleted: false,
                reason: "memory_not_found",
                deletedCount: 0,
                activeCount: activeCount,
                deletedMemoryIDs: []
            )
        }

        all.removeAll { matchedIDs.contains($0.id) }
        await writeMemories(all)

        let now = Date()
        let activeCount = all.filter { $0.expiresAt > now }.count
        let deletedMemoryIDs = matchedIDs.map(\.uuidString).sorted()
        return AIMemoryDeleteOutcome(
            ok: true,
            deleted: true,
            reason: "deleted",
            deletedCount: deletedMemoryIDs.count,
            activeCount: activeCount,
            deletedMemoryIDs: deletedMemoryIDs
        )
    }

    func listAllMemories() async -> [AIMemoryRecord] {
        await readMemories()
            .sorted { lhs, rhs in
                if lhs.createdAt != rhs.createdAt {
                    return lhs.createdAt > rhs.createdAt
                }
                return lhs.id.uuidString > rhs.id.uuidString
            }
    }

    // MARK: - Storage

    private func readMemories() async -> [AIMemoryRecord] {
        if hasLoadedCache { return memoryCache }
        hasLoadedCache = true

        do {
            try ensureStorageDirectory()
            let fileURL = storageFileURL
            guard fileManager.fileExists(atPath: fileURL.path) else {
                memoryCache = []
                return []
            }

            let encryptedData = try Data(contentsOf: fileURL, options: [.mappedIfSafe])
            guard !encryptedData.isEmpty else {
                memoryCache = []
                return []
            }
            guard let key = await currentKey(),
                  let plainData = decrypt(encryptedData, with: key) else {
                memoryCache = []
                return []
            }
            let decoded = try Self.decoder.decode([AIMemoryRecord].self, from: plainData)
            memoryCache = decoded
            return decoded
        } catch {
            memoryCache = []
            return []
        }
    }

    private func writeMemories(_ memories: [AIMemoryRecord]) async {
        do {
            try ensureStorageDirectory()
            guard let key = await currentKey() else { return }
            let plainData = try Self.encoder.encode(memories)
            guard let encryptedData = encrypt(plainData, with: key) else { return }

            let fileURL = storageFileURL
            try encryptedData.write(to: fileURL, options: .atomic)
            try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
            memoryCache = memories
            hasLoadedCache = true
        } catch {
            NSLog("AIMemory: write failed %@", error.localizedDescription)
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

    private func currentKey() async -> SymmetricKey? {
        guard let keyData = await MainActor.run(
            resultType: Data?.self,
            body: { AIMemoryKeychainService.shared.getOrCreateKeyData() }
        ) else { return nil }
        return SymmetricKey(data: keyData)
    }

    private func encrypt(_ data: Data, with key: SymmetricKey) -> Data? {
        do {
            let sealed = try AES.GCM.seal(data, using: key)
            return sealed.combined
        } catch {
            NSLog("AIMemory: encrypt failed %@", error.localizedDescription)
            return nil
        }
    }

    private func decrypt(_ data: Data, with key: SymmetricKey) -> Data? {
        do {
            let sealed = try AES.GCM.SealedBox(combined: data)
            return try AES.GCM.open(sealed, using: key)
        } catch {
            return nil
        }
    }

    // MARK: - Helpers

    private func normalizedMemoryContent(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let compact = trimmed.replacingOccurrences(of: "\n", with: " ")
        guard compact.count <= maxMemoryChars else { return nil }
        return compact
    }

    private func normalizedTTL(_ value: Int?) -> Int? {
        guard let value, value > 0 else { return nil }
        return max(minTTLSeconds, min(value, maxTTLSeconds))
    }

    private func enforceActiveLimit(_ memories: [AIMemoryRecord], now: Date) -> [AIMemoryRecord] {
        let active = memories.filter { $0.expiresAt > now }
        guard active.count > maxActiveMemories else { return memories }

        let activeSorted = active.sorted { lhs, rhs in
            if lhs.createdAt != rhs.createdAt {
                return lhs.createdAt > rhs.createdAt
            }
            return lhs.id.uuidString > rhs.id.uuidString
        }
        let keepActiveIDs = Set(activeSorted.prefix(maxActiveMemories).map(\.id))

        return memories.filter { item in
            item.expiresAt <= now || keepActiveIDs.contains(item.id)
        }
    }

    private func consumeTurnQuota(for turnID: UUID) -> Bool {
        let remaining = writeQuotaByTurn[turnID] ?? 0
        guard remaining > 0 else { return false }
        writeQuotaByTurn[turnID] = remaining - 1
        return true
    }

    private func activeMemoryCount() async -> Int {
        let all = await readMemories()
        let now = Date()
        return all.filter { $0.expiresAt > now }.count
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
