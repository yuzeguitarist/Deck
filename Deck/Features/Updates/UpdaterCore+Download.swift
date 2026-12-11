// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CryptoKit
import Foundation

extension UpdaterCore {
    static let maxDMGDownloadBytes: Int64 = 512 * 1024 * 1024
    static let maxSignatureDownloadBytes: Int64 = UpdateReleaseSignature.maxEnvelopeBytes

    static func downloadFile(
        from url: URL,
        to destination: URL,
        expectedSize: Int64? = nil,
        maxBytes: Int64 = maxDMGDownloadBytes,
        progress: (@Sendable (Double) -> Void)? = nil
    ) async throws {
        let fm = FileManager.default
        try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)

        if fm.fileExists(atPath: destination.path) {
            try fm.removeItem(at: destination)
        }

        let effectiveMaxBytes: Int64
        if let expectedSize, expectedSize > 0 {
            guard expectedSize <= maxBytes else {
                throw UpdateError.downloadSizeLimitExceeded(limit: maxBytes)
            }
            effectiveMaxBytes = expectedSize
        } else {
            effectiveMaxBytes = maxBytes
        }

        let partialURL = destination.appendingPathExtension("part")
        var existingSize = fileSize(at: partialURL)
        if existingSize > effectiveMaxBytes {
            try? fm.removeItem(at: partialURL)
            existingSize = 0
        }

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 60 * 10
        config.waitsForConnectivity = true
        let delegate = DataDownloadDelegate(
            partialURL: partialURL,
            startingOffset: existingSize,
            maxAllowedBytes: effectiveMaxBytes,
            progress: progress
        )
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        var req = URLRequest(url: url)
        req.setValue("DeckUpdater/1.0 (macOS)", forHTTPHeaderField: "User-Agent")
        if existingSize > 0 {
            req.setValue("bytes=\(existingSize)-", forHTTPHeaderField: "Range")
        }

