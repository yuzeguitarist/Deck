// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// The folders the person attached to a chat, for reading only: what is in them, where a text is, and
// what a file says. Nothing outside them can be named.

import Foundation

nonisolated struct AIFolderReader: Sendable {
    struct Failure: LocalizedError {
        var message: String
        var errorDescription: String? { message }
    }

    struct Entry: Equatable, Sendable {
        /// Path relative to the requested folder. Folders end with a slash.
        var path: String
        /// A file's bytes, or how many files a folder has; nil when counting them took too long.
        var size: Int?
    }

    struct Match: Equatable, Sendable {
        var file: String
        var line: Int
        var text: String
    }

    let folders: [URL]

    init(_ folders: [URL]) {
        self.folders = folders.map(Self.real)
    }

    /// Generated folders that are skipped.
    private static let skipped: Set<String> = [
        "node_modules", "target", "build", "dist", "DerivedData", "Pods", "Carthage", "__pycache__", "venv", "vendor", "coverage"
    ]
    private static let mostFiles = 20_000
    /// Counting stops at this number of files.
    private static let counted = 2_000
    /// Time limit for counting the files of subfolders.
    private static let patience: TimeInterval = 0.3
    private static let largestFile = 25 * 1024 * 1024

    // MARK: - Places

    /// The file or folder a path names: a whole path, or one that begins in or with an attached folder.
    func place(_ path: String) throws -> URL {
        guard !folders.isEmpty else { throw Failure(message: "The person has not attached a folder to this chat. Ask them to.") }
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        var named: [URL] = []
        if trimmed.hasPrefix("/") || trimmed.hasPrefix("~") {
            named = [URL(fileURLWithPath: (trimmed as NSString).expandingTildeInPath)]
        } else {
            named = folders.map { $0.appendingPathComponent(trimmed) } + folders.map { $0.deletingLastPathComponent().appendingPathComponent(trimmed) }
        }
        for url in named.map(Self.real) where isInside(url) && FileManager.default.fileExists(atPath: url.path) {
            if Self.holdsSecrets(url) {
                throw Failure(message: "Files like this usually hold keys or passwords, so Deck does not read them from a folder. The person can attach it by itself.")
            }
            if isBlockedByPathPolicy(url) {
                throw Failure(message: "Hidden, generated, or package paths cannot be accessed from an attached folder.")
            }
            return url
        }
        let known = folders.map(\.path).joined(separator: ", ")
        throw Failure(message: "There is no \(trimmed) in what the person attached: \(known)")
    }

    /// Where a path really leads. Foundation's own way leaves out /private, and the files in a folder then
    /// seem to be elsewhere.
    private static func real(_ url: URL) -> URL {
        guard let path = realpath(url.path, nil) else { return url.standardizedFileURL }
        defer { free(path) }
        return URL(fileURLWithPath: String(cString: path))
    }

    private func isInside(_ url: URL) -> Bool {
        matchingRoot(for: url) != nil
    }

    private func matchingRoot(for url: URL) -> URL? {
        folders.first { url.path == $0.path || url.path.hasPrefix($0.path + "/") }
    }

    /// Enforces the same hidden-path, skipped-directory, and package-descendant exclusions on direct
    /// path access (`place`, `text`, `find`) that `list` and `files(below:)` enforce during enumeration (AI-10).
    private func isBlockedByPathPolicy(_ resolvedURL: URL) -> Bool {
        guard let root = matchingRoot(for: resolvedURL) else { return true }
        if resolvedURL.path == root.path { return false }

        let relativePath = String(resolvedURL.path.dropFirst(root.path.count + 1))
        let components = relativePath.split(separator: "/").map(String.init)
        var current = root
        for component in components {
            if component.hasPrefix(".") || Self.skipped.contains(component) {
                return true
            }
            current = current.appendingPathComponent(component)
            guard let values = try? current.resourceValues(forKeys: [.isPackageKey, .isHiddenKey]) else {
                return true
            }
            if values.isHidden == true || values.isPackage == true {
                return true
            }
        }
        return false
    }

    private static func isFolder(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
    }

    func isFolder(_ url: URL) -> Bool { Self.isFolder(url) }

    /// Names of files that usually contain credentials. They are never read through a folder, only as separate
    /// attachments.
    private static func holdsSecrets(_ url: URL) -> Bool {
        let name = url.lastPathComponent.lowercased()
        let names: Set<String> = [".netrc", "_netrc", ".npmrc", ".pypirc", ".pgpass", ".git-credentials", ".htpasswd", ".vault-token", "credentials", "secrets"]
        let kinds: Set<String> = ["pem", "key", "p12", "pfx", "p8", "ppk", "jks", "keystore", "keychain", "keychain-db", "kdbx", "mobileprovision"]
        return name.hasPrefix(".env") || ["id_rsa", "id_dsa", "id_ecdsa", "id_ed25519"].contains { name.hasPrefix($0) }
            || names.contains(name) || names.contains((name as NSString).deletingPathExtension) && name.contains(".")
            || kinds.contains(url.pathExtension.lowercased())
            || url.pathComponents.contains { [".ssh", ".aws", ".gnupg", ".kube", ".docker", ".password-store"].contains($0) }
    }

    // MARK: - Looking

    /// What is directly in a folder, folders first; or every file below it that fits `pattern`.
    func list(_ folder: URL, matching pattern: String? = nil) throws -> [Entry] {
        if let pattern {
            return files(below: folder).filter { Self.fits($0, pattern) }.map { Entry(path: Self.path(of: $0, in: folder), size: Self.size(of: $0)) }
        }
        let inside = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey], options: [.skipsHiddenFiles])
        let end = Date(timeIntervalSinceNow: Self.patience)
        let entries = inside
            .filter { !(Self.isFolder($0) && Self.skipped.contains($0.lastPathComponent)) }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            .map { url in
                guard Self.isFolder(url) else { return Entry(path: url.lastPathComponent, size: Self.size(of: url)) }
                let count = files(below: url, most: Self.counted, until: end).count
                return Entry(path: url.lastPathComponent + "/", size: Date() < end ? count : nil)
            }
        return entries.filter { $0.path.hasSuffix("/") } + entries.filter { !$0.path.hasSuffix("/") }
    }

    /// Enumerates the files below a folder without hidden, generated and sensitive ones.
    private func files(below folder: URL, most: Int = mostFiles, until end: Date = .distantFuture) -> [URL] {
        guard Date() < end else { return [] }
        let keys: [URLResourceKey] = [.isDirectoryKey, .isRegularFileKey, .fileSizeKey]
        guard let all = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        var files: [URL] = []
        for case let url as URL in all {
            let values = try? url.resourceValues(forKeys: Set(keys))
            if values?.isDirectory == true {
                if Self.skipped.contains(url.lastPathComponent) { all.skipDescendants() }
            } else if values?.isRegularFile == true {
                files.append(url)
                if files.count == most || files.count.isMultiple(of: 64) && Date() >= end { break }
            }
        }
        return files
    }

    /// Whether a file's name, or its path when the pattern has a slash, fits one like `*.swift`.
    private static func fits(_ file: URL, _ pattern: String) -> Bool {
        pattern.split(separator: ",").contains { part in
            let pattern = part.trimmingCharacters(in: .whitespaces)
            let subject = pattern.contains("/") ? file.path : file.lastPathComponent
            return fnmatch(pattern.contains("/") ? "*" + pattern.replacingOccurrences(of: "**/", with: "*") : pattern, subject, FNM_CASEFOLD) == 0
        }
    }

    private static func path(of file: URL, in folder: URL) -> String {
        file.path.hasPrefix(folder.path + "/") ? String(file.path.dropFirst(folder.path.count + 1)) : file.lastPathComponent
    }

    private static func size(of file: URL) -> Int {
        (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
    }

    // MARK: - Searching

    /// The lines that have a text, or fit a regular expression between slashes, and whether there are more.
    @concurrent
    func find(
        _ text: String, below place: URL, in pattern: String? = nil, limit: Int, perFile: Int = .max
    ) async throws -> (matches: [Match], hasMore: Bool) {
        let isExpression = text.count > 2 && text.hasPrefix("/") && text.hasSuffix("/")
        let expression: NSRegularExpression
        do {
            expression = try NSRegularExpression(
                pattern: isExpression ? String(text.dropFirst().dropLast()) : NSRegularExpression.escapedPattern(for: text), options: [.caseInsensitive, .anchorsMatchLines])
        } catch {
            throw Failure(message: "This regular expression is not valid.")
        }
        let resolvedPlace = Self.real(place)
        guard !Self.holdsSecrets(resolvedPlace) else {
            throw Failure(message: "Files like this usually hold keys or passwords, so Deck does not read them from a folder. The person can attach it by itself.")
        }
        guard !isBlockedByPathPolicy(resolvedPlace) else {
            throw Failure(message: "Hidden, generated, or package paths cannot be accessed from an attached folder.")
        }
        let all = Self.isFolder(resolvedPlace) ? files(below: resolvedPlace) : [resolvedPlace]
        let searched = all.filter { pattern == nil || Self.fits($0, pattern ?? "") }
        let folder = Self.isFolder(place) ? place : place.deletingLastPathComponent()
        // Several files at once, each batch complete before the next, so that the first matches are the first files'.
        var matches: [Match] = []
        var hasMore = all.count == Self.mostFiles
        let batch = 64
        for start in stride(from: 0, to: searched.count, by: batch) where matches.count <= limit {
            try Task.checkCancellation()
            let found = await withTaskGroup(of: (Int, [Match]).self) { group in
                for index in start..<min(start + batch, searched.count) {
                    group.addTask { (index, Self.matches(of: expression, in: searched[index], folder: folder, most: min(perFile, limit) + 1)) }
                }
                return await group.reduce(into: [Int: [Match]]()) { $0[$1.0] = $1.1 }
            }
            for index in start..<min(start + batch, searched.count) {
                let inFile = found[index] ?? []
                matches += inFile.prefix(perFile)
                hasMore = hasMore || inFile.count > perFile
            }
        }
        return (Array(matches.prefix(limit)), hasMore || matches.count > limit)
    }

    private static func matches(of expression: NSRegularExpression, in file: URL, folder: URL, most: Int) -> [Match] {
        guard !holdsSecrets(file), size(of: file) <= largestFile, let data = try? Data(contentsOf: file, options: .mappedIfSafe) else { return [] }
        let isDocument = data.starts(with: Data("%PDF".utf8)) || ["doc", "docx", "odt", "rtf"].contains(file.pathExtension.lowercased())
        guard isDocument || !data.prefix(4_096).contains(0),
              let text = isDocument ? try? AIMessageAttachment.text(in: data, name: file.lastPathComponent) : String(data: data, encoding: .utf8) else { return [] }
        let whole = text as NSString
        guard expression.firstMatch(in: text, range: NSRange(location: 0, length: whole.length)) != nil else { return [] }
        var matches: [Match] = []
        var line = 0
        text.enumerateLines { content, stop in
            line += 1
            guard expression.firstMatch(in: content, range: NSRange(content.startIndex..., in: content)) != nil else { return }
            matches.append(Match(file: path(of: file, in: folder), line: line, text: String(content.trimmingCharacters(in: .whitespaces).prefix(300))))
            stop = matches.count == most
        }
        return matches
    }

    // MARK: - Reading

    /// The whole text of a file, also that in a document or a picture.
    @concurrent
    func text(of file: URL) async throws -> String {
        let resolvedFile = Self.real(file)
        guard !Self.holdsSecrets(resolvedFile) else {
            throw Failure(message: "Files like this usually hold keys or passwords, so Deck does not read them from a folder. The person can attach it by itself.")
        }
        guard !isBlockedByPathPolicy(resolvedFile) else {
            throw Failure(message: "Hidden, generated, or package paths cannot be accessed from an attached folder.")
        }
        guard Self.size(of: resolvedFile) <= Self.largestFile else { throw Failure(message: "This file is too large to read.") }
        let data = try Data(contentsOf: resolvedFile, options: .mappedIfSafe)
        if AIMessageAttachment.isPicture(data, name: resolvedFile.lastPathComponent) { return await AIMessageAttachment.text(in: data) }
        return try AIMessageAttachment.text(in: data, name: resolvedFile.lastPathComponent)
    }

    // MARK: - For the model

    /// A folder as the model first sees it: where it is and what is in it.
    static func overview(of folder: URL) throws -> String {
        let reader = AIFolderReader([folder])
        let entries = try reader.list(reader.folders[0])
        let shown = entries.prefix(80).map(line)
        let more = entries.count > shown.count ? ["… and \(entries.count - shown.count) more"] : []
        return (["The folder \(reader.folders[0].path), to read with look_in_folder (in run_script if you do not have it yourself). It has:"] + shown + more)
            .joined(separator: "\n")
    }

    static func line(_ entry: Entry) -> String {
        guard let size = entry.size else { return entry.path }
        guard !entry.path.hasSuffix("/") else { return "\(entry.path)  \(size)\(size == counted ? "+" : "") files" }
        return "\(entry.path)  \(size < 1_000 ? "\(size) B" : "\((size + 500) / 1_000) KB")"
    }
}
