// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import ApplicationServices
import Foundation

/// Direct paste posts a keyboard shortcut. Access to selected apps can allow AX queries without allowing that shortcut.
nonisolated enum PastePermission {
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
        pane.permission(trusted: AXIsProcessTrusted(), canPost: CGPreflightPostEventAccess())
    }
}
