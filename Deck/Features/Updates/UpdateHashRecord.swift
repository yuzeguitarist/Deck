// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CryptoKit
import Foundation

struct UpdateHashRecordStore {
    private static let schemaVersion = 1
    private static let directoryName = "Deck"
    private static let fileName = "update_hash_record.json"
    private static let signatureSalt = "DeckUpdateHashRecord:v1"

    static func persist(update: UpdateInfo, recordFileURL: URL? = nil) throws {
        let savedAt = Date()
        let record = UpdateHashRecord(
            schemaVersion: schemaVersion,
            version: update.versionString,
            tag: update.tag,
            sha256: update.assetSHA256.lowercased(),
            size: update.assetSize,
            assetName: update.assetName,
            assetVersionTag: update.assetVersionTag,
            releasePageURL: update.releasePageURL.absoluteString,
            downloadURL: update.downloadURL.absoluteString,
            signatureDownloadURL: update.signatureDownloadURL?.absoluteString,
            releaseNotes: update.releaseNotes,
            publishedAt: update.publishedAt,
            savedAt: savedAt,
            signature: signature(
                version: update.versionString,
                sha256: update.assetSHA256,
                size: update.assetSize,
                assetName: update.assetName,
                assetVersionTag: update.assetVersionTag,
                savedAt: savedAt
            )
        )

        let recordFileURL = resolvedRecordFileURL(recordFileURL)
        let dir = recordFileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)

        if FileManager.default.fileExists(atPath: recordFileURL.path) {
            try FileManager.default.removeItem(at: recordFileURL)
        }

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        let data = try encoder.encode(record)
        try data.write(to: recordFileURL, options: [.atomic])
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: recordFileURL.path)
    }

    static func loadValidatedRecord(recordFileURL: URL? = nil) throws -> UpdateHashRecord? {
        let recordFileURL = resolvedRecordFileURL(recordFileURL)
        guard FileManager.default.fileExists(atPath: recordFileURL.path) else { return nil }
        let data = try Data(contentsOf: recordFileURL)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let record = try decoder.decode(UpdateHashRecord.self, from: data)

        guard record.schemaVersion == schemaVersion else {
            throw UpdateError.updateHashRecordCorrupted
        }

        let expectedSignature = signature(
            version: record.version,
            sha256: record.sha256,
            size: record.size,
            assetName: record.assetName,
            assetVersionTag: record.assetVersionTag,
            savedAt: record.savedAt
        )
        guard expectedSignature.caseInsensitiveCompare(record.signature) == .orderedSame else {
            throw UpdateError.updateHashRecordCorrupted
        }
        return record
    }

    static func clearRecord(recordFileURL: URL? = nil) {
        let url = resolvedRecordFileURL(recordFileURL)
        try? FileManager.default.removeItem(at: url)
    }

    private static func resolvedRecordFileURL(_ explicitURL: URL?) -> URL {
        if let explicitURL {
            return explicitURL
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory

        return base
            .appendingPathComponent(directoryName, isDirectory: true)
            .appendingPathComponent(fileName, isDirectory: false)
    }

    private static func signature(
        version: String,
        sha256: String,
        size: Int64?,
        assetName: String,
        assetVersionTag: String,
        savedAt: Date
    ) -> String {
        let payload = [
            signatureSalt,
            version,
            sha256.lowercased(),
            size.map(String.init) ?? "nil",
            assetName,
            assetVersionTag,
            ISO8601DateFormatter().string(from: savedAt)
        ].joined(separator: "|")

        let digest = SHA256.hash(data: Data(payload.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}

struct UpdateHashRecord: Codable {
    let schemaVersion: Int
    let version: String
    let tag: String
    let sha256: String
    let size: Int64?
    let assetName: String
    let assetVersionTag: String
    let releasePageURL: String
    let downloadURL: String
    let signatureDownloadURL: String?
    let releaseNotes: String?
    let publishedAt: Date?
    let savedAt: Date
    let signature: String

    func toUpdateInfo() -> UpdateInfo? {
        guard let semver = SemVer.extract(from: version) else { return nil }
        guard let releaseURL = URL(string: releasePageURL), let downloadURL = URL(string: downloadURL) else {
            return nil
        }

        return UpdateInfo(
            version: semver,
            tag: tag,
            releasePageURL: releaseURL,
            downloadURL: downloadURL,
            signatureDownloadURL: signatureDownloadURL.flatMap(URL.init(string:)),
            releaseNotes: releaseNotes,
            publishedAt: publishedAt,
            assetName: assetName,
            assetSHA256: sha256,
            assetSize: size,
            assetVersionTag: assetVersionTag
        )
    }
}
