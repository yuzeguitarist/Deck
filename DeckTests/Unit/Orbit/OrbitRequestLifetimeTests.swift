// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Testing

struct OrbitRequestLifetimeTests {
    @Test("An Orbit request can begin a write only before its own deadline")
    func expiresAfterAcceptance() {
        let acceptedAt = ContinuousClock.now
        let request = OrbitRequestLifetime(acceptedAt: acceptedAt)

        #expect(request.isOpen(at: acceptedAt.advanced(by: .milliseconds(1499))))
        #expect(!request.isOpen(at: acceptedAt.advanced(by: .milliseconds(1500))))
    }

    @Test("Closing an Orbit request leaves a later request independent")
    func doesNotReuseClosedRequest() {
        let acceptedAt = ContinuousClock.now
        let first = OrbitRequestLifetime(acceptedAt: acceptedAt)
        let retry = OrbitRequestLifetime(acceptedAt: acceptedAt)

        first.close()

        #expect(!first.isOpen(at: acceptedAt))
        #expect(retry.isOpen(at: acceptedAt))
    }

    @Test("An approval after expiration can be used once by a live matching retry")
    func lateApprovalRequiresMatchingNewRequest() throws {
        let acceptedAt = ContinuousClock.now
        let original = OrbitRequestLifetime(acceptedAt: acceptedAt)
        let approvedAt = acceptedAt.advanced(by: .seconds(2))
        let retry = OrbitRequestLifetime(acceptedAt: approvedAt)
        let delete = OrbitMutationRetryGrant.Action.delete(["one"])

        #expect(OrbitMutationRetryGrant(for: delete, expiredRequest: original, at: acceptedAt) == nil)
        var grant = try #require(OrbitMutationRetryGrant(for: delete, expiredRequest: original, at: approvedAt))
        let expiredRequestAccepted = grant.consume(for: delete, request: original, at: approvedAt)
        let differentActionAccepted = grant.consume(for: .copy("one"), request: retry, at: approvedAt)
        let differentSelectionAccepted = grant.consume(for: .delete(["two"]), request: retry, at: approvedAt)
        let retryAccepted = grant.consume(for: delete, request: retry, at: approvedAt)
        let secondRetry = OrbitRequestLifetime(acceptedAt: approvedAt)
        let secondRetryAccepted = grant.consume(for: delete, request: secondRetry, at: approvedAt)

        #expect(!expiredRequestAccepted)
        #expect(!differentActionAccepted)
        #expect(!differentSelectionAccepted)
        #expect(retryAccepted)
        #expect(!secondRetryAccepted)
    }

    @Test("A retry grant expires even if the request itself is still open")
    func approvalExpires() throws {
        let approvedAt = ContinuousClock.now
        let original = OrbitRequestLifetime(acceptedAt: approvedAt.advanced(by: .seconds(-2)))
        let deadline = approvedAt.advanced(by: .seconds(10))
        let retry = OrbitRequestLifetime(acceptedAt: deadline)
        let copy = OrbitMutationRetryGrant.Action.copy("one")

        var grant = try #require(OrbitMutationRetryGrant(for: copy, expiredRequest: original, at: approvedAt))
        let retryAccepted = grant.consume(for: copy, request: retry, at: deadline)
        #expect(!retryAccepted)
    }
}
