// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CryptoKit
import Foundation

/// Files in which downloads of originals grow, in a folder that the app chooses. Each belongs to one copy of a clip
/// and to where it comes from. Only a copy with a whole-content digest may change sources.
struct Partials: Sendable {
    enum Way: Sendable {
        case cloud
        case ranges
        /// From the device with this id.
        case near(String)

        var name: String {
            switch self {
            case .cloud: "cloud"
            case .ranges: "ranges"
            case .near(let device): "near-" + Partials.name(of: device)
            }
        }
    }

    let folder: URL

    /// How long a download that does not go on is kept.
    static let lifetime: TimeInterval = 7 * 86400

    /// Where downloads go when the app does not choose.
    static let standard = FileManager.default.temporaryDirectory.appending(path: "DeckSync Partials", directoryHint: .isDirectory)

    /// The file for a copy, which may have parts already. Files of other copies of the same clip are deleted: nobody
    /// finishes them any more.
    func file(for blob: Replica.Blob, _ way: Way, digest: Data? = nil) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let clip = Self.name(of: blob.id) + "-"
        let copy = clip + "\(blob.stamp.time)-\(blob.stamp.device)-"
        for name in try FileManager.default.contentsOfDirectory(atPath: folder.path) where name.hasPrefix(clip) && !name.hasPrefix(copy) {
            try? FileManager.default.removeItem(at: folder.appending(path: name))
        }
        let file = folder.appending(path: copy + way.name)
        // A crash between two writes can leave a hole. Only a closed, truncated prefix
        // handed off below can outlive a parallel transfer.
        if case .ranges = way, FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
        if let shared = sharedPrefix(blob, digest), length(shared) > length(file) {
            try? FileManager.default.removeItem(at: file)
            try? FileManager.default.moveItem(at: shared, to: file)
        }
        return file
    }

    /// Hand off a closed prefix, never an active writer. All paths verify the whole file.
    func keepPrefix(_ file: URL, of blob: Replica.Blob, layout: Clip.Blob) {
        guard let shared = sharedPrefix(blob, layout.digest) else { return }
        let count = length(file)
        guard count > 0, count < layout.size, count > length(shared) else { return }
        try? FileManager.default.removeItem(at: shared)
        try? FileManager.default.moveItem(at: file, to: shared)
    }

    private func sharedPrefix(_ blob: Replica.Blob, _ digest: Data?) -> URL? {
        guard let digest, digest.count == Clip.Blob.digestLength else { return nil }
        return folder.appending(path: "\(Self.name(of: blob.id))-\(blob.stamp.time)-\(blob.stamp.device)-shared-\(digest.hex)")
    }

    func length(_ file: URL) -> Int {
        // A URL can cache the size from before the writer resumed.
        (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.intValue ?? 0
    }

    /// A download is complete in `file`, which the caller moves away. What other ways brought of the same clip is
    /// deleted.
    func complete(_ file: URL, of blob: Replica.Blob) {
        let clip = Self.name(of: blob.id) + "-"
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return }
        for name in names where name.hasPrefix(clip) && name != file.lastPathComponent {
            try? FileManager.default.removeItem(at: folder.appending(path: name))
        }
    }

    /// Deletes the files that nobody finishes: those of copies that are no longer those of their clips, of clips
    /// that are gone, and of downloads that did not go on for `lifetime`. A file is found again by the id of its
    /// clip, which is its name, as the ids of clips are hashes.
    func sweep(_ replica: Replica, now: Date = Date()) async {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return }
        for name in names {
            let file = folder.appending(path: name)
            let changed = (try? FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate]) as? Date ?? .distantPast
            if now.timeIntervalSince(changed) < Self.lifetime, let copy = Self.copy(named: name), (try? await replica.blob(of: copy.id)) == copy {
                continue
            }
            try? FileManager.default.removeItem(at: file)
        }
    }

    /// The copy of the clip whose id is the start of the name: `<clip>-<time>-<device>-<way>`.
    private static func copy(named name: String) -> Replica.Blob? {
        let fields = name.split(separator: "-", maxSplits: 3, omittingEmptySubsequences: false)
        guard fields.count == 4, let time = UInt64(fields[1]), let device = UInt64(fields[2]) else { return nil }
        return Replica.Blob(id: String(fields[0]), stamp: Stamp(time: time, device: device))
    }

    /// The id itself when it is safe as a file name, as hashes are, and else a hash of it.
    static func name(of id: String) -> String {
        let isPlain = (1...128).contains(id.utf8.count) && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
        return isPlain ? id : Data(SHA256.hash(data: Data(id.utf8))).hex
    }
}
