// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

enum CardDragState: Equatable {
    case idle
    case dragging(offset: CGSize)
    /// Near the black hole; shows a jitter effect.
    case nearBlackHole(offset: CGSize)
    /// Released over the black hole (keeps the final offset, no spring-back).
    case releasedInBlackHole(offset: CGSize)
    /// Running the dissolve animation (keeps the offset).
    case dissolving(offset: CGSize)

    /// Includes the near-black-hole state.
    var isDragging: Bool {
        switch self {
        case .dragging, .nearBlackHole:
            return true
        default:
            return false
        }
    }

    /// Matches regardless of the associated offset.
    var isReleasedInBlackHole: Bool {
        if case .releasedInBlackHole = self { return true }
        return false
    }

    /// Matches regardless of the associated offset.
    var isDissolving: Bool {
        if case .dissolving = self { return true }
        return false
    }

    var offset: CGSize {
        switch self {
        case .dragging(let offset), .nearBlackHole(let offset),
             .releasedInBlackHole(let offset), .dissolving(let offset):
            return offset
        default:
            return .zero
        }
    }
}

enum FileDragState: Equatable {
    case idle
    case entered(urls: [URL])
    case overAirDrop(urls: [URL])
    /// Hover timed out; turns into a black hole.
    case overBlackHole(urls: [URL])
    /// Processing (sharing or deleting).
    case processing

    var hasFiles: Bool {
        switch self {
        case .idle, .processing:
            return false
        default:
            return true
        }
    }

    var urls: [URL] {
        switch self {
        case .entered(let urls), .overAirDrop(let urls), .overBlackHole(let urls):
            return urls
        default:
            return []
        }
    }
}

enum AirDropIndicatorState: Equatable {
    case hidden
    case airdrop
    case morphingToBlackHole
    case blackHole
}
