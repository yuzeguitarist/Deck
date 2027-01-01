// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import ApplicationServices
import Foundation

/// Direct paste posts a keyboard shortcut. Access to selected apps can allow AX queries without allowing that shortcut.
nonisolated enum PastePermission: String, Codable {
    case missing, limited, granted

    enum Pane {
        case accessibility, deviceControl, protectionOverride

        init(_ version: OperatingSystemVersion) {
            switch (version.majorVersion, version.minorVersion) {
            case (..<27, _): self = .accessibility
            case (27, ..<3): self = .deviceControl
            default: self = .protectionOverride
            }
        }

        func permission(trusted: Bool, canPost: @autoclosure () -> Bool) -> PastePermission {
            guard trusted else { return .missing }
            return self == .protectionOverride && !canPost() ? .limited : .granted
        }
    }

    static let pane = Pane(ProcessInfo.processInfo.operatingSystemVersion)

    static var current: Self {
        pane.permission(trusted: AXIsProcessTrusted(), canPost: canControlAllApps)
    }

    /// `CGPreflightPostEventAccess()` keeps its first answer until Deck is opened again. macOS 27.3 has a question that it
    /// answers anew each time.
    private static var canControlAllApps: Bool {
        allAppsQuestion.map { AXIsProcessTrustedWithOptions($0 as CFDictionary) } ?? CGPreflightPostEventAccess()
    }

    /// Looked up by name, because only the SDK of macOS 27.3 declares it.
    private static let allAppsQuestion: [String: String]? = {
        func constant(_ name: String) -> String? {
            let anyLibrary = UnsafeMutableRawPointer(bitPattern: -2)
            return dlsym(anyLibrary, name).map { $0.load(as: CFString.self) as String }
        }
        guard let target = constant("kAXTrustedCheckOptionTargetBundleIdentifier"),
              let allApps = constant("kAXTrustedCheckTargetAllApplications") else { return nil }
        return [target: allApps]
    }()
}
