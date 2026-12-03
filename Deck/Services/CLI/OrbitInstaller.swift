// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Foundation

nonisolated enum OrbitInstaller {
    enum InstallError: LocalizedError {
        case missingBundleResource
        case missingAppBundle
        case installFailed(String)

        var errorDescription: String? {
            switch self {
            case .missingBundleResource:
                return NSLocalizedString("找不到 Orbit 安装资源", comment: "Orbit install resource not found")
            case .missingAppBundle:
                return NSLocalizedString("未能找到 Orbit 应用包", comment: "Orbit app bundle not found")
            case .installFailed(let message):
                return message
            }
        }
    }

    private static let installedAppNameKey = "orbit.installedAppName"
    private static let defaultAppName = "Orbit.app"

    static func installOrbitApp(
        progress: @escaping @Sendable (Double) async -> Void
    ) async throws {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                func report(_ value: Double) {
                    Task { await progress(value) }
                }

                do {
                    guard let zipURL = OrbitResources.orbitZipURL() else {
                        throw InstallError.missingBundleResource
                    }

                    let fileManager = FileManager.default
                    let tempRoot = fileManager.temporaryDirectory.appendingPathComponent(
                        "DeckOrbitInstall-\(UUID().uuidString)",
                        isDirectory: true
                    )

                    try fileManager.createDirectory(at: tempRoot, withIntermediateDirectories: true)
                    defer { try? fileManager.removeItem(at: tempRoot) }

                    report(0.12)
                    try unzip(zipURL: zipURL, to: tempRoot)

                    report(0.35)
                    let appURL = try findAppBundle(in: tempRoot)

                    report(0.55)
                    try removeQuarantine(at: appURL)

                    report(0.75)
                    let destinationURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
                        .appendingPathComponent(appURL.lastPathComponent)
                    try installApp(from: appURL, to: destinationURL)
                    UserDefaults.standard.set(appURL.lastPathComponent, forKey: installedAppNameKey)

                    report(0.9)
                    try removeQuarantine(at: destinationURL)

                    report(0.96)
                    launchApp(at: destinationURL)

                    report(1.0)
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    static func isOrbitInstalled() -> Bool {
        installedAppURL() != nil
    }

    static func installedAppURL() -> URL? {
        let appName = UserDefaults.standard.string(forKey: installedAppNameKey) ?? defaultAppName
        let applicationsURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        let preferredURL = applicationsURL.appendingPathComponent(appName)
        if FileManager.default.fileExists(atPath: preferredURL.path) {
            return preferredURL
        }
        if appName != defaultAppName {
            let fallbackURL = applicationsURL.appendingPathComponent(defaultAppName)
            if FileManager.default.fileExists(atPath: fallbackURL.path) {
                return fallbackURL
            }
        }
        return nil
    }

    private static func unzip(zipURL: URL, to destination: URL) throws {
        try runProcess("/usr/bin/ditto", ["-x", "-k", zipURL.path, destination.path])
    }

    private static func findAppBundle(in directory: URL) throws -> URL {
        let fileManager = FileManager.default
        let resourceKeys: [URLResourceKey] = [.isDirectoryKey]
        let enumerator = fileManager.enumerator(
            at: directory,
            includingPropertiesForKeys: resourceKeys,
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        )

        while let url = enumerator?.nextObject() as? URL {
            if url.pathExtension == "app" {
                return url
            }
        }

        throw InstallError.missingAppBundle
    }

    private static func installApp(from source: URL, to destination: URL) throws {
        let fileManager = FileManager.default
        if fileManager.fileExists(atPath: destination.path) {
            let baseName = destination.deletingPathExtension().lastPathComponent
            let backupURL = destination.deletingLastPathComponent()
                .appendingPathComponent("\(baseName).backup.\(Int(Date().timeIntervalSince1970)).app")
            do {
                try fileManager.moveItem(at: destination, to: backupURL)
            } catch {
                throw InstallError.installFailed(
                    String(
                        format: NSLocalizedString("无法备份已有应用：%@", comment: "Failed to back up existing app"),
                        error.localizedDescription
                    )
                )
            }
        }

        try runProcess("/usr/bin/ditto", [source.path, destination.path])
    }

    private static func removeQuarantine(at url: URL) throws {
        try runProcess("/usr/bin/xattr", ["-r", "-d", "com.apple.quarantine", url.path])
    }

    private static func launchApp(at url: URL) {
        DispatchQueue.main.async {
            guard FileManager.default.fileExists(atPath: url.path) else { return }
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = true
            configuration.hidesOthers = false
            NSWorkspace.shared.openApplication(at: url, configuration: configuration, completionHandler: nil)
        }
    }

    private static func runProcess(_ launchPath: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: launchPath)
        process.arguments = arguments

        // Drain output while the process is running to avoid deadlocks when the pipe buffer fills.
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe

        let handle = pipe.fileHandleForReading
        let maxCaptureBytes = 1 * 1024 * 1024  // 1 MB
        final class CapturedBox: @unchecked Sendable {
            let lock = NSLock()
            var data = Data()
        }
        let capturedBox = CapturedBox()
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            var local = Data()
            while true {
                let chunk = handle.availableData
                if chunk.isEmpty { break }
                if local.count < maxCaptureBytes {
                    let remaining = maxCaptureBytes - local.count
                    if remaining > 0 {
                        local.append(chunk.prefix(remaining))
                    }
                }
                // Drain fully even after hitting cap.
            }
            capturedBox.lock.lock()
            capturedBox.data = local
            capturedBox.lock.unlock()
            group.leave()
        }

        do {
            try process.run()
        } catch {
            try? pipe.fileHandleForWriting.close()
            group.wait()
            try? handle.close()
            throw InstallError.installFailed(error.localizedDescription)
        }

        try? pipe.fileHandleForWriting.close()
        process.waitUntilExit()
        group.wait()
        try? handle.close()

        capturedBox.lock.lock()
        let captured = capturedBox.data
        capturedBox.lock.unlock()
        let output = String(data: captured, encoding: .utf8) ?? ""

        if process.terminationStatus != 0 {
            throw InstallError.installFailed(
                output.isEmpty
                    ? NSLocalizedString("安装命令执行失败", comment: "Install command failed")
                    : output
            )
        }
    }
}
