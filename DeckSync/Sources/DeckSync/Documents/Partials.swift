// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CryptoKit
import Foundation

/// Files in which downloads of originals grow, in a folder that the app chooses. Each belongs to one copy of a clip
/// and to where it comes from: a Mac may give out other bytes for the same copy another time, and the parts in
/// iCloud were made once.
struct Partials: Sendable {
    enum Way: Sendable {
        case cloud
        /// From the device with this id.
        case near(String)

        var name: String {
            switch self {
            case .cloud: "cloud"
            case .near(let device): "near-" + Partials.name(of: device)
            }
        }
    }

    let folder: URL

    /// Where downloads go when the app does not choose.
    static let standard = FileManager.default.temporaryDirectory.appending(path: "DeckSync Partials", directoryHint: .isDirectory)

    /// The file for a copy, which may have parts already. Files of other copies of the same clip are deleted: nobody
    /// finishes them any more.
    func file(for blob: Replica.Blob, _ way: Way) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let clip = Self.name(of: blob.id) + "-"
        let copy = clip + "\(blob.stamp.time)-\(blob.stamp.device)-"
        for name in try FileManager.default.contentsOfDirectory(atPath: folder.path) where name.hasPrefix(clip) && !name.hasPrefix(copy) {
            try? FileManager.default.removeItem(at: folder.appending(path: name))
        }
        return folder.appending(path: copy + way.name)
    }

    /// The id itself when it is safe as a file name, as hashes are, and else a hash of it.
    static func name(of id: String) -> String {
        let isPlain = (1...128).contains(id.utf8.count) && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
        return isPlain ? id : Data(SHA256.hash(data: Data(id.utf8))).hex
    }
}
