// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import DeckSync
import Foundation

/// What is written down about questions from other devices, in a file beside the history.
struct RemoteRequests: Codable {
    struct Origin: Codable {
        var device: String
        /// The chat the answer is in, once it has begun.
        var chat: UUID?
    }

    var ledger = RelayLedger()
    /// Where the requests come from that run now.
    var origins: [String: Origin] = [:]

    private static var file: URL {
        URL(fileURLWithPath: DeckSQLManager.shared.getStorageDirectory(), isDirectory: true).appendingPathComponent("RemoteRequests.json")
    }

    static func load() throws -> RemoteRequests {
        guard FileManager.default.fileExists(atPath: file.path) else { return RemoteRequests() }
        return try JSONDecoder().decode(RemoteRequests.self, from: Data(contentsOf: file))
    }

    @discardableResult
    func save() -> Bool {
        do {
            try JSONEncoder().encode(self).write(to: Self.file, options: .atomic)
            return true
        } catch {
            log.error("Remote AI: the requests cannot be saved: \(error)")
            return false
        }
    }
}
