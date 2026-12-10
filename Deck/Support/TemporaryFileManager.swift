// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Temporary file helper for drag/export operations.

import Foundation

final class TemporaryFileManager {
    static let shared = TemporaryFileManager()

    private let queue = DispatchQueue(label: "com.deck.tempfiles", qos: .utility)
    private let baseURL: URL
    /// The clipboard may hold the files until then, and an app they were dragged to may still read them.
    private let maxAge: TimeInterval = 24 * 60 * 60

    private init() {
        baseURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("DeckDragExport", isDirectory: true)
        cleanupExpired()
    }

    func writeData(_ data: Data, filename: String) throws -> URL {
        try writeFile(filename: filename) { url in
            try data.write(to: url, options: .atomic)
        }
    }

    func writeText(_ text: String, filename: String) throws -> URL {
        try writeFile(filename: filename) { url in
            try text.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    func copyFile(at sourceURL: URL, filename: String? = nil) throws -> URL {
        try writeFile(filename: filename ?? sourceURL.lastPathComponent) { url in
            try FileManager.default.copyItem(at: sourceURL, to: url)
        }
    }

    private func writeFile(filename: String, writer: (URL) throws -> Void) throws -> URL {
        try ensureBaseDirectoryExists()
        let fileURL = makeTempURL(filename: filename)
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try writer(fileURL)
        scheduleCleanup(for: fileURL)
        return fileURL
    }

    private func makeTempURL(filename: String) -> URL {
        baseURL
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
            .appendingPathComponent(filename, isDirectory: false)
    }

    private func ensureBaseDirectoryExists() throws {
        var isDir = ObjCBool(false)
        let path = baseURL.path
        if !FileManager.default.fileExists(atPath: path, isDirectory: &isDir) || !isDir.boolValue {
            try FileManager.default.createDirectory(at: baseURL, withIntermediateDirectories: true)
        }
    }

    private func scheduleCleanup(for fileURL: URL) {
        let directoryURL = fileURL.deletingLastPathComponent()
        queue.asyncAfter(deadline: .now() + maxAge) {
            try? FileManager.default.removeItem(at: directoryURL)
        }
    }

    private func cleanupExpired() {
        queue.async { [baseURL, maxAge] in
            let fm = FileManager.default
            guard fm.fileExists(atPath: baseURL.path) else { return }
            let now = Date()
            let urls = (try? fm.contentsOfDirectory(
                at: baseURL,
                includingPropertiesForKeys: [.contentModificationDateKey, .creationDateKey],
                options: [.skipsHiddenFiles]
            )) ?? []
            for url in urls {
                let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .creationDateKey])
                let date = values?.contentModificationDate ?? values?.creationDate ?? now
                if now.timeIntervalSince(date) > maxAge {
                    try? fm.removeItem(at: url)
                }
            }
        }
    }
}
