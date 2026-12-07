// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

struct UpdateInfo: Identifiable, Sendable {
    let id = UUID()
    let version: SemVer
    let tag: String
    let releasePageURL: URL
    let downloadURL: URL
    let releaseNotes: String?
    let publishedAt: Date?
    let assetName: String
    let assetSHA256: String
    let assetSize: Int64?
    let assetVersionTag: String

    var versionString: String { version.description }

    func withIntegrity(
        assetSHA256: String,
        assetSize: Int64?,
        assetVersionTag: String,
        assetName: String
    ) -> UpdateInfo {
        UpdateInfo(
            version: version,
            tag: tag,
            releasePageURL: releasePageURL,
            downloadURL: downloadURL,
            releaseNotes: releaseNotes,
            publishedAt: publishedAt,
            assetName: assetName,
            assetSHA256: assetSHA256,
            assetSize: assetSize,
            assetVersionTag: assetVersionTag
        )
    }
}

enum UpdateCheckTrigger {
    case settings
    case daily
    case background

    var ignoresCooldown: Bool { self == .daily || self == .settings }
    var userInitiated: Bool { self == .settings }
}
