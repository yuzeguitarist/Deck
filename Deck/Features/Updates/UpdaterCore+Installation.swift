// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

extension UpdaterCore {
    // MARK: DMG

    struct MountedDMG {
        let mountPoint: URL
        let devEntry: String
    }

    static func mountDMG(dmgURL: URL) throws -> MountedDMG {
        let result = try runProcess(
            "/usr/bin/hdiutil",
            [
                "attach",
                "-nobrowse",
                "-readonly",
                "-noautoopen",
                "-plist",
                dmgURL.path
            ]
        )

        guard result.exitCode == 0 else {
            throw UpdateError.processFailed("hdiutil attach", result)
        }

        guard let data = result.stdoutData else {
            throw UpdateError.invalidHdiutilOutput
        }

        let plist = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        guard let dict = plist as? [String: Any],
              let entities = dict["system-entities"] as? [[String: Any]] else {
            throw UpdateError.invalidHdiutilOutput
        }

        var mountPoint: String?
        var devEntry: String?

        for e in entities {
            if mountPoint == nil, let mp = e["mount-point"] as? String { mountPoint = mp }
            if devEntry == nil, let dev = e["dev-entry"] as? String { devEntry = dev }
        }

        guard let mp = mountPoint, let dev = devEntry else {
            throw UpdateError.invalidHdiutilOutput
        }

        return MountedDMG(mountPoint: URL(fileURLWithPath: mp), devEntry: dev)
    }

    static func detachDMG(devEntry: String) throws {
        let result = try runProcess("/usr/bin/hdiutil", ["detach", devEntry, "-force"])
        // hdiutil detach sometimes returns non-zero if already detached; ignore common cases.
        if result.exitCode != 0 {
            // best effort
        }
    }

    // MARK: Find & copy app

    static func findAppBundle(in mountPoint: URL, preferredName: String) throws -> URL {
        // First: try top-level match
        let fm = FileManager.default
        let top = try fm.contentsOfDirectory(at: mountPoint, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])

        if let exact = top.first(where: { $0.lastPathComponent.caseInsensitiveCompare(preferredName) == .orderedSame }) {
            return exact
        }

        let appsTop = top.filter { $0.pathExtension.lowercased() == "app" }
        if let first = appsTop.first {
            return first
        }

        // Fallback: search 2-level deep (still minimal)
        for url in top where url.hasDirectoryPath {
            let sub = (try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
            if let exact = sub.first(where: { $0.lastPathComponent.caseInsensitiveCompare(preferredName) == .orderedSame }) {
                return exact
            }
            if let anyApp = sub.first(where: { $0.pathExtension.lowercased() == "app" }) {
                return anyApp
            }
        }

        throw UpdateError.appNotFoundInDMG
    }

    static func copyAppBundle(from src: URL, to dst: URL) throws {
        if FileManager.default.fileExists(atPath: dst.path) {
            try FileManager.default.removeItem(at: dst)
        }
        try FileManager.default.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)

