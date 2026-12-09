// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import DeckSync
import Foundation

/// Gives the data of a clip that is too large for its record, in the form of `ClipPayload.blob`.
nonisolated protocol ClipBlobSource: Sendable {
    /// Nil when there is none, or not yet.
    func blob(for clipID: String) async throws -> Data?
}

/// Asks devices nearby first, and iCloud when none of them has it.
nonisolated struct RemoteBlobSource: ClipBlobSource {
    let nearby: NearbyLink?
    let cloud: CloudLink?

    func blob(for clipID: String) async throws -> Data? {
        if let file = try? await nearby?.blob(clipID) { return try Self.take(file) }
        return try await cloud?.blob(clipID).flatMap(Self.take)
    }

    /// Reads a download and removes its file. One that is too large to hold is dropped.
    private static func take(_ file: URL) throws -> Data? {
        defer { try? FileManager.default.removeItem(at: file) }
        guard let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= HistoryBlobSource.sizeLimit else { return nil }
        return try Data(contentsOf: file)
    }
}
