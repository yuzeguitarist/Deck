// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Testing

struct InputMonitoringPermissionPolicyTests {
    private typealias Status = InputMonitoringAuthorizationStatus

    private struct Failure {
        var control = true
        var status = Status.unknown
        var systemPrompts = true
        var isInUse = false
        var hasOfferedBefore = false

        /// Every failure there can be.
        static let all = [true, false].flatMap { control in
            [Status.granted, .denied, .unknown].flatMap { status in
                [true, false].flatMap { systemPrompts in
                    [true, false].flatMap { isInUse in
                        [true, false].map { hasOfferedBefore in
                            Failure(control: control, status: status, systemPrompts: systemPrompts, isInUse: isInUse,
                                    hasOfferedBefore: hasOfferedBefore)
                        }
                    }
                }
            }
        }
    }

    private func act(_ policy: inout InputMonitoringPermissionPolicy, _ failure: Failure) -> InputMonitoringPermissionPolicy.FailureAction {
        policy.keyDownTapCreationFailed(
            accessibilityGranted: failure.control,
            authorizationStatus: failure.status,
            systemPrompts: failure.systemPrompts,
            isInUse: failure.isInUse,
            hasOfferedBefore: failure.hasOfferedBefore
        )
    }

    @Test("The first failure of every kind has the right answer")
    func firstFailure() {
        for failure in Failure.all {
            var policy = InputMonitoringPermissionPolicy()
            let expected: InputMonitoringPermissionPolicy.FailureAction =
                if !failure.control || failure.status == .granted { .none }
                else if failure.status == .unknown, failure.systemPrompts { .requestAccess }
                else if failure.isInUse || !failure.hasOfferedBefore { .offerSettings }
                else { .none }
            #expect(act(&policy, failure) == expected, "\(failure)")
        }
    }

    @Test("In every sequence of three failures, macOS is asked once, Deck never covers its prompt, and a person is told once unasked")
    func sequences() {
        for first in Failure.all {
            for second in Failure.all {
                for third in Failure.all {
                    var policy = InputMonitoringPermissionPolicy()
                    var requests = 0, unasked = 0, inUse = 0
                    for var failure in [first, second, third] {
                        failure.hasOfferedBefore = failure.hasOfferedBefore || unasked + inUse > 0
                        switch act(&policy, failure) {
                        case .none: break
                        case .requestAccess: requests += 1
                        case .offerSettings:
                            if requests > 0 { Issue.record("covered the prompt of macOS: \(first) \(second) \(third)") }
                            if failure.isInUse { inUse += 1 } else { unasked += 1 }
                        }
                    }
                    if requests > 1 || unasked > 1 || inUse > 1 {
                        Issue.record("asked too often: \(first) \(second) \(third)")
                    }
                }
            }
        }
    }

    @Test("A person who uses the keys is told, also after an explanation that came unasked")
    func inUseAfterUnasked() {
        var policy = InputMonitoringPermissionPolicy()
        #expect(act(&policy, Failure(status: .denied)) == .offerSettings)
        #expect(act(&policy, Failure(status: .denied, hasOfferedBefore: true)) == .none)
        #expect(act(&policy, Failure(status: .denied, isInUse: true, hasOfferedBefore: true)) == .offerSettings)
        #expect(act(&policy, Failure(status: .denied, isInUse: true, hasOfferedBefore: true)) == .none)
    }

    @Test("After requesting access in this process, a denied status does not cover the system prompt with another alert")
    func requestAccessDoesNotOverlapSettingsAlert() {
        var policy = InputMonitoringPermissionPolicy()
        #expect(act(&policy, Failure(isInUse: true)) == .requestAccess)
        // CGRequestListenEventAccess() immediately records the app as denied while the system prompt is shown;
        // subsequent modifier events in the same chord or launch must not stack Deck's Settings alert on top.
        for _ in 0..<5 {
            #expect(act(&policy, Failure(status: .denied, isInUse: true)) == .none)
        }
    }

    @Test("A denial found while Accessibility is missing waits for Accessibility before offering Settings")
    func missingAccessibilityWaitsBeforeGuide() {
        var policy = InputMonitoringPermissionPolicy()
        #expect(act(&policy, Failure(control: false, status: .denied)) == .none)
        #expect(act(&policy, Failure(status: .denied)) == .offerSettings)
    }
}
