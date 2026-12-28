// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI

/// Lies behind the row of tags and gives a card or row that is dropped on a tag that tag.
struct TagDropArea: NSViewRepresentable {
    let tags: [DeckTag]
    /// Where the tags are in this view.
    let frames: [Int: CGRect]
    /// The tag that takes the item under the pointer.
    @Binding var target: Int?

    func makeNSView(context: Context) -> TagDropView { TagDropView() }

    func updateNSView(_ view: TagDropView, context: Context) {
        view.tags = tags
        view.frames = frames
        view.onTarget = { target = $0 }
    }
}

final class TagDropView: NSView {
    var tags: [DeckTag] = []
    var frames: [Int: CGRect] = [:]
    var onTarget: (Int?) -> Void = { _ in }

    private var target: Int? {
        didSet { if target != oldValue { onTarget(target) } }
    }

    init() {
        super.init(frame: .zero)
        // Every item offers one of these.
        registerForDraggedTypes([.string, .fileURL] + NSImage.imageTypes.map { .init($0) })
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        return nil
    }

    override var isFlipped: Bool { true }

    /// Only drags are for this view. The pointer goes to what is behind it.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    // MARK: - Drop

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        target = tag(under: sender)?.id
        return target == nil ? [] : .copy
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        target = nil
    }

    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        guard let drag = sender.draggingSource as? ClipItemDrag, let tag = tag(under: sender), let frame = frames[tag.id] else { return false }
        // The card shrinks into the tag.
        let size = drag.picture.size
        let scale = min(frame.width / size.width, frame.height / size.height)
        let end = CGSize(width: size.width * scale, height: size.height * scale)
        sender.animatesToDestination = true
        sender.enumerateDraggingItems(options: [], for: self, classes: [NSPasteboardItem.self], searchOptions: [:]) { dragged, index, _ in
            guard index == 0 else { return }
            dragged.setDraggingFrame(
                NSRect(x: frame.midX - end.width / 2, y: frame.midY - end.height / 2, width: end.width, height: end.height), contents: drag.picture
            )
        }
        return true
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        guard let tag = tag(under: sender), let id = item(of: sender)?.id else { return false }
        DeckDataStore.shared.updateItemTag(itemId: id, tagId: tag.id)
        return true
    }

    override func concludeDragOperation(_ sender: (any NSDraggingInfo)?) {
        target = nil
    }

    private func item(of sender: any NSDraggingInfo) -> ClipboardItem? {
        (sender.draggingSource as? ClipItemDrag)?.draggedItem
    }

    /// The tag under the pointer, if it can take the item. The space between two tags belongs to both, half each.
    private func tag(under sender: any NSDraggingInfo) -> DeckTag? {
        guard let item = item(of: sender), item.id != nil else { return nil }
        let x = convert(sender.draggingLocation, from: nil).x
        return tags.first { tag in
            guard tag.isAssignable, item.canTake(tagId: tag.id), let frame = frames[tag.id] else { return false }
            return frame.minX - Const.space8 / 2 <= x && x < frame.maxX + Const.space8 / 2
        }
    }
}
