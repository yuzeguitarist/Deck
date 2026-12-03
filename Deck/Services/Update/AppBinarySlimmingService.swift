// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Detect and slim redundant architectures in app binaries.

import Foundation

actor AppBinarySlimmingService {
    static let shared = AppBinarySlimmingService()

    struct Report: Sendable {
        let appPath: String
        let keepArch: String
        let scannedFileCount: Int
        let candidateFileCount: Int
        let potentialFreedBytes: Int64
        let slimmedFileCount: Int
        let freedBytes: Int64
        let attemptedCleanup: Bool
        let requiredAdmin: Bool
        let warnings: [String]

        static let empty = Report(
            appPath: "",
            keepArch: Self.currentArch(),
            scannedFileCount: 0,
            candidateFileCount: 0,
            potentialFreedBytes: 0,
            slimmedFileCount: 0,
            freedBytes: 0,
            attemptedCleanup: false,
            requiredAdmin: false,
            warnings: []
        )

        private static func currentArch() -> String {
            #if arch(arm64)
            return "arm64"
            #elseif arch(x86_64)
            return "x86_64"
            #else
            return "unknown"
            #endif
        }
    }

    private struct Candidate: Sendable, Hashable {
        let path: String
        let removableBytes: Int64
    }

    private struct ScanState: Sendable {
        let appPath: String
        let keepArch: String
        let scannedFileCount: Int
        let candidates: [Candidate]

        var potentialFreedBytes: Int64 {
            candidates.reduce(0) { $0 + $1.removableBytes }
        }
    }

    private struct ProcessResult: Sendable {
        let exitCode: Int32
        let stdout: String
        let stderr: String
    }

    private init() {}

    /// Launch path: scan + automatic cleanup (may ask for admin privileges when needed).
    func cleanupAtLaunch() async -> Report {
        cleanupCurrentApp()
    }

    /// Maintenance path: scan + cleanup (ask admin password when needed).
    func cleanupDuringMaintenance() async -> Report {
        cleanupCurrentApp()
    }

    private func cleanupCurrentApp() -> Report {
        let before = scanCurrentApp()
        let requiresAdmin = !FileManager.default.isWritableFile(atPath: before.appPath)

        guard !before.candidates.isEmpty else {
            return Report(
                appPath: before.appPath,
                keepArch: before.keepArch,
                scannedFileCount: before.scannedFileCount,
                candidateFileCount: 0,
                potentialFreedBytes: 0,
                slimmedFileCount: 0,
                freedBytes: 0,
                attemptedCleanup: false,
                requiredAdmin: requiresAdmin,
                warnings: []
            )
        }

        var warnings: [String] = []
        do {
            try runSlimScript(scan: before, requiresAdmin: requiresAdmin)
        } catch {
            warnings.append(String(
                format: NSLocalizedString("清理多余二进制架构失败：%@", comment: "Binary slimming failed"),
                error.localizedDescription
            ))
        }

        let after = scanCurrentApp()
        let beforeMap = Dictionary(uniqueKeysWithValues: before.candidates.map { ($0.path, $0.removableBytes) })
        let afterPaths = Set(after.candidates.map(\.path))
        let slimmedPaths = before.candidates.map(\.path).filter { !afterPaths.contains($0) }
        let slimmedCount = slimmedPaths.count
        let freedBytes = slimmedPaths.reduce(Int64(0)) { partial, path in
            partial + (beforeMap[path] ?? 0)
        }

        return Report(
            appPath: before.appPath,
            keepArch: before.keepArch,
            scannedFileCount: before.scannedFileCount,
            candidateFileCount: before.candidates.count,
            potentialFreedBytes: before.potentialFreedBytes,
            slimmedFileCount: slimmedCount,
            freedBytes: freedBytes,
            attemptedCleanup: true,
            requiredAdmin: requiresAdmin,
            warnings: warnings
        )
    }

    // MARK: - Scan

    private func scanCurrentApp() -> ScanState {
        let appURL = Bundle.main.bundleURL.resolvingSymlinksInPath()
        let keepArch = Self.currentArch()

        guard keepArch == "arm64" || keepArch == "x86_64" else {
            return ScanState(
                appPath: appURL.path,
                keepArch: keepArch,
                scannedFileCount: 0,
                candidates: []
            )
        }

        let files = Self.enumerateCandidateFiles(appURL: appURL)
        var candidates: [Candidate] = []
        candidates.reserveCapacity(8)

        var scanned = 0
        for fileURL in files {
            guard let detailed = try? runProcess("/usr/bin/lipo", ["-detailed_info", fileURL.path]),
                  detailed.exitCode == 0 else {
                continue
            }

            let archSizes = Self.parseArchSizes(from: detailed.stdout)
            guard archSizes.count > 1, archSizes[keepArch] != nil else { continue }

            scanned += 1
            let removable = archSizes
                .filter { $0.key != keepArch }
                .map(\.value)
                .reduce(0, +)
            guard removable > 0 else { continue }

            candidates.append(Candidate(path: fileURL.path, removableBytes: removable))
        }

        return ScanState(
            appPath: appURL.path,
            keepArch: keepArch,
            scannedFileCount: scanned,
            candidates: candidates.sorted { $0.removableBytes > $1.removableBytes }
        )
    }

    private static func enumerateCandidateFiles(appURL: URL) -> [URL] {
        let fm = FileManager.default
        let subdirs = ["Contents/MacOS", "Contents/Frameworks", "Contents/PlugIns", "Contents/XPCServices"]

        var result: [URL] = []
        result.reserveCapacity(32)

        for relative in subdirs {
            let root = appURL.appendingPathComponent(relative, isDirectory: true)
            guard fm.fileExists(atPath: root.path) else { continue }

            if let enumerator = fm.enumerator(
                at: root,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles]
            ) {
                for case let fileURL as URL in enumerator {
                    let isFile = (try? fileURL.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) ?? false
                    if isFile {
                        result.append(fileURL)
                    }
                }
            }
        }

        return result
    }

    private static func parseArchSizes(from detailedInfo: String) -> [String: Int64] {
        var currentArch: String?
        var sizes: [String: Int64] = [:]

        for rawLine in detailedInfo.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.hasPrefix("architecture ") {
                currentArch = String(line.dropFirst("architecture ".count))
                continue
            }
            guard let arch = currentArch, line.hasPrefix("size ") else { continue }
            let parts = line.split(separator: " ")
            guard parts.count >= 2, let bytes = Int64(parts[1]) else { continue }
            sizes[arch] = bytes
        }

        return sizes
    }

    // MARK: - Cleanup

    private func runSlimScript(scan: ScanState, requiresAdmin: Bool) throws {
        let workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DeckBinarySlim-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)

        let scriptURL = workDir.appendingPathComponent("slim.sh", isDirectory: false)
        let script = Self.buildScript(
            keepArch: scan.keepArch,
            targetPaths: scan.candidates.map(\.path)
        )
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scriptURL.path)

        defer {
            try? FileManager.default.removeItem(at: workDir)
        }

        let args = [scriptURL.path]
        let result: ProcessResult
        if requiresAdmin {
            let quotedCommand = (["/bin/bash"] + args)
                .map(Self.shellSingleQuote)
                .joined(separator: " ")
            let appleScript = #"do shell script "\#(Self.escapeForAppleScript(quotedCommand))" with administrator privileges"#
            result = try runProcess("/usr/bin/osascript", ["-e", appleScript])
        } else {
            result = try runProcess("/bin/bash", args)
        }

        guard result.exitCode == 0 else {
            let errorText = result.stderr.isEmpty ? result.stdout : result.stderr
            throw NSError(
                domain: "AppBinarySlimmingService",
                code: Int(result.exitCode),
                userInfo: [NSLocalizedDescriptionKey: errorText.trimmingCharacters(in: .whitespacesAndNewlines)]
            )
        }
    }

    private static func buildScript(keepArch: String, targetPaths: [String]) -> String {
        let quotedTargets = targetPaths.map(Self.shellSingleQuote).joined(separator: " ")
        return """
        #!/bin/bash
        set -euo pipefail

        KEEP_ARCH=\(Self.shellSingleQuote(keepArch))
        TARGETS=(\(quotedTargets))

        for target in "${TARGETS[@]}"; do
          if [[ ! -f "$target" ]]; then
            continue
          fi

          mode="$(/usr/bin/stat -f '%Lp' "$target" 2>/dev/null || true)"
          owner="$(/usr/bin/stat -f '%u:%g' "$target" 2>/dev/null || true)"
          tmp="${target}.deck-thin.$(/usr/bin/uuidgen)"

          /usr/bin/lipo "$target" -thin "$KEEP_ARCH" -output "$tmp"
          if [[ -n "$mode" ]]; then /bin/chmod "$mode" "$tmp" || true; fi
          if [[ -n "$owner" ]]; then /usr/sbin/chown "$owner" "$tmp" || true; fi

          /bin/mv -f "$tmp" "$target"
        done
        """
    }

    // MARK: - Process Helpers

    private func runProcess(_ launchPath: String, _ args: [String]) throws -> ProcessResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: launchPath)
        process.arguments = args

        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe

        try process.run()
        process.waitUntilExit()

        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        let stdout = String(data: outData, encoding: .utf8) ?? ""
        let stderr = String(data: errData, encoding: .utf8) ?? ""

        return ProcessResult(exitCode: process.terminationStatus, stdout: stdout, stderr: stderr)
    }

    private static func currentArch() -> String {
        #if arch(arm64)
        return "arm64"
        #elseif arch(x86_64)
        return "x86_64"
        #else
        return "unknown"
        #endif
    }

    private static func shellSingleQuote(_ raw: String) -> String {
        "'" + raw.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private static func escapeForAppleScript(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }
}
