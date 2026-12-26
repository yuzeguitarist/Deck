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
    private(set) var hasOfferedSettingsInUse = false

    /// The system prompt appears only the first time, and `CGRequestListenEventAccess()` can immediately flip
    /// TCC status from `unknown` to `denied` while that prompt is still on screen. Never cover or follow the
    /// system prompt with Deck's own Settings alert in the same process; only show the Settings guide once when
    /// Input Monitoring was already denied before this process asked.
    ///
    /// - Parameters:
    ///   - systemPrompts: macOS 27 can refuse the request without a prompt, so Deck explains it there instead.
    ///   - isInUse: The person is using a feature that needs the keys. Otherwise only its modifiers were pressed, which
    ///     happens in any app, and Deck speaks up once.
    ///   - hasOfferedBefore: Deck showed the Settings guide since Input Monitoring last worked.
    mutating func keyDownTapCreationFailed(
        accessibilityGranted: Bool,
        authorizationStatus: InputMonitoringAuthorizationStatus,
        systemPrompts: Bool,
        isInUse: Bool,
        hasOfferedBefore: Bool
    ) -> FailureAction {
        guard accessibilityGranted, authorizationStatus != .granted, !hasRequestedAccess else { return .none }

        if authorizationStatus == .unknown, systemPrompts {
            hasRequestedAccess = true
            return .requestAccess
        }
        guard isInUse ? !hasOfferedSettingsInUse : !hasOfferedSettings && !hasOfferedBefore else { return .none }
        hasOfferedSettings = true
        hasOfferedSettingsInUse = hasOfferedSettingsInUse || isInUse
        return .offerSettings
    }
}
