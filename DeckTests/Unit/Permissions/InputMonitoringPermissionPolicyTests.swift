// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Testing

struct InputMonitoringPermissionPolicyTests {
    @Test("Input Monitoring is requested only after Accessibility is present and the tap failed")
    func requestsOnlyWhenNeeded() {
        var policy = InputMonitoringPermissionPolicy()
        #expect(policy.keyDownTapCreationFailed(accessibilityGranted: false, authorizationStatus: .unknown) == .none)
        #expect(policy.keyDownTapCreationFailed(accessibilityGranted: true, authorizationStatus: .unknown) == .requestAccess)
    }

    @Test("Input Monitoring is requested only once per process")
    func requestsOnce() {
        var policy = InputMonitoringPermissionPolicy()
        #expect(policy.keyDownTapCreationFailed(accessibilityGranted: true, authorizationStatus: .unknown) == .requestAccess)
        for _ in 0..<20 {
            #expect(policy.keyDownTapCreationFailed(accessibilityGranted: true, authorizationStatus: .unknown) == .none)
        }
    }

    @Test("A denied permission points to System Settings once")
    func deniedFailureOffersSettingsOnce() {
        var policy = InputMonitoringPermissionPolicy()
        #expect(policy.keyDownTapCreationFailed(accessibilityGranted: true, authorizationStatus: .denied) == .offerSettings)
        #expect(policy.keyDownTapCreationFailed(accessibilityGranted: true, authorizationStatus: .denied) == .none)
    }

    @Test("An undetermined first failure does not cover the system prompt with another prompt")
    func undeterminedFailureWaits() {
        var policy = InputMonitoringPermissionPolicy()
        #expect(policy.keyDownTapCreationFailed(accessibilityGranted: true, authorizationStatus: .unknown) == .requestAccess)
        #expect(policy.keyDownTapCreationFailed(accessibilityGranted: true, authorizationStatus: .denied) == .offerSettings)
    }

    @Test("A granted permission failure is a tap failure, not a missing-permission guide")
    func grantedFailureDoesNothing() {
        var policy = InputMonitoringPermissionPolicy()
        #expect(policy.keyDownTapCreationFailed(accessibilityGranted: true, authorizationStatus: .granted) == .none)
    }

    @Test("A denial found while Accessibility is missing waits for Accessibility before offering Settings")
    func missingAccessibilityWaitsBeforeGuide() {
        var policy = InputMonitoringPermissionPolicy()
        #expect(policy.keyDownTapCreationFailed(accessibilityGranted: false, authorizationStatus: .denied) == .none)
        #expect(policy.keyDownTapCreationFailed(accessibilityGranted: true, authorizationStatus: .denied) == .offerSettings)
    }
}
