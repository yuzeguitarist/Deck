// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CryptoKit
import Foundation
import UniformTypeIdentifiers

/// Files of clips from other devices, beside the history in `Received/<clip>/<name>`. The history keeps such a clip
/// as the path of its file, and the folder goes when the clip goes.
nonisolated struct ReceivedFiles: Sendable {
    static let folderName = "Received"
    /// The folders of files from other devices in the storage folder: those of sync, and those of LAN sharing.
    static let folderNames = [folderName, "LANReceived"]
    /// A folder that no clip has is left this long, because its file may be on its way into the history.
    static let unclaimedAge: TimeInterval = 3600

    let root: URL

    init(storage: String) {
        root = URL(fileURLWithPath: storage, isDirectory: true).appendingPathComponent(Self.folderName, isDirectory: true)
    }

    /// The folder of a clip.
    func folder(of clipID: String) -> URL {
        root.appendingPathComponent(Self.folderName(of: clipID), isDirectory: true)
    }

    /// The id itself when it is safe as a file name, as hashes are, and else a hash of it.
    static func folderName(of clipID: String) -> String {
        let isPlain = (1...128).contains(clipID.utf8.count) && clipID.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
        return isPlain ? clipID : SHA256.hash(data: Data(clipID.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// A name that the file system takes for a file of another device: without slashes, colons and control
    /// characters, not hidden, and at most 255 bytes long. A file without a name is named after the start of its
    /// clip's id, with the extension of its type.
    static func fileName(_ name: String?, clipID: String, type: String) -> String {
        var name = String((name ?? "").map { "/:".contains($0) ? "-" : $0 }.filter { character in
            !character.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
        })
        name = name.trimmingCharacters(in: .whitespaces)
        while name.hasPrefix(".") { name.removeFirst() }
        if name.isEmpty {
            name = String(folderName(of: clipID).prefix(12))
            if let suffix = UTType(type)?.preferredFilenameExtension { name += "." + suffix }
        }
        let suffix = (name as NSString).pathExtension
        let ending = suffix.isEmpty || suffix.utf8.count > 32 ? "" : "." + suffix
        var base = ending.isEmpty ? name : String(name.dropLast(ending.count))
        while (base + ending).utf8.count > 255 { base.removeLast() }
        return base + ending
    }

    /// The file of a clip when it is there in full.
    func file(of clipID: String, named name: String, size: Int) -> URL? {
        let url = folder(of: clipID).appendingPathComponent(name)
        let found = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue
        return found == size ? url : nil
    }

    /// Moves a download into the folder of its clip, in place of what was there.
    func place(_ download: URL, for clipID: String, named name: String) throws -> URL {
        let target = try emptyFolder(of: clipID).appendingPathComponent(name)
        try FileManager.default.moveItem(at: download, to: target)
        return target
    }

    /// Writes data as the file of a clip, in place of what was there.
    func place(_ data: Data, for clipID: String, named name: String) throws -> URL {
        let target = try emptyFolder(of: clipID).appendingPathComponent(name)
        try data.write(to: target)
        return target
    }

    private func emptyFolder(of clipID: String) throws -> URL {
        let folder = folder(of: clipID)
        if FileManager.default.fileExists(atPath: folder.path) { try FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// Whether a path is a direct, non-escaping, non-symlink file in a non-symlink folder of this clip (N12).
    func isFile(_ path: String, of clipID: String) -> Bool {
        let rawFileURL = URL(fileURLWithPath: path)
        let expectedFolderURL = folder(of: clipID)
        if Self.isSymbolicLink(atPath: root.path)
            || Self.isSymbolicLink(atPath: expectedFolderURL.path)
            || Self.isSymbolicLink(atPath: rawFileURL.path) {
            return false
        }
        let url = rawFileURL.resolvingSymlinksInPath().standardizedFileURL
        let expectedFolder = expectedFolderURL.resolvingSymlinksInPath().standardizedFileURL
        return !url.lastPathComponent.isEmpty && url.deletingLastPathComponent().path == expectedFolder.path
    }

    private static func isSymbolicLink(atPath path: String) -> Bool {
        var st = stat()
        guard lstat(path, &st) == 0 else { return false }
        return (st.st_mode & S_IFMT) == S_IFLNK
    }

    /// Where a file among the files from other devices in `oldStorage` is after the storage folder was copied to
    /// `newStorage`, or nil for any other file.
    static func moved(_ path: String, from oldStorage: String, to newStorage: String) -> String? {
        let (old, new) = (URL(fileURLWithPath: oldStorage).standardizedFileURL.path, URL(fileURLWithPath: newStorage).standardizedFileURL.path)
        for folder in folderNames {
            let prefix = old + "/" + folder + "/"
            if path.hasPrefix(prefix) { return new + "/" + folder + "/" + path.dropFirst(prefix.count) }
        }
        return nil
    }

    /// Removes the folders of these clips.
    func remove(_ clipIDs: some Sequence<String>) {
        for id in clipIDs {
            let folder = folder(of: id)
            if FileManager.default.fileExists(atPath: folder.path) { try? FileManager.default.removeItem(at: folder) }
        }
    }

    /// Removes the folders of clips that the history does not have, once nothing changed in them for `unclaimedAge`.
    func sweep(keeping clipIDs: some Sequence<String>, now: Date = Date()) {
        let kept = Set(clipIDs.map(Self.folderName(of:)))
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: root.path) else { return }
        for name in names where !kept.contains(name) {
            let url = root.appendingPathComponent(name)
            guard let changed = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                  now.timeIntervalSince(changed) > Self.unclaimedAge else { continue }
            try? FileManager.default.removeItem(at: url)
        }
    }
}
