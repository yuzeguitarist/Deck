// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Temporary file helper for drag/export operations.

import Foundation

final class TemporaryFileManager {
    static let shared = TemporaryFileManager()

    private nonisolated final class CleanupScheduler: @unchecked Sendable {
        private let queue = DispatchQueue(label: "com.deck.tempfiles", qos: .utility)
        private let baseURL: URL
        private let maxAge: TimeInterval
        private var cleanupTimer: DispatchSourceTimer?

        init(baseURL: URL, maxAge: TimeInterval) {
            self.baseURL = baseURL
            self.maxAge = maxAge
        }

        func scheduleCleanup() {
            queue.async { [weak self] in
                guard let self, self.cleanupTimer == nil else { return }
                self.armTimer(after: self.maxAge)
            }
        }

        func cleanupExpired() {
            queue.async { [weak self] in
                self?.performCleanupOnQueue()
            }
        }

        private func armTimer(after delay: TimeInterval) {
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + delay, repeating: .never, leeway: .seconds(300))
            timer.setEventHandler { [weak self] in
                guard let self else { return }
                self.cleanupTimer?.cancel()
                self.cleanupTimer = nil
                self.performCleanupOnQueue()
            }
            timer.resume()
            cleanupTimer = timer
        }

        private func performCleanupOnQueue() {
            let fm = FileManager.default
            guard fm.fileExists(atPath: baseURL.path) else { return }
            let now = Date()
            let urls = (try? fm.contentsOfDirectory(
                at: baseURL,
                includingPropertiesForKeys: [.contentModificationDateKey, .creationDateKey],
                options: [.skipsHiddenFiles]
            )) ?? []
            var earliestRemainingExpiry: TimeInterval?
            for url in urls {
                let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .creationDateKey])
                let date = values?.contentModificationDate ?? values?.creationDate ?? now
                let age = now.timeIntervalSince(date)
                if age > maxAge {
                    try? fm.removeItem(at: url)
                } else {
                    let remaining = max(60, maxAge - age)
                    earliestRemainingExpiry = min(earliestRemainingExpiry ?? remaining, remaining)
                }
            }
            if let nextDelay = earliestRemainingExpiry, cleanupTimer == nil {
                armTimer(after: nextDelay)
            }
        }
    }

    private let baseURL: URL
    /// The clipboard may hold the files until then, and an app they were dragged to may still read them.
    private let maxAge: TimeInterval = 24 * 60 * 60
    private let scheduler: CleanupScheduler

    private init() {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("DeckDragExport", isDirectory: true)
        baseURL = base
        scheduler = CleanupScheduler(baseURL: base, maxAge: maxAge)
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
        _ = fileURL
        scheduler.scheduleCleanup()
    }

    private func cleanupExpired() {
        scheduler.cleanupExpired()
    }
}
