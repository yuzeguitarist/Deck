// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

nonisolated enum IDEKind: String, Codable, Sendable {
    case vscode
    case xcode
    case jetbrains
    case sublime
    case zed

    private static let vscodeBundleIds: Set<String> = [
        "com.microsoft.VSCode",
        "com.microsoft.VSCodeInsiders",
        "com.todesktop.230313mzl4w4u92", // Cursor
        "com.anysphere.cursor",
        "com.cursor.Cursor",
        "com.exafunction.windsurf", // Windsurf
        "com.google.antigravity",
        "com.google.antigravity.helper"
    ]

    private static let sublimeBundleIds: Set<String> = [
        "com.sublimetext",
        "com.sublimetext.2",
        "com.sublimetext.3",
        "com.sublimetext.4",
        "com.sublimehq.Sublime-Text"
    ]

    private static let zedBundleIds: Set<String> = [
        "dev.zed.Zed",
        "dev.zed.Zed-Preview",
        "dev.zed.Zed-Nightly",
        "dev.zed.Zed-Dev"
    ]

    private static let bundleIdAliases: [String: String] = [
        "com.google.antigravity.helper": "com.google.antigravity"
    ]

    init?(bundleId: String?) {
        guard let bundleId else { return nil }
        let normalized = Self.normalizeBundleId(bundleId)
        switch normalized {
        case "com.apple.dt.Xcode":
            self = .xcode
        default:
            if Self.vscodeBundleIds.contains(normalized) {
                self = .vscode
                return
            }
            if Self.sublimeBundleIds.contains(normalized) {
                self = .sublime
                return
            }
            if Self.zedBundleIds.contains(normalized) {
                self = .zed
                return
            }
            if normalized.hasPrefix("com.jetbrains.") {
                self = .jetbrains
            } else {
                return nil
            }
        }
    }

    static func normalizeBundleId(_ bundleId: String) -> String {
        if let alias = bundleIdAliases[bundleId] {
            return alias
        }
        if bundleId.hasSuffix(".helper") {
            let base = String(bundleId.dropLast(7))
            if vscodeBundleIds.contains(base) {
                return base
            }
        }
        return bundleId
    }

    var displayName: String {
        switch self {
        case .vscode: return "VS Code"
        case .xcode: return "Xcode"
        case .jetbrains: return "JetBrains"
        case .sublime: return "Sublime Text"
        case .zed: return "Zed"
        }
    }
}

nonisolated struct IDEOpenHint: Codable, Equatable, Sendable {
    var jetbrainsPort: Int?
}

nonisolated struct SourceAnchor: Codable, Equatable, Sendable {
    var ide: IDEKind
    var filePath: String
    var line: Int?
    var column: Int?
    var sourceBundleId: String?
    var captureMethod: String?
    var capturedAt: Int64?
    var openHint: IDEOpenHint?

    var canOpen: Bool {
        Self.isOpenableFilePath(filePath)
    }

    private static func isOpenableFilePath(_ filePath: String) -> Bool {
        let trimmed = filePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != "/" else { return false }
        var isDirectory = ObjCBool(false)
        guard FileManager.default.fileExists(atPath: trimmed, isDirectory: &isDirectory) else {
            return false
        }
        return !isDirectory.boolValue
    }

    var locationDescription: String {
        let fileName = URL(fileURLWithPath: filePath).lastPathComponent
        guard let line else { return fileName }
        if let column {
            return "\(fileName):\(line):\(column)"
        }
        return "\(fileName):\(line)"
    }

    func toJSON() -> String? {
        let encoder = JSONEncoder()
        guard let data = try? encoder.encode(self) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func fromJSON(_ string: String?) -> SourceAnchor? {
        guard let string,
              let data = string.data(using: .utf8) else {
            return nil
        }
        return try? JSONDecoder().decode(SourceAnchor.self, from: data)
    }
}
