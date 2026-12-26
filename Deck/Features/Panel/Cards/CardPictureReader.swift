// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CoreGraphics
import Foundation

/// Reads the pictures of the cards that come next, so they are there before they scroll into sight.
/// Cards in sight go first: they ask for the same permit with a higher priority.
final class CardPictureReader {
    private var task: Task<Void, Never>?
    private var generation: UInt64 = 0
    private var asked: [String] = []

    deinit {
        MainActor.assumeIsolated {
            task?.cancel()
            CardSurfacePool.shared.unbind(cardID: ObjectIdentifier(self))
        }
    }

    /// Reads the pictures of `items`, the next one first, and drops what is left of an earlier request.
    func read(_ items: [ClipboardItem], pixelBounds: CGSize) {
        let missing = items.filter {
            $0.itemType == .image && !$0.isMissingFile && !$0.isUnsupported
                && !CardSurfacePool.shared.hasPicture(of: $0.uniqueId, targetPixelSize: pixelBounds)
        }
        let ids = missing.map(\.uniqueId)
        guard ids != asked else { return }
        cancel()
        guard !missing.isEmpty else { return }
        asked = ids
        task = Task(priority: .utility) { [weak self] in
            for item in missing {
                guard !Task.isCancelled, let self else { return }
                await self.read(item, pixelBounds: pixelBounds)
            }
            if !Task.isCancelled { self?.asked = [] }
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
        asked = []
    }

    private func read(_ item: ClipboardItem, pixelBounds: CGSize) async {
        let pool = CardSurfacePool.shared
        let gate = ClipItemThumbnailDecodeGate.shared
        let itemID = item.uniqueId
        guard !pool.hasPicture(of: itemID, targetPixelSize: pixelBounds), await gate.acquire(priority: .utility) else { return }
        defer { gate.release() }
        // A card may have read it while this waited.
        guard !Task.isCancelled, !pool.hasPicture(of: itemID, targetPixelSize: pixelBounds), let thumbnail = await item.loadHistoryImageThumbnail(fitting: pixelBounds), !Task.isCancelled else { return }

        // The pool hands pictures to cards only. This one takes it like a card and lets go of it at once.
        generation &+= 1
        let (cardID, binding, image) = (ObjectIdentifier(self), generation, thumbnail.image)
        let sourceSize = thumbnail.sourceSize ?? item.cachedHistoryImageDimensions
        guard !pool.hasPicture(of: itemID, targetPixelSize: pixelBounds) else { return }
        pool.bindCard(cardID: cardID, itemID: itemID, generation: binding)
        // A later request may have taken the place of this one.
        defer { if generation == binding { pool.unbind(cardID: cardID) } }
        _ = await Task.detached(priority: .utility) {
            autoreleasepool {
                pool.commitImage(
                    image, sourceSize: sourceSize, for: itemID, cardID: cardID, bindingGeneration: binding, targetPixelSize: pixelBounds
                )
            }
        }.value
    }
}
