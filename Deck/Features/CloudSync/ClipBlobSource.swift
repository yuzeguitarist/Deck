// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import DeckSync
import Foundation

/// The data of a clip from another device. A new nearby source gets a turn even while iCloud waits.
nonisolated protocol ClipBlobSource: Sendable {
    /// Nil when there is none, or not yet. A file from another device is a download, which the caller moves away.
    func blob(for clipID: String, allowingCloud: Bool) async throws -> Original?
}

/// Asks nearby devices first, except for large originals on a slow Bluetooth connection.
nonisolated struct RemoteBlobSource: ClipBlobSource {
    let nearby: NearbyLink?
    let cloud: CloudLink?

    /// Where downloads grow until the history takes them.
    static var partials: URL {
        #if DEBUG
        if let storage = MemOptIsolation.active?.storage { return URL(fileURLWithPath: storage).appendingPathComponent("Partials", isDirectory: true) }
        #endif
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
        return caches.appendingPathComponent("Deck/Partials", isDirectory: true)
    }

    func blob(for clipID: String, allowingCloud: Bool) async throws -> Original? {
        guard allowingCloud else { return try await nearby?.blob(clipID).map(Original.file) }
        let fetch: @Sendable () async throws -> URL? = { try await cloud?.blob(clipID) }
        guard let nearby else { return try await fetch().map(Original.file) }
        return try await nearby.blob(clipID, fromCloud: fetch).map(Original.file)
    }
}
