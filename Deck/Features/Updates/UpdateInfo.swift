// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

struct UpdateInfo: Identifiable, Sendable {
    let id = UUID()
    let version: SemVer
    let tag: String
    let releasePageURL: URL
    let downloadURL: URL
    let signatureDownloadURL: URL?
    let releaseNotes: String?
    let publishedAt: Date?
    let assetName: String
    let assetSHA256: String
    let assetSize: Int64?
    let assetVersionTag: String

    init(
        version: SemVer,
        tag: String,
        releasePageURL: URL,
        downloadURL: URL,
        signatureDownloadURL: URL? = nil,
        releaseNotes: String?,
        publishedAt: Date?,
        assetName: String,
        assetSHA256: String,
        assetSize: Int64?,
        assetVersionTag: String
    ) {
        self.version = version
        self.tag = tag
        self.releasePageURL = releasePageURL
        self.downloadURL = downloadURL
        self.signatureDownloadURL = signatureDownloadURL
        self.releaseNotes = releaseNotes
        self.publishedAt = publishedAt
        self.assetName = assetName
        self.assetSHA256 = assetSHA256
        self.assetSize = assetSize
        self.assetVersionTag = assetVersionTag
    }

    var versionString: String { version.description }

    func withIntegrity(
        assetSHA256: String,
        assetSize: Int64?,
        assetVersionTag: String,
        assetName: String,
        signatureDownloadURL: URL? = nil
    ) -> UpdateInfo {
        UpdateInfo(
            version: version,
            tag: tag,
            releasePageURL: releasePageURL,
            downloadURL: downloadURL,
            signatureDownloadURL: signatureDownloadURL ?? self.signatureDownloadURL,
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
