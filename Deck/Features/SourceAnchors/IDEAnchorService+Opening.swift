// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

extension IDEAnchorService {
    private struct VSCodeOpenSpec {
        let cliCommand: String?
        let urlScheme: String?
    }

    private static let vscodeOpenSpecs: [String: VSCodeOpenSpec] = [
        "com.microsoft.VSCode": VSCodeOpenSpec(cliCommand: "code", urlScheme: "vscode"),
        "com.microsoft.VSCodeInsiders": VSCodeOpenSpec(cliCommand: "code-insiders", urlScheme: "vscode-insiders"),
        "com.todesktop.230313mzl4w4u92": VSCodeOpenSpec(cliCommand: "cursor", urlScheme: "cursor"),
        "com.anysphere.cursor": VSCodeOpenSpec(cliCommand: "cursor", urlScheme: "cursor"),
        "com.cursor.Cursor": VSCodeOpenSpec(cliCommand: "cursor", urlScheme: "cursor"),
        "com.exafunction.windsurf": VSCodeOpenSpec(cliCommand: "windsurf", urlScheme: "windsurf")
    ]

    // MARK: - Open

    func openInVSCode(_ anchor: SourceAnchor) {
        let target = fileTarget(for: anchor)
        let spec = vscodeOpenSpec(for: anchor.sourceBundleId)
        if let cliCommand = spec.cliCommand, cliPath(for: cliCommand) != nil {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            process.arguments = [cliCommand, "-g", target]
            try? process.run()
            return
        }

        if let scheme = spec.urlScheme {
            let encodedPath = anchor.filePath.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? anchor.filePath
            var urlString = "\(scheme)://file/\(encodedPath)"
            if let line = anchor.line {
                urlString += ":\(line)"
                if let column = anchor.column {
                    urlString += ":\(column)"
                }
            }
            if let url = URL(string: urlString), NSWorkspace.shared.open(url) {
                return
            }
        }

        openFileWithBundleId(anchor)
    }

