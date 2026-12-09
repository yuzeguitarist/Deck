// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

public import Foundation

/// What sync is doing, in the terms in which the settings of the apps explain it.
public enum CloudStatus: Sendable, Equatable {
    case off
    case starting
    case upToDate(Date)
    /// So many documents, and so many bytes of originals that iCloud does not have yet and that go now. The `waiting`
    /// bytes are of large originals that wait for a network that does not save data: see
    /// `CloudLink.setLargeDataAllowed(_:)`.
    case sending(Int, bytes: Int = 0, waiting: Int = 0)
    /// The key of iCloud was replaced, and so many documents and originals are still to be sealed with the
    /// new one. Everything works meanwhile.
    case resealing(Int)
    case problem(Problem)

    /// Whether the key of iCloud may be used, also for direct connections. Not when it belongs to somebody
    /// who is no longer signed in, or when the person has to decide first how to go on.
    var allowsKey: Bool {
        switch self {
        case .off, .problem(.noAccount), .problem(.accountChanged), .problem(.dataDeleted): false
        default: true
        }
    }

    public enum Problem: String, Sendable {
        case noAccount
        case restricted
        /// Another device made the key, and iCloud Keychain has not brought it yet.
        case waitingForKey
        /// The person chose that devices get the key only directly. This one goes on as soon as it was
        /// connected to one that has it.
        case needsPairing
        /// The record in iCloud that says which key counts was replaced by one that does not follow from it.
        /// Somebody else may be in the iCloud account. This device keeps its key, sends nothing to iCloud, and
        /// goes on when the old record is back, when a device with its key gives it the new one, after joining
        /// with a code, or when the person turns sync on again: see `CloudLink.start`.
        case claimChanged
        case storageFull
        /// iCloud has no room for some originals. They wait, and documents and smaller originals go on.
        case waitingForRoom
        case offline
        case unavailable
        /// Another Apple Account signed in. Sync waits until the person turns it on again.
        case accountChanged
        /// Deck's data in iCloud was deleted in Settings. Sync waits until it is turned on again.
        case dataDeleted
    }
}
