// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

struct SmartAnalysisTaskKey: Hashable, Sendable {
    let uniqueId: String
    let searchTextVersion: UInt64
    let instantCalculationEnabled: Bool
}
