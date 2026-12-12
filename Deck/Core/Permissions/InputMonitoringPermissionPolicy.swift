// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

/// What System Settings says about Input Monitoring. `unknown` means macOS has not asked yet.
nonisolated enum InputMonitoringAuthorizationStatus: Equatable {
    case granted
    case denied
    case unknown
}

/// Decides what a failed key-down tap creation means. The tap is always tried first because some macOS versions
/// do not need Input Monitoring for it. Only a failure after Accessibility is present can mean that the extra
/// permission is needed, so Deck does not ask everyone for it.
nonisolated struct InputMonitoringPermissionPolicy: Equatable {
    enum FailureAction: Equatable {
        case none
        case requestAccess
        case offerSettings
    }

    private(set) var hasRequestedAccess = false
    private(set) var hasOfferedSettings = false

    /// The system prompt appears only the first time. After a denial, Deck points to System Settings once instead
    /// of interrupting every shortcut with a prompt that cannot appear again.
    mutating func keyDownTapCreationFailed(
        accessibilityGranted: Bool,
        authorizationStatus: InputMonitoringAuthorizationStatus
    ) -> FailureAction {
        guard accessibilityGranted else { return .none }

        if authorizationStatus == .unknown, !hasRequestedAccess {
            hasRequestedAccess = true
            return .requestAccess
        }
        guard authorizationStatus == .denied,
              !hasOfferedSettings else {
            return .none
        }
        hasOfferedSettings = true
        return .offerSettings
    }
}
