// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CoreGraphics

/// Where the picture of a dragged card is, in coordinates that count from the bottom, as those of the screen do.
/// Over its own place the card keeps its size and the pointer the point where it took hold of the card. Away
/// from there the card is smaller and hangs below the pointer, so what the pointer is at stays in sight.
///
/// macOS keeps the pointer at the same relative point of a picture whose size changes. The picture therefore
/// has empty room above or below the card, which puts this point inside the card or above it.
nonisolated struct DragPictureLayout {
    struct Placement: Equatable {
        /// The whole picture on the screen.
        var frame: CGRect
        /// The card in the picture.
        var card: CGRect
    }

    /// How large the card is away from its place.
    static let awayScale: CGFloat = 0.5

    /// The size of the card, with the room for its shadow.
    let size: CGSize
    /// Where the pointer took hold of the card, from its bottom left corner.
    let grip: CGPoint

    func placement(at pointer: CGPoint, isAway: Bool) -> Placement {
        let scale = isAway ? Self.awayScale : 1
        let card = CGSize(width: size.width * scale, height: size.height * scale)
        // The part of the picture above the pointer. With as much room below the card as the card is high, it
        // is at most a half, however low the card was taken.
        let above = (1 - grip.y / size.height) / 2
        let height = isAway ? card.height / (1 - above) : card.height * 2
        return Placement(
            frame: CGRect(
                x: pointer.x - grip.x * scale, y: pointer.y - (1 - above) * height, width: card.width, height: height
            ),
            card: CGRect(x: 0, y: isAway ? 0 : height - card.height, width: card.width, height: card.height)
        )
    }
}