    func openInXcode(_ anchor: SourceAnchor) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xed")
        if let line = anchor.line {
            process.arguments = ["-l", "\(line)", anchor.filePath]
        } else {
            process.arguments = [anchor.filePath]
        }
        try? process.run()
    }

    func openInJetBrains(_ anchor: SourceAnchor) {
        let port = anchor.openHint?.jetbrainsPort ?? 63342
        let encodedPath = anchor.filePath.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? anchor.filePath
        var urlString = "http://localhost:\(port)/api/file/\(encodedPath)"
        if let line = anchor.line {
            urlString += ":\(line)"
        }
        if let url = URL(string: urlString), NSWorkspace.shared.open(url) {
            return
        }

        openFileWithBundleId(anchor)
    }

    func openInSublime(_ anchor: SourceAnchor) {
        let target = fileTarget(for: anchor)

        if let cliURL = sublimeCLIURL(for: anchor.sourceBundleId) {
            let process = Process()
            process.executableURL = cliURL
            process.arguments = [target]
            try? process.run()
            return
        }

        if cliPath(for: "subl") != nil {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            process.arguments = ["subl", target]
            try? process.run()
            return
        }

        openFileWithBundleId(anchor)
    }

    func openInZed(_ anchor: SourceAnchor) {
        let target = fileTarget(for: anchor)

        if let cliURL = zedCLIURL(for: anchor.sourceBundleId) {
            let process = Process()
            process.executableURL = cliURL
            process.arguments = [target]
            try? process.run()
            return
        }

        if cliPath(for: "zed") != nil {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            process.arguments = ["zed", target]
            try? process.run()
            return
        }

        let encodedPath = anchor.filePath.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? anchor.filePath
        var urlString = "zed://file\(encodedPath)"
        if let line = anchor.line {
            urlString += ":\(line)"
            if let column = anchor.column {
                urlString += ":\(column)"
            }
        }
        if let url = URL(string: urlString), NSWorkspace.shared.open(url) {
            return
        }

        openFileWithBundleId(anchor)
    }

    private func openFileWithBundleId(_ anchor: SourceAnchor) {
        let fileURL = URL(fileURLWithPath: anchor.filePath)
        if let bundleId = anchor.sourceBundleId,
           let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId) {
            let config = NSWorkspace.OpenConfiguration()
            NSWorkspace.shared.open([fileURL], withApplicationAt: appURL, configuration: config)
        } else {
            NSWorkspace.shared.open(fileURL)
        }
    }

    private func fileTarget(for anchor: SourceAnchor) -> String {
        guard let line = anchor.line else { return anchor.filePath }
        if let column = anchor.column {
            return "\(anchor.filePath):\(line):\(column)"
        }
        return "\(anchor.filePath):\(line)"
    }

    private func vscodeOpenSpec(for bundleId: String?) -> VSCodeOpenSpec {
        if let bundleId {
            return Self.vscodeOpenSpecs[bundleId] ?? VSCodeOpenSpec(cliCommand: nil, urlScheme: nil)
        }
        return VSCodeOpenSpec(cliCommand: "code", urlScheme: "vscode")
    }

    private func sublimeCLIURL(for bundleId: String?) -> URL? {
        var bundleIds: [String] = []
        for candidate in [
            bundleId,
            "com.sublimetext.4",
            "com.sublimehq.Sublime-Text",
            "com.sublimetext.3",
            "com.sublimetext"
        ].compactMap({ $0 }) {
            guard !bundleIds.contains(candidate) else { continue }
            bundleIds.append(candidate)
        }

        for bundleId in bundleIds {
            guard let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId) else {
                continue
            }
            let cliURL = appURL.appendingPathComponent("Contents/SharedSupport/bin/subl")
            if FileManager.default.isExecutableFile(atPath: cliURL.path) {
                return cliURL
            }
        }

        let commonURL = URL(fileURLWithPath: "/Applications/Sublime Text.app/Contents/SharedSupport/bin/subl")
        return FileManager.default.isExecutableFile(atPath: commonURL.path) ? commonURL : nil
    }

    private func zedCLIURL(for bundleId: String?) -> URL? {
        var bundleIds: [String] = []
        for candidate in [
            bundleId,
            "dev.zed.Zed",
            "dev.zed.Zed-Preview",
            "dev.zed.Zed-Nightly",
            "dev.zed.Zed-Dev"
        ].compactMap({ $0 }) {
            guard !bundleIds.contains(candidate) else { continue }
            bundleIds.append(candidate)
        }

        for bundleId in bundleIds {
            guard let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId) else {
                continue
            }
            for executableName in ["cli", "zed"] {
                let cliURL = appURL.appendingPathComponent("Contents/MacOS/\(executableName)")
                if FileManager.default.isExecutableFile(atPath: cliURL.path) {
                    return cliURL
                }
            }
        }

        let commonURLs = [
            "/Applications/Zed.app/Contents/MacOS/cli",
            "/Applications/Zed Preview.app/Contents/MacOS/cli",
            "/Applications/Zed Nightly.app/Contents/MacOS/cli",
            "/Applications/Zed Dev.app/Contents/MacOS/cli"
        ].map { URL(fileURLWithPath: $0) }

        return commonURLs.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    private func cliPath(for command: String) -> String? {
        if checkedCLICommands.contains(command) {
            return cachedCLIPaths[command]
        }
        checkedCLICommands.insert(command)
        let path = which(command)
        cachedCLIPaths[command] = path
        return path
    }

    private nonisolated func which(_ cmd: String) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/which")
        process.arguments = [cmd]

        let pipe = Pipe()
        process.standardOutput = pipe

        let handle = pipe.fileHandleForReading
        let maxCaptureBytes = 64 * 1024  // which output should be tiny; keep a hard cap anyway
        let captured = IDEDataCaptureBox()

        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            var stored = Data()
            while true {
                let chunk = handle.availableData
                if chunk.isEmpty { break }
                if stored.count < maxCaptureBytes {
                    let remaining = maxCaptureBytes - stored.count
                    if remaining > 0 {
                        stored.append(chunk.prefix(remaining))
                    }
                }
                // Drain to EOF.
            }
            captured.store(stored.isEmpty ? nil : stored)
            group.leave()
        }

        guard (try? process.run()) != nil else {
            try? pipe.fileHandleForWriting.close()
            group.wait()
            try? handle.close()
            return nil
        }
        try? pipe.fileHandleForWriting.close()
        process.waitUntilExit()
        group.wait()
        try? handle.close()

        guard process.terminationStatus == 0 else { return nil }
        let output = captured.load().flatMap { String(data: $0, encoding: .utf8) }?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (output?.isEmpty == false) ? output : nil
    }
}