        do {
            _ = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<URL, Error>) in
                delegate.continuation = continuation
                let task = session.dataTask(with: req)
                task.resume()
            }
        } catch {
            if case UpdateError.downloadSizeLimitExceeded = error {
                try? fm.removeItem(at: partialURL)
            }
            throw error
        }

        if fm.fileExists(atPath: destination.path) {
            try fm.removeItem(at: destination)
        }
        try fm.moveItem(at: partialURL, to: destination)
    }

    static func waitForFile(at url: URL, timeout: TimeInterval) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if FileManager.default.fileExists(atPath: url.path) {
                return true
            }
            try? await Task.sleep(nanoseconds: 120_000_000)
        }
        return FileManager.default.fileExists(atPath: url.path)
    }

    static func fileSize(at url: URL) -> Int64 {
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        return (attrs?[.size] as? NSNumber)?.int64Value ?? 0
    }

    static func verifyDownloadedDMGIntegrity(
        dmgURL: URL,
        expectedSHA256: String,
        expectedSize: Int64?
    ) throws {
        if let expectedSize {
            let actualSize = fileSize(at: dmgURL)
            guard actualSize == expectedSize else {
                throw UpdateError.downloadedFileSizeMismatch(expected: expectedSize, got: actualSize)
            }
        }

        let actualSHA256 = try fileSHA256Hex(at: dmgURL)
        guard actualSHA256.caseInsensitiveCompare(expectedSHA256) == .orderedSame else {
            throw UpdateError.downloadedFileHashMismatch(expected: expectedSHA256, got: actualSHA256)
        }
    }

    static func fileSHA256Hex(at url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }

        var hasher = SHA256()
        while true {
            let chunk = try handle.read(upToCount: 1024 * 1024) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        let digest = hasher.finalize()
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    static func normalizedSHA256(from raw: String?) -> String? {
        guard var value = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else {
            return nil
        }

        if value.lowercased().hasPrefix("sha256:") {
            value = String(value.dropFirst("sha256:".count))
        }

        value = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard value.count == 64 else { return nil }
        guard value.unicodeScalars.allSatisfy({ CharacterSet(charactersIn: "0123456789abcdef").contains($0) }) else {
            return nil
        }
        return value
    }

    static func normalizedDMGAssetName(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let name = URL(fileURLWithPath: trimmed).lastPathComponent
        guard name.lowercased().hasSuffix(".dmg") else { return nil }
        guard !name.contains("/") && !name.contains(":") else { return nil }
        return name
    }

    final class DataDownloadDelegate: NSObject, @unchecked Sendable, URLSessionDataDelegate {
        let partialURL: URL
        let startingOffset: Int64
        let maxAllowedBytes: Int64
        let progress: (@Sendable (Double) -> Void)?

        var continuation: CheckedContinuation<URL, Error>?
        var response: URLResponse?

        private var fileHandle: FileHandle?
        private var expectedTotalBytes: Int64?
        private var baseOffset: Int64
        private var bytesWritten: Int64 = 0
        private var hasResumed = false

        init(
            partialURL: URL,
            startingOffset: Int64,
            maxAllowedBytes: Int64,
            progress: (@Sendable (Double) -> Void)?
        ) {
            self.partialURL = partialURL
            self.startingOffset = startingOffset
            self.maxAllowedBytes = maxAllowedBytes
            self.progress = progress
            self.baseOffset = startingOffset
        }

        func urlSession(
            _ session: URLSession,
            dataTask: URLSessionDataTask,
            didReceive response: URLResponse,
            completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
        ) {
            self.response = response
            guard let http = response as? HTTPURLResponse else {
                completionHandler(.cancel)
                finish(.failure(URLError(.badServerResponse)))
                return
            }

            let status = http.statusCode
            if !(200...299).contains(status) {
                if status == 416,
                   let total = Self.parseTotalBytes(from: http.value(forHTTPHeaderField: "Content-Range")),
                   total <= startingOffset,
                   FileManager.default.fileExists(atPath: partialURL.path) {
                    expectedTotalBytes = total
                    progress?(1.0)
                    completionHandler(.cancel)
                    finish(.success(partialURL))
                    return
                }

                completionHandler(.cancel)
                finish(.failure(UpdateError.httpError(status)))
                return
            }

            if status == 200 && startingOffset > 0 {
                baseOffset = 0
                try? FileManager.default.removeItem(at: partialURL)
            } else {
                baseOffset = startingOffset
            }

            if !FileManager.default.fileExists(atPath: partialURL.path) {
                FileManager.default.createFile(atPath: partialURL.path, contents: nil)
            }

            do {
                fileHandle = try FileHandle(forWritingTo: partialURL)
                if baseOffset > 0 {
                    try fileHandle?.seekToEnd()
                }
            } catch {
                completionHandler(.cancel)
                finish(.failure(error))
                return
            }

            expectedTotalBytes = Self.totalBytes(from: http, response: response, baseOffset: baseOffset)
            if let total = expectedTotalBytes, total > maxAllowedBytes {
                try? fileHandle?.close()
                fileHandle = nil
                completionHandler(.cancel)
                finish(.failure(UpdateError.downloadSizeLimitExceeded(limit: maxAllowedBytes)))
                return
            }
            if let total = expectedTotalBytes, total > 0, baseOffset > 0 {
                progress?(Double(baseOffset) / Double(total))
            }
            completionHandler(.allow)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            let nextTotal = baseOffset + bytesWritten + Int64(data.count)
            if nextTotal > maxAllowedBytes {
                try? fileHandle?.close()
                fileHandle = nil
                dataTask.cancel()
                finish(.failure(UpdateError.downloadSizeLimitExceeded(limit: maxAllowedBytes)))
                return
            }

            do {
                try fileHandle?.write(contentsOf: data)
            } catch {
                dataTask.cancel()
                finish(.failure(error))
                return
            }

            bytesWritten += Int64(data.count)
            if let total = expectedTotalBytes, total > 0 {
                let written = baseOffset + bytesWritten
                progress?(Double(written) / Double(total))
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            try? fileHandle?.close()
            fileHandle = nil

            if let error {
                finish(.failure(error))
            } else {
                finish(.success(partialURL))
            }
        }

        private func finish(_ result: Result<URL, Error>) {
            guard !hasResumed else { return }
            hasResumed = true
            switch result {
            case .success(let url):
                continuation?.resume(returning: url)
            case .failure(let error):
                continuation?.resume(throwing: error)
            }
        }

        private static func totalBytes(
            from http: HTTPURLResponse,
            response: URLResponse,
            baseOffset: Int64
        ) -> Int64? {
            if let total = parseTotalBytes(from: http.value(forHTTPHeaderField: "Content-Range")) {
                return total
            }
            let expected = response.expectedContentLength
            if expected > 0 {
                return baseOffset + Int64(expected)
            }
            return nil
        }

        private static func parseTotalBytes(from contentRange: String?) -> Int64? {
            guard let contentRange, !contentRange.isEmpty else { return nil }
            guard let slashIndex = contentRange.lastIndex(of: "/") else { return nil }
            let totalPart = contentRange[contentRange.index(after: slashIndex)...]
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return Int64(totalPart)
        }
    }
}