        // Use ditto for reliable app bundle copy
        let result = try runProcess("/usr/bin/ditto", [src.path, dst.path])
        if result.exitCode != 0 {
            throw UpdateError.processFailed("ditto", result)
        }
    }

    // MARK: Signature & Bundle verification

    /// Verifies both Info.plist and the code-signed identifier match Deck's expected bundle ID (REL-01).
    static func verifyBundleIdMatchesCurrent(newAppURL: URL, currentAppURL: URL) throws {
        let expectedBundleID = UpdateSignature.expectedBundleID
        guard let newPlistBundleID = Bundle(url: newAppURL)?.bundleIdentifier, !newPlistBundleID.isEmpty else {
            throw UpdateError.bundleIdMismatch(expected: expectedBundleID, got: nil)
        }
        guard newPlistBundleID == expectedBundleID else {
            throw UpdateError.bundleIdMismatch(expected: expectedBundleID, got: newPlistBundleID)
        }
        guard let signedID = UpdateSignature.signedBundleIdentifier(ofAppAt: newAppURL),
              signedID == expectedBundleID else {
            throw UpdateError.bundleIdMismatch(expected: expectedBundleID, got: UpdateSignature.signedBundleIdentifier(ofAppAt: newAppURL))
        }
        if let currentBundleID = Bundle(url: currentAppURL)?.bundleIdentifier,
           !currentBundleID.isEmpty,
           currentBundleID != newPlistBundleID {
            throw UpdateError.bundleIdMismatch(expected: currentBundleID, got: newPlistBundleID)
        }
    }

    /// Verifies the staged bundle's version equals the approved candidate and is strictly newer than the running app (REL-03).
    static func verifyStagedAppVersion(newAppURL: URL, expectedVersion: SemVer, localVersion: SemVer) throws {
        let raw = (Bundle(url: newAppURL)?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let raw, let bundleVersion = SemVer.extract(from: raw) else {
            throw UpdateError.stagedBundleVersionMismatch(expected: expectedVersion.description, got: raw)
        }
        guard bundleVersion == expectedVersion else {
            throw UpdateError.stagedBundleVersionMismatch(expected: expectedVersion.description, got: bundleVersion.description)
        }
        guard bundleVersion > localVersion else {
            throw UpdateError.updateDowngradeBlocked(current: localVersion.description, candidate: bundleVersion.description)
        }
    }

    /// The update must carry a Developer ID signature issued to Deck's pinned Team ID and Bundle ID (UpdateSignature).
    static func verifyDeveloperIDSignature(appURL: URL) throws {
        let status = UpdateSignature.status(ofAppAt: appURL)
        guard status == errSecSuccess else { throw UpdateError.updateSignatureInvalid(status) }
    }

    // MARK: Install script

    static func writeInstallScript(workDir: URL, expectedVersion: String) throws -> URL {
        let scriptURL = workDir.appendingPathComponent("install.sh", isDirectory: false)
        let script = UpdateInstallScript.render(expectedVersion: expectedVersion)
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scriptURL.path)
        return scriptURL
    }

    static func launchInstallScript(scriptURL: URL, arguments: [String]) throws {
        let p = Process()
        p.executableURL = scriptURL
        p.arguments = arguments
        // Detach output (script writes its own log)
        p.standardOutput = nil
        p.standardError = nil
        try p.run()
    }

    // MARK: Process helpers

    nonisolated struct ProcessResult: Sendable {
        let exitCode: Int32
        let stdout: String
        let stderr: String
        let stdoutData: Data?
        let stderrData: Data?
    }

    nonisolated static func runProcess(_ launchPath: String, _ args: [String]) throws -> ProcessResult {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: launchPath)
        p.arguments = args

        let outPipe = Pipe()
        let errPipe = Pipe()
        p.standardOutput = outPipe
        p.standardError = errPipe

        let outHandle = outPipe.fileHandleForReading
        let errHandle = errPipe.fileHandleForReading

        // Read stdout/stderr concurrently to avoid deadlocks if either pipe fills up.
        let maxCaptureBytes = 1 * 1024 * 1024  // 1 MB per stream
        nonisolated final class PipeCaptureBox: @unchecked Sendable {
            private let lock = NSLock()
            private var _outData: Data?
            private var _errData: Data?

            func setOutData(_ data: Data?) {
                lock.lock()
                _outData = data
                lock.unlock()
            }

            func setErrData(_ data: Data?) {
                lock.lock()
                _errData = data
                lock.unlock()
            }

            var snapshot: (outData: Data?, errData: Data?) {
                lock.lock()
                defer { lock.unlock() }
                return (_outData, _errData)
            }
        }

        let capturedData = PipeCaptureBox()

        let readAllDataCapped: @Sendable (FileHandle, Int) -> Data? = { handle, maxBytes in
            var stored = Data()
            while true {
                let chunk = handle.availableData
                if chunk.isEmpty { break }
                if stored.count < maxBytes {
                    let remaining = maxBytes - stored.count
                    if remaining > 0 {
                        stored.append(chunk.prefix(remaining))
                    }
                }
                // Drain fully even after hitting cap to avoid blocking the child process.
            }
            return stored.isEmpty ? nil : stored
        }

        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            let data = readAllDataCapped(outHandle, maxCaptureBytes)
            capturedData.setOutData(data)
            group.leave()
        }
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            let data = readAllDataCapped(errHandle, maxCaptureBytes)
            capturedData.setErrData(data)
            group.leave()
        }

        try p.run()
        p.waitUntilExit()
        group.wait()

        try? outHandle.close()
        try? errHandle.close()

        let (outData, errData) = capturedData.snapshot
        let outStr = outData.flatMap { String(data: $0, encoding: .utf8) } ?? ""
        let errStr = errData.flatMap { String(data: $0, encoding: .utf8) } ?? ""

        return ProcessResult(
            exitCode: p.terminationStatus,
            stdout: outStr,
            stderr: errStr,
            stdoutData: outData,
            stderrData: errData
        )
    }

    static func shellQuote(_ s: String) -> String {
        UpdateInstallScript.shellQuote(s)
    }
}
