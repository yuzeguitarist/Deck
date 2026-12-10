// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

/// Names a document on all devices.
public struct DocumentKey: Hashable, Sendable {
    public enum Kind: UInt8, Sendable, CaseIterable {
        case clip = 1
        case tag = 2
        case device = 3
    }

    public let kind: Kind
    /// Chosen by the device that wrote the document. Deck names a clip by a hash of what was copied,
    /// so that the same thing copied on two devices is one document. Nothing checks that: an id from
    /// another device can be any text.
    public let id: String

    public init(_ kind: Kind, _ id: String) {
        self.kind = kind
        self.id = id
    }
}
