// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

/// v3 shares a display name and palette index. The role, when present, identifies
/// the built-in tag independently of the sender's language and the person's tags.
nonisolated struct LANSharedTag: Sendable, Equatable {
    enum Role: String, Codable, Sendable {
        case important, personal
    }

    let name: String
    let colorHex: String
    let role: Role?
}

/// Inline and streamed transfers on both transports use these same flat v3 fields.
nonisolated protocol LANItemTagPayload: Codable, Sendable {
    var tagName: String? { get set }
    var tagColor: String? { get set }
    var tagRole: LANSharedTag.Role? { get set }
}

extension LANItemTagPayload {
    nonisolated var tag: LANSharedTag? {
        guard let tagName, !tagName.isEmpty, let tagColor, !tagColor.isEmpty else { return nil }
        return LANSharedTag(name: tagName, colorHex: tagColor, role: tagRole)
    }

    nonisolated func tagged(_ tag: LANSharedTag?) -> Self {
        var payload = self
        payload.tagName = tag?.name
        payload.tagColor = tag?.colorHex
        payload.tagRole = tag?.role
        return payload
    }
}
