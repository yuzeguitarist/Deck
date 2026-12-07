// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

struct ClipboardMigrationProgress: Equatable {
    let imported: Int
    let total: Int

    var fraction: Double {
        guard total > 0 else { return 0 }
        return Double(imported) / Double(total)
    }
}

protocol ClipboardMigrationAdapter {
    var displayName: String { get }
    func storageURL() -> URL?
    func scanItemCount() async throws -> Int
    func importItems(progress: @escaping (ClipboardMigrationProgress) -> Void) async throws -> Int
}

extension ClipboardMigrationAdapter {
    func insertBatchEnsuringDatabase(_ items: [ClipboardItem]) async -> Int {
        guard !items.isEmpty else { return 0 }
        DeckSQLManager.shared.setup()
        var inserted = await DeckSQLManager.shared.insertBatch(items).count
        if inserted == 0 {
            // Retry once in case the database was initializing.
            DeckSQLManager.shared.setup()
            inserted = await DeckSQLManager.shared.insertBatch(items).count
        }
        return inserted
    }
}

enum MigrationError: LocalizedError {
    case sourceNotFound
    case authenticationFailed
    case openFailed(String)
    case schemaUnsupported
    case queryFailed(String)

    var errorDescription: String? {
        switch self {
        case .sourceNotFound:
            return "Source database not found"
        case .authenticationFailed:
            return "Authentication failed"
        case .openFailed(let message):
            return "Unable to open source database: \(message)"
        case .schemaUnsupported:
            return "Unsupported database schema"
        case .queryFailed(let message):
            return "Failed to read source data: \(message)"
        }
    }
}
