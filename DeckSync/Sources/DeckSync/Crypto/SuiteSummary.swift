// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

/// The algorithms of a suite by their names, for an app that shows what is in use.
public struct SuiteSummary: Sendable, Equatable, Identifiable {
    public let id: SuiteID
    public let agreements: [String]
    public let signatures: [String]
    public let hash: String
    public let cipher: String

    init(_ suite: Suite) {
        id = suite.id
        agreements = suite.agreements.map(\.name)
        signatures = suite.signatures.map(\.name)
        hash = suite.derivation.name
        cipher = suite.cipher.name
    }

    /// What this device offers for direct connections, the strongest first.
    public static var nearby: [SuiteSummary] { offered(.standard, \.connections) }

    /// What this device seals with for iCloud.
    public static var cloud: [SuiteSummary] { offered(.standard, \.storage) }

    static func offered(_ profile: CryptoProfile, _ policy: KeyPath<CryptoProfile, SuitePolicy>) -> [SuiteSummary] {
        let suites = profile[keyPath: policy].offered.compactMap { profile[$0] }
        // Of equal ones the preferred is first.
        return suites.enumerated().sorted { ($1.element.strength, $0.offset) < ($0.element.strength, $1.offset) }.map { SuiteSummary($0.element) }
    }
}
