// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import CryptoKit

private nonisolated final class LANProcessCaptureBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value = Data()
    private var truncated = false

    func store(_ newValue: Data, truncated: Bool = false) {
        lock.lock()
        value = newValue
        self.truncated = truncated
        lock.unlock()
    }

    func load() -> (data: Data, truncated: Bool) {
        lock.lock()
        defer { lock.unlock() }
        return (value, truncated)
    }
}

/// File/folder packaging helpers for LAN transfer.
///
/// We intentionally rely on `/usr/bin/ditto` because it:
/// - Supports directories/app bundles/packages reliably on macOS.
/// - Preserves resource forks / extended attributes when asked.
/// - Is available on every macOS install.
nonisolated enum LANFileArchiver {
    nonisolated static let extractionStagingPrefix = ".lan-extracting-"

    private struct ExtractionDestinationState {
        let existed: Bool
        let wasEmptyDirectory: Bool
    }

    // MARK: - Sanitization

    nonisolated static func safeTransferComponent(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))

        var scalars: [UnicodeScalar] = []
        scalars.reserveCapacity(trimmed.unicodeScalars.count)
        for scalar in trimmed.unicodeScalars {
            scalars.append(allowed.contains(scalar) ? scalar : "_")
        }

        var sanitized = String(String.UnicodeScalarView(scalars))
        sanitized = sanitized.trimmingCharacters(in: CharacterSet(charactersIn: "._-"))

        if sanitized.isEmpty { sanitized = "transfer" }
        if sanitized.count > 64 { sanitized = String(sanitized.prefix(64)) }

        if sanitized != trimmed {
            let digest = SHA256.hash(data: Data(trimmed.utf8))
            let hex = digest.map { String(format: "%02x", $0) }.joined()
            sanitized += "-" + hex.prefix(8)
        }
        return sanitized
    }

    nonisolated static func safeFileName(_ raw: String, defaultName: String = "payload.bin") -> String {
        let fallbackRaw = defaultName.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallback = (fallbackRaw.isEmpty || fallbackRaw == "." || fallbackRaw == "..") ? "payload.bin" : fallbackRaw

        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return fallback }

        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_. "))
        var scalars: [UnicodeScalar] = []
        scalars.reserveCapacity(trimmed.unicodeScalars.count)
        for scalar in trimmed.unicodeScalars {
            scalars.append(allowed.contains(scalar) ? scalar : "_")
        }

        var sanitized = String(String.UnicodeScalarView(scalars))
        sanitized = sanitized.replacingOccurrences(of: "..", with: "_")
        sanitized = sanitized.trimmingCharacters(in: CharacterSet(charactersIn: "/\\"))
        if sanitized.isEmpty || sanitized == "." { return fallback }
        if sanitized.count > 128 { sanitized = String(sanitized.prefix(128)) }
        return sanitized
    }

    nonisolated private static func isSubpath(_ url: URL, of base: URL) -> Bool {
        let basePath = base.standardizedFileURL.path
        let targetPath = url.standardizedFileURL.path
        if targetPath == basePath { return true }
        let prefix = basePath.hasSuffix("/") ? basePath : basePath + "/"
        return targetPath.hasPrefix(prefix)
    }

    @discardableResult
    nonisolated private static func validateArchiveEntries(at archiveURL: URL) throws -> [LANArchivePolicy.Entry] {
        guard FileManager.default.fileExists(atPath: "/usr/bin/zipinfo") else {
            throw NSError(
                domain: "LANFileArchiver",
                code: -21,
                userInfo: [NSLocalizedDescriptionKey: "Failed to inspect archive entries: /usr/bin/zipinfo unavailable"]
            )
        }
        let captured = try runProcessAndCaptureStdout(
            executablePath: "/usr/bin/zipinfo",
            arguments: ["-l", archiveURL.path],
            maxCaptureBytes: LANArchivePolicy.maxZipInfoCaptureBytes
        )
        return try LANArchivePolicy.parseZipInfoLongListing(
            captured.stdout,
            wasTruncated: captured.stdoutTruncated
        )
    }

    nonisolated private static func validateExtractedTree(at destinationDirectory: URL) throws {
        let baseReal = destinationDirectory.resolvingSymlinksInPath().standardizedFileURL
        let fm = FileManager.default
        var queue: [URL] = [baseReal]
        var visitedCount = 0

        // Fail-closed recursive walk: normalize unreadable directories (e.g. mode 0000) so no subtree
        // can be hidden from inspection, reject every symlink, and verify canonical realpaths stay inside baseReal.
        while !queue.isEmpty {
            let currentDir = queue.removeFirst()
            var dirStat = stat()
            guard Darwin.lstat(currentDir.path, &dirStat) == 0 else {
                throw NSError(
                    domain: "LANFileArchiver",
                    code: -24,
                    userInfo: [NSLocalizedDescriptionKey: "Unable to inspect extracted directory"]
                )
            }
            guard (dirStat.st_mode & S_IFMT) == S_IFDIR else {
                throw NSError(
                    domain: "LANFileArchiver",
                    code: -25,
                    userInfo: [NSLocalizedDescriptionKey: "Unexpected non-directory encountered during archive inspection"]
                )
            }
            // Ensure owner read+execute+write so unreadable extracted directories cannot bypass inspection or cleanup.
            let desiredDirMode = (dirStat.st_mode & 0o7777) | 0o700
            if (dirStat.st_mode & 0o700) != 0o700 {
                guard Darwin.chmod(currentDir.path, desiredDirMode) == 0 else {
                    throw NSError(
                        domain: "LANFileArchiver",
                        code: -24,
                        userInfo: [NSLocalizedDescriptionKey: "Unable to normalize extracted directory permissions"]
                    )
                }
            }

            let children = try fm.contentsOfDirectory(
                at: currentDir,
                includingPropertiesForKeys: nil,
                options: []
            )
            for child in children {
                visitedCount += 1
                guard visitedCount <= LANArchivePolicy.maxEntryCount else {
                    throw LANArchivePolicy.ValidationError.tooManyEntries(visitedCount)
                }

                var entryStat = stat()
                guard Darwin.lstat(child.path, &entryStat) == 0 else {
                    throw NSError(
                        domain: "LANFileArchiver",
                        code: -24,
                        userInfo: [NSLocalizedDescriptionKey: "Unable to inspect extracted entry"]
                    )
                }
                let kind = entryStat.st_mode & S_IFMT
                if kind == S_IFLNK {
                    throw NSError(
                        domain: "LANFileArchiver",
                        code: -25,
                        userInfo: [NSLocalizedDescriptionKey: "Symbolic links are not permitted in LAN archives"]
                    )
                }
                guard kind == S_IFREG || kind == S_IFDIR else {
                    throw NSError(
                        domain: "LANFileArchiver",
                        code: -25,
                        userInfo: [NSLocalizedDescriptionKey: "Unsupported file type in extracted archive"]
                    )
                }

                let canonical = child.resolvingSymlinksInPath().standardizedFileURL
                guard isSubpath(canonical, of: baseReal) else {
                    throw NSError(
                        domain: "LANFileArchiver",
                        code: -24,
                        userInfo: [NSLocalizedDescriptionKey: "Extracted file escaped destination directory"]
                    )
                }
                if kind == S_IFDIR {
                    queue.append(canonical)
                }
            }
        }
    }

    nonisolated private static var baseTempDirectory: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("deck-lan-transfer", isDirectory: true)
    }

    nonisolated private static func ensureBaseTempDirectory() throws {
        let dir = baseTempDirectory
        if !FileManager.default.fileExists(atPath: dir.path) {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }

    // MARK: - Public API

    /// Creates a zip archive containing the provided file/folder paths.
    /// Returns the URL to the zip file.
    nonisolated static func createArchive(fromPaths paths: [String], transferId: String) throws -> URL {
        try ensureBaseTempDirectory()

        // Append a unique local UUID so concurrent or attacker-chosen transferIds never collide (N24).
        let uniqueFolder = "\(safeTransferComponent(transferId))-\(UUID().uuidString)"
        let workDir = baseTempDirectory.appendingPathComponent(uniqueFolder, isDirectory: true)
        let payloadDir = workDir.appendingPathComponent("payload", isDirectory: true)

        try FileManager.default.createDirectory(at: payloadDir, withIntermediateDirectories: true)

        // Stage files into a single folder so we can archive multiple items.
        for rawPath in paths {
            let srcURL = URL(fileURLWithPath: rawPath)
            let dstURL = uniqueDestination(for: srcURL, in: payloadDir)
            try copyItem(at: srcURL, to: dstURL)
        }

        let zipURL = workDir.appendingPathComponent("payload.zip")

        // `ditto -c -k` creates zip. `--sequesterRsrc` keeps resource forks separate.
        // We intentionally DO NOT use `--keepParent` so the zip root contains the items directly.
        try runDitto(arguments: ["-c", "-k", "--sequesterRsrc", payloadDir.path, zipURL.path])

        return zipURL
    }

    /// Extract a zip archive into destination directory.
    nonisolated static func extractArchive(at archiveURL: URL, to destinationDirectory: URL) throws {
        let fm = FileManager.default
        let destination = destinationDirectory.standardizedFileURL
        let parent = destination.deletingLastPathComponent()
        let destinationState = try inspectExtractionDestination(destination)
        var stagingDirectory: URL?

        do {
            try validateArchiveEntries(at: archiveURL)
            try fm.createDirectory(at: parent, withIntermediateDirectories: true)

            let staging = uniqueExtractionStagingDirectory(in: parent, destinationName: destination.lastPathComponent)
            stagingDirectory = staging
            try fm.createDirectory(at: staging, withIntermediateDirectories: true)

            try runDitto(arguments: ["-x", "-k", archiveURL.path, staging.path])
            try validateExtractedTree(at: staging)
            try promoteExtractedStaging(staging, to: destination)
        } catch {
            if let stagingDirectory {
                removeItemReportingFailure(stagingDirectory, context: "staging extraction after failed archive receive")
            }
            cleanupDestinationAfterFailedExtraction(destination, state: destinationState)
            throw error
        }
    }

    /// Writes bytes to a temp file inside a unique per-transfer working directory (N24).
    nonisolated static func writeTempFile(_ data: Data, transferId: String, fileName: String = "payload.bin") throws -> URL {
        try ensureBaseTempDirectory()

        let uniqueFolder = "\(safeTransferComponent(transferId))-\(UUID().uuidString)"
        let workDir = baseTempDirectory.appendingPathComponent(uniqueFolder, isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)

        let fileURL = workDir.appendingPathComponent(safeFileName(fileName, defaultName: "payload.bin"))
        try data.write(to: fileURL, options: [.atomic])
        return fileURL
    }

    /// Moves MCSession's received temp file to a unique temp folder we control (N24).
    ///
    /// MCSession may remove `localURL` after the delegate callback returns, so we must claim it.
    nonisolated static func claimReceivedResource(at localURL: URL, transferId: String) throws -> URL {
        try ensureBaseTempDirectory()

        let safeTransferId = safeTransferComponent(transferId)
        let workDir = baseTempDirectory.appendingPathComponent("received-\(safeTransferId)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)

        let destURL = workDir.appendingPathComponent(safeFileName(localURL.lastPathComponent, defaultName: "payload.bin"))
        try FileManager.default.moveItem(at: localURL, to: destURL)
        return destURL
    }

    /// Best-effort cleanup. If the artifact is in our temp base directory, we delete the whole per-transfer folder.
    nonisolated static func cleanupTempArtifact(at artifactURL: URL) throws {
        let base = baseTempDirectory.standardizedFileURL
        let artifact = artifactURL.standardizedFileURL
        let dir = artifact.deletingLastPathComponent().standardizedFileURL

        if isSubpath(dir, of: base), dir.path != base.path {
            try? FileManager.default.removeItem(at: dir)
            return
        }
        if isSubpath(artifact, of: base) {
            try? FileManager.default.removeItem(at: artifact)
            return
        }
        try? FileManager.default.removeItem(at: artifactURL)
    }

    nonisolated static func cleanupFailedReceiveDirectory(at directoryURL: URL, context: String) {
        removeItemReportingFailure(directoryURL, context: context)
    }

    // MARK: - Internals

    nonisolated private static func uniqueDestination(for srcURL: URL, in directory: URL) -> URL {
        let fm = FileManager.default
        let baseName = srcURL.lastPathComponent

        var candidate = directory.appendingPathComponent(baseName)
        if !fm.fileExists(atPath: candidate.path) {
            return candidate
        }

        let ext = srcURL.pathExtension
        let stem = (ext.isEmpty ? baseName : String(baseName.dropLast(ext.count + 1)))

        var i = 2
        while true {
            let name = ext.isEmpty ? "\(stem)-\(i)" : "\(stem)-\(i).\(ext)"
            candidate = directory.appendingPathComponent(name)
            if !fm.fileExists(atPath: candidate.path) {
                return candidate
            }
            i += 1
        }
    }

    nonisolated private static func copyItem(at source: URL, to destination: URL) throws {
        // `ditto` copies both files and directories recursively.
        try runDitto(arguments: [source.path, destination.path])
    }

    nonisolated private static func inspectExtractionDestination(_ destination: URL) throws -> ExtractionDestinationState {
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        let existed = fm.fileExists(atPath: destination.path, isDirectory: &isDirectory)
        guard existed, isDirectory.boolValue else {
            return ExtractionDestinationState(existed: existed, wasEmptyDirectory: false)
        }

        let contents = try fm.contentsOfDirectory(
            at: destination,
            includingPropertiesForKeys: nil,
            options: []
        )
        return ExtractionDestinationState(existed: true, wasEmptyDirectory: contents.isEmpty)
    }

    nonisolated private static func uniqueExtractionStagingDirectory(in parent: URL, destinationName: String) -> URL {
        parent.appendingPathComponent(
            "\(extractionStagingPrefix)\(safeTransferComponent(destinationName))-\(UUID().uuidString)",
            isDirectory: true
        )
    }

    nonisolated private static func promoteExtractedStaging(_ staging: URL, to destination: URL) throws {
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        if fm.fileExists(atPath: destination.path, isDirectory: &isDirectory) {
            guard isDirectory.boolValue else {
                throw NSError(
                    domain: "LANFileArchiver",
                    code: -28,
                    userInfo: [NSLocalizedDescriptionKey: "Archive extraction destination is not a directory"]
                )
            }

            let contents = try fm.contentsOfDirectory(
                at: destination,
                includingPropertiesForKeys: nil,
                options: []
            )
            guard contents.isEmpty else {
                throw NSError(
                    domain: "LANFileArchiver",
                    code: -29,
                    userInfo: [NSLocalizedDescriptionKey: "Archive extraction destination is not empty"]
                )
            }
            try fm.removeItem(at: destination)
        }

        try fm.moveItem(at: staging, to: destination)
    }

    nonisolated private static func cleanupDestinationAfterFailedExtraction(
        _ destination: URL,
        state: ExtractionDestinationState
    ) {
        guard !state.existed || state.wasEmptyDirectory else { return }
        removeItemReportingFailure(destination, context: "failed archive receive destination")
    }

    nonisolated private static func removeItemReportingFailure(_ url: URL, context: String) {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        do {
            try FileManager.default.removeItem(at: url)
        } catch {
            Task { @MainActor in
                await log.warn("LANFileArchiver: failed to remove \(context) at \(url.path): \(error.localizedDescription)")
            }
        }
    }

    nonisolated private static func runDitto(arguments: [String]) throws {
        // Drain both stdout and stderr concurrently before waitUntilExit() to prevent pipe deadlock (N27).
        _ = try runProcessAndCaptureStdout(
            executablePath: "/usr/bin/ditto",
            arguments: arguments,
            maxCaptureBytes: 512 * 1024
        )
    }

    nonisolated private static func runProcessAndCaptureStdout(
        executablePath: String,
        arguments: [String],
        maxCaptureBytes: Int = 8 * 1024 * 1024
    ) throws -> (stdout: String, stdoutTruncated: Bool) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = arguments

        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr

        let stdoutHandle = stdout.fileHandleForReading
        let stderrHandle = stderr.fileHandleForReading
        let outData = LANProcessCaptureBox()
        let errData = LANProcessCaptureBox()
        let group = DispatchGroup()

        group.enter()
        DispatchQueue.global(qos: .utility).async {
            var local = Data()
            var didTruncate = false
            while true {
                let chunk = stdoutHandle.availableData
                if chunk.isEmpty { break }
                if local.count < maxCaptureBytes {
                    let remaining = maxCaptureBytes - local.count
                    if chunk.count > remaining {
                        local.append(chunk.prefix(remaining))
                        didTruncate = true
                    } else {
                        local.append(chunk)
                    }
                } else {
                    didTruncate = true
                }
                // Drain to EOF even after reaching the capture cap.
            }
            outData.store(local, truncated: didTruncate)
            group.leave()
        }

        group.enter()
        DispatchQueue.global(qos: .utility).async {
            var local = Data()
            var didTruncate = false
            while true {
                let chunk = stderrHandle.availableData
                if chunk.isEmpty { break }
                if local.count < maxCaptureBytes {
                    let remaining = maxCaptureBytes - local.count
                    if chunk.count > remaining {
                        local.append(chunk.prefix(remaining))
                        didTruncate = true
                    } else {
                        local.append(chunk)
                    }
                } else {
                    didTruncate = true
                }
                // Drain to EOF even after reaching the capture cap.
            }
            errData.store(local, truncated: didTruncate)
            group.leave()
        }

        do {
            try process.run()
        } catch {
            try? stdout.fileHandleForWriting.close()
            try? stderr.fileHandleForWriting.close()
            group.wait()
            try? stdoutHandle.close()
            try? stderrHandle.close()
            throw error
        }

        try? stdout.fileHandleForWriting.close()
        try? stderr.fileHandleForWriting.close()
        process.waitUntilExit()
        group.wait()
        try? stdoutHandle.close()
        try? stderrHandle.close()

        if process.terminationStatus != 0 {
            let errString = String(data: errData.load().data, encoding: .utf8) ?? "Unknown error"
            throw NSError(
                domain: "LANFileArchiver",
                code: Int(process.terminationStatus),
                userInfo: [NSLocalizedDescriptionKey: "\(executablePath) failed (\(process.terminationStatus)): \(errString)"]
            )
        }
        let loaded = outData.load()
        return (String(data: loaded.data, encoding: .utf8) ?? "", loaded.truncated)
    }
}
