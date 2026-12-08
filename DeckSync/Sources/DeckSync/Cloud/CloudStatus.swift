// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

public import Foundation

/// What sync is doing, in the terms in which the settings of the apps explain it.
public enum CloudStatus: Sendable, Equatable {
    case off
    case starting
    case upToDate(Date)
    case sending(Int)
    case problem(Problem)

    public enum Problem: String, Sendable {
        case noAccount
        case restricted
        case waitingForKey
        case storageFull
        case offline
        case unavailable
        /// Another Apple Account signed in. Sync waits until the person turns it on again.
        case accountChanged
        /// Deck's data in iCloud was deleted in Settings. Sync waits until it is turned on again.
        case dataDeleted
    }
}
