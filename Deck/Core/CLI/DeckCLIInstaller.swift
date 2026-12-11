// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Automatically installs the bundled deckclip CLI binary on app launch.
// Creates a symlink in /usr/local/bin or ~/.local/bin as fallback.

import Foundation
import os.lock

nonisolated enum DeckCLIInstaller {

    enum ShellRCUpdateResult: Equatable {
        case alreadyPresent(URL)
        case appended(URL)
        case skipped
    }

    private static let binaryName = "deckclip"
    private static let primaryDir = "/usr/local/bin"
    private static let managedPathComment = "# Added by Deck.app"
    private static let zshDotDirStartMarker = "__DECK_ZDOTDIR_START__"
    private static let zshDotDirEndMarker = "__DECK_ZDOTDIR_END__"
    private static let maxCapturedStdoutBytes = 64 * 1024
    private static let zshResolutionTimeout: TimeInterval = 5.0
    private static let fallbackDir: String = {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return "\(home)/.local/bin"
    }()

    /// Call on app launch. Silent, idempotent, never blocks UI.
    static func installIfNeeded() {
        DispatchQueue.global(qos: .utility).async {
            performInstall()
        }
    }

    private static func performInstall() {
        guard let sourcePath = bundledBinaryPath() else {
            log.info("DeckCLIInstaller: no bundled deckclip binary — skipping")
            return
        }

        if tryCreateSymlink(source: sourcePath, dir: primaryDir) {
            log.info("DeckCLIInstaller: symlink at \(primaryDir)/\(binaryName)")
            return
        }

        if tryCreateSymlink(source: sourcePath, dir: fallbackDir) {
            ensurePathInShellRC(fallbackDir)
            log.info("DeckCLIInstaller: symlink at \(fallbackDir)/\(binaryName) (fallback)")
            return
        }

        log.error("DeckCLIInstaller: could not install symlink in either location")
    }

    /// Create (or update) a symlink at `dir/deckclip` → `source`.
    /// Returns true on success.
    private static func tryCreateSymlink(source: String, dir: String) -> Bool {
        let fm = FileManager.default
        let target = "\(dir)/\(binaryName)"

        if !fm.fileExists(atPath: dir) {
            do {
                try fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
            } catch {
                return false
            }
        }

        if let existing = try? fm.destinationOfSymbolicLink(atPath: target) {
            let resolvedExisting = (existing as NSString).resolvingSymlinksInPath
            let resolvedSource = (source as NSString).resolvingSymlinksInPath
            if resolvedExisting == resolvedSource {
                return true  // Already correct
            }
            try? fm.removeItem(atPath: target)
        } else if fm.fileExists(atPath: target) {
            // Exists but not a symlink (e.g. Homebrew binary) — don't overwrite
            log.info("DeckCLIInstaller: \(target) exists and is not a symlink — skipping")
            return true
        }

        do {
            try fm.createSymbolicLink(atPath: target, withDestinationPath: source)
            return true
        } catch {
            return false
        }
    }

    /// Add `dir` to PATH in shell RC files if not already present.
    @discardableResult
    static func ensurePathInShellRC(
        _ dir: String,
        homeDirectoryURL: URL = FileManager.default.homeDirectoryForCurrentUser,
        shellPath: String? = defaultLoginShellPath(),
        environment: [String: String]? = nil,
        fileManager: FileManager = .default
    ) -> ShellRCUpdateResult {
        guard let shellPath, isZshShell(shellPath) else {
            log.info("DeckCLIInstaller: default login shell is not zsh — skipping PATH update")
            return .skipped
        }

        guard let rcFiles = shellRCFileURLs(
            forZshShellPath: shellPath,
            homeDirectoryURL: homeDirectoryURL,
            environment: environment,
            fileManager: fileManager
        ) else {
            log.info("DeckCLIInstaller: could not resolve zsh startup files — skipping PATH update")
            return .skipped
        }

        let exportLine = managedPathExportLine(for: dir)

        for rcURL in rcFiles {
            if fileContainsManagedExportLine(at: rcURL, exportLine: exportLine) {
                log.info("DeckCLIInstaller: PATH already present in \(rcURL.path)")
                return .alreadyPresent(rcURL)
            }
        }

        for rcURL in rcFiles where pathExistsOrIsSymlink(at: rcURL, fileManager: fileManager) {
            if appendLine(exportLine, toExistingFileAt: rcURL) {
                log.info("DeckCLIInstaller: appended PATH export to \(rcURL.path)")
                return .appended(rcURL)
            }
        }

        log.info("DeckCLIInstaller: no existing writable zsh startup file available for PATH update")
        return .skipped
    }

    private static func managedPathExportLine(for dir: String) -> String {
        "export PATH=\"\(dir):$PATH\"  \(managedPathComment)"
    }

    private static func defaultLoginShellPath() -> String? {
        var pwd = passwd()
        var pwdPointer: UnsafeMutablePointer<passwd>?
        let suggestedBufferSize = sysconf(_SC_GETPW_R_SIZE_MAX)
        let bufferSize = max(Int(suggestedBufferSize > 0 ? suggestedBufferSize : 4096), 1024)
        let buffer = UnsafeMutablePointer<CChar>.allocate(capacity: bufferSize)
        defer { buffer.deallocate() }

        let status = getpwuid_r(getuid(), &pwd, buffer, bufferSize, &pwdPointer)
        guard status == 0, pwdPointer != nil, let shellPointer = pwd.pw_shell else {
            log.error("DeckCLIInstaller: could not determine default login shell")
            return nil
        }

        let shellPath = String(cString: shellPointer)
        guard !shellPath.isEmpty else {
            log.error("DeckCLIInstaller: default login shell path is empty")
            return nil
        }

        return shellPath
    }

    private static func isZshShell(_ shellPath: String) -> Bool {
        URL(fileURLWithPath: shellPath).lastPathComponent == "zsh"
    }

    private static func shellRCFileURLs(
        forZshShellPath shellPath: String,
        homeDirectoryURL: URL,
        environment: [String: String]?,
        fileManager: FileManager
    ) -> [URL]? {
        guard let zdotdirURL = resolveZshDotDirectory(
            shellPath: shellPath,
            homeDirectoryURL: homeDirectoryURL,
            environment: environment,
            fileManager: fileManager
        ) else {
            return nil
        }

        return [
            zdotdirURL.appendingPathComponent(".zshrc", isDirectory: false),
            zdotdirURL.appendingPathComponent(".zprofile", isDirectory: false),
        ]
    }

    private static func resolveZshDotDirectory(
        shellPath: String,
        homeDirectoryURL: URL,
        environment: [String: String]?,
        fileManager: FileManager
    ) -> URL? {
        guard fileManager.isExecutableFile(atPath: shellPath) else {
            log.error("DeckCLIInstaller: zsh shell is not executable at \(shellPath)")
            return nil
        }

        let process = Process()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.executableURL = URL(fileURLWithPath: shellPath, isDirectory: false)
        process.arguments = [
            "-c",
            "builtin printf '%s%s%s' '\(zshDotDirStartMarker)' \"${ZDOTDIR:-$HOME}\" '\(zshDotDirEndMarker)'",
        ]
        process.currentDirectoryURL = homeDirectoryURL

        var processEnvironment = environment ?? ProcessInfo.processInfo.environment
        processEnvironment["HOME"] = homeDirectoryURL.path
        processEnvironment["SHELL"] = shellPath
        process.environment = processEnvironment
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        do {
            try process.run()
        } catch {
            log.error("DeckCLIInstaller: failed to launch zsh for ZDOTDIR resolution: \(error.localizedDescription)")
            return nil
        }

        // Drain stdout and stderr concurrently before waiting for exit so verbose shell startup
        // scripts cannot fill the 64 KB pipe buffer and deadlock the child process.
        // Keep only the trailing bytes of stdout (where the markers are emitted) and discard
        // stderr bytes so shell startup output is never logged into diagnostics.
        let ioState = OSAllocatedUnfairLock(initialState: (stdoutTail: Data(), stdoutBytes: 0, stderrBytes: 0))
        let drainGroup = DispatchGroup()
        let stdoutHandle = stdoutPipe.fileHandleForReading
        let stderrHandle = stderrPipe.fileHandleForReading

        drainGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            defer {
                try? stdoutHandle.close()
                drainGroup.leave()
            }
            var tail = Data()
            var totalBytes = 0
            while let chunk = try? stdoutHandle.read(upToCount: 8192), !chunk.isEmpty {
                totalBytes += chunk.count
                if chunk.count >= maxCapturedStdoutBytes {
                    tail = Data(chunk.suffix(maxCapturedStdoutBytes))
                } else {
                    tail.append(chunk)
                    if tail.count > maxCapturedStdoutBytes {
                        tail.removeFirst(tail.count - maxCapturedStdoutBytes)
                    }
                }
            }
            let finalTail = tail
            let finalBytes = totalBytes
            ioState.withLock {
                $0.stdoutTail = finalTail
                $0.stdoutBytes = finalBytes
            }
        }

        drainGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            defer {
                try? stderrHandle.close()
                drainGroup.leave()
            }
            var totalBytes = 0
            while let chunk = try? stderrHandle.read(upToCount: 8192), !chunk.isEmpty {
                totalBytes += chunk.count
            }
            let finalBytes = totalBytes
            ioState.withLock {
                $0.stderrBytes = finalBytes
            }
        }

        let exitSemaphore = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .utility).async {
            process.waitUntilExit()
            exitSemaphore.signal()
        }

        if exitSemaphore.wait(timeout: .now() + zshResolutionTimeout) == .timedOut {
            process.terminate()
            _ = exitSemaphore.wait(timeout: .now() + 1.0)
            log.error("DeckCLIInstaller: timed out resolving ZDOTDIR after \(Int(zshResolutionTimeout))s")
            return nil
        }

        _ = drainGroup.wait(timeout: .now() + 2.0)
        let captured = ioState.withLock { $0 }
        let stdout = String(decoding: captured.stdoutTail, as: UTF8.self)

        guard process.terminationStatus == 0 else {
            log.error("DeckCLIInstaller: zsh exited with status \(process.terminationStatus) while resolving ZDOTDIR (stdoutBytes=\(captured.stdoutBytes), stderrBytes=\(captured.stderrBytes))")
            return nil
        }

        guard
            let startRange = stdout.range(of: zshDotDirStartMarker),
            let endRange = stdout.range(
                of: zshDotDirEndMarker,
                range: startRange.upperBound..<stdout.endIndex
            )
        else {
            log.error("DeckCLIInstaller: could not parse ZDOTDIR markers from zsh output (stdoutBytes=\(captured.stdoutBytes), stderrBytes=\(captured.stderrBytes))")
            return nil
        }

        let rawPath = String(stdout[startRange.upperBound..<endRange.lowerBound])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawPath.isEmpty else {
            log.error("DeckCLIInstaller: resolved ZDOTDIR is empty")
            return nil
        }

        let expandedPath = (rawPath as NSString).expandingTildeInPath
        if expandedPath.hasPrefix("/") {
            return URL(fileURLWithPath: expandedPath, isDirectory: true).standardizedFileURL
        }

        return URL(fileURLWithPath: expandedPath, relativeTo: homeDirectoryURL).standardizedFileURL
    }

    private static func fileContainsManagedExportLine(at url: URL, exportLine: String) -> Bool {
        guard let data = try? Data(contentsOf: url) else {
            return false
        }

        // The rest of the file may have any encoding.
        return String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline).contains { line in
            String(line) == exportLine
        }
    }

    private static func pathExistsOrIsSymlink(at url: URL, fileManager: FileManager) -> Bool {
        if fileManager.fileExists(atPath: url.path) {
            return true
        }
        return (try? fileManager.destinationOfSymbolicLink(atPath: url.path)) != nil
    }

    /// Opened for appending only, so nothing that is in the file can be lost.
    private static func appendLine(_ exportLine: String, toExistingFileAt url: URL) -> Bool {
        guard let existingData = try? Data(contentsOf: url) else {
            return false
        }
        let descriptor = open(url.path, O_WRONLY | O_APPEND)
        guard descriptor >= 0 else {
            return false
        }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)

        let needsLeadingNewline = !existingData.isEmpty && existingData.last != 0x0A
        let line = needsLeadingNewline ? "\n\(exportLine)\n" : "\(exportLine)\n"
        do {
            try handle.write(contentsOf: Data(line.utf8))
            try handle.close()
            return true
        } catch {
            return false
        }
    }

    private static func bundledBinaryPath() -> String? {
        if let p = Bundle.main.path(forResource: binaryName, ofType: nil) {
            return p
        }
        let macosPath = Bundle.main.bundlePath + "/Contents/MacOS/\(binaryName)"
        if FileManager.default.fileExists(atPath: macosPath) {
            return macosPath
        }
        return nil
    }
}
