// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI

/// Drags one item of the history out of its place in the panel, onto a tag or into another app. The picture
/// under the pointer is the card or row itself, and the list shows an outline in its place meanwhile.
@Observable
final class ClipItemDrag: NSObject, NSDraggingSource {
    static let shared = ClipItemDrag()

    /// Around the card in its picture, for the shadow.
    private static let margin: CGFloat = 20

    /// Whether the button is still down. The list shows the outline as long.
    private(set) var isHeld = false
    @ObservationIgnored private(set) var draggedItem: ClipboardItem?
    /// The card as it looked when it was taken, with its shadow.
    @ObservationIgnored private(set) var picture = NSImage()

    /// Lasts longer than the hand holds the item: a picture that nothing takes flies back first.
    @ObservationIgnored private var session: NSDraggingSession? {
        didSet {
            MainWindowController.shared.applyWindowLevelPreference()
            if PreviewWindowController.isInitialized { PreviewWindowController.shared.applyWindowLevelPreference() }
        }
    }
    @ObservationIgnored private var layout = DragPictureLayout(size: .zero, grip: .zero)
    /// The place of the card on the screen.
    @ObservationIgnored private var home = NSRect.zero
    @ObservationIgnored private var isAway = false

    /// The item that is not in its place in the list.
    var item: ClipboardItem? { isHeld ? draggedItem : nil }

    /// Whether the picture is on the screen. macOS draws it above windows of the usual levels only.
    var isRunning: Bool { session != nil }

    /// Starts to drag `item`, which `view` shows in `frame`. `marks` tell of its state in the list, such as the
    /// selection, and are not in the picture.
    func begin(
        _ item: ClipboardItem, from view: NSView, in frame: NSRect, cornerRadius: CGFloat, without marks: [CALayer], with event: NSEvent
    ) {
        guard let items = take(item, from: view, in: frame, cornerRadius: cornerRadius, without: marks, at: event.locationInWindow) else { return }
        // One item is dragged, so the selection becomes that item.
        if !DeckViewModel.shared.markedItemIDs.isEmpty { DeckViewModel.shared.markedItemIDs = [] }
        let session = view.beginDraggingSession(with: items, event: event, source: self)
        // With the way back, the session ends only after it. Esc ends the drag at once, so the card is back at once.
        session.animatesToStartingPositionsOnCancelOrFail = false
        self.session = session
    }

    /// Takes `item` into the hand, and makes what the system drags.
    func take(
        _ item: ClipboardItem, from view: NSView, in frame: NSRect, cornerRadius: CGFloat, without marks: [CALayer], at location: NSPoint
    ) -> [NSDraggingItem]? {
        let writers = ClipItemNativeDragHelper.makeWriters(for: item)
        guard let window = view.window, !writers.isEmpty else { return nil }
        let pointer = window.convertPoint(toScreen: location)
        home = window.convertToScreen(view.convert(frame, to: nil))
        let lifted = home.insetBy(dx: -Self.margin, dy: -Self.margin)
        layout = DragPictureLayout(size: lifted.size, grip: NSPoint(x: pointer.x - lifted.minX, y: pointer.y - lifted.minY))
        picture = Self.picture(of: view, in: frame, cornerRadius: cornerRadius, without: marks)
        isAway = false
        draggedItem = item
        isHeld = true

        let placement = layout.placement(at: pointer, isAway: false)
        let place = view.convert(window.convertFromScreen(placement.frame), from: nil)
        return writers.enumerated().map { index, writer in
            let dragged = NSDraggingItem(pasteboardWriter: writer)
            dragged.draggingFrame = place
            // The files of one item have one picture.
            if index == 0 { dragged.imageComponentsProvider = components(of: placement) }
            return dragged
        }
    }

    // MARK: - Session

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }

    func draggingSession(_ session: NSDraggingSession, movedTo pointer: NSPoint) {
        guard session === self.session else { return }
        // The last call is for the release, before the drop.
        if NSEvent.pressedMouseButtons & 1 == 0 {
            isHeld = false
            session.animatesToStartingPositionsOnCancelOrFail = true
        }
        let isAway = isHeld && !home.contains(pointer)
        guard isAway != self.isAway else { return }
        self.isAway = isAway
        let placement = layout.placement(at: pointer, isAway: isAway)
        session.enumerateDraggingItems(options: [], for: nil, classes: [NSPasteboardItem.self], searchOptions: [:]) { dragged, index, _ in
            dragged.draggingFrame = placement.frame
            if index == 0 { dragged.imageComponentsProvider = self.components(of: placement) }
        }
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        // The next drag may have begun while the picture was on its way back.
        if session === self.session { end() }
    }

    func end() {
        isHeld = false
        draggedItem = nil
        session = nil
    }

    // MARK: - Picture

    private func components(of placement: DragPictureLayout.Placement) -> () -> [NSDraggingImageComponent] {
        let picture = picture
        return {
            // The picture is as large as its components, so the empty room is one too.
            let room = NSDraggingImageComponent(key: .init("room"))
            room.contents = NSImage(size: NSSize(width: 1, height: 1), flipped: false) { _ in true }
            room.frame = NSRect(origin: .zero, size: placement.frame.size)
            let card = NSDraggingImageComponent(key: .icon)
            card.contents = picture
            card.frame = placement.card
            return [room, card]
        }
    }

    /// The card above the panel: with an edge and a shadow, which tell it from the cards below it. Rows have no
    /// background of their own and get that of a card.
    private static func picture(of view: NSView, in frame: NSRect, cornerRadius: CGFloat, without marks: [CALayer]) -> NSImage {
        let size = frame.insetBy(dx: -margin, dy: -margin).size
        guard let content = view.bitmapImageRepForCachingDisplay(in: frame) else { return NSImage(size: size) }
        let shown = marks.filter { !$0.isHidden }
        shown.forEach { $0.isHidden = true }
        view.cacheDisplay(in: frame, to: content)
        shown.forEach { $0.isHidden = false }
        var (background, edge) = (NSColor.clear.cgColor, NSColor.clear.cgColor)
        view.effectiveAppearance.performAsCurrentDrawingAppearance {
            background = NSColor(Const.cardContentBackground).cgColor
            edge = NSColor(Const.adaptiveGray(0.1, darkOpacity: 0.22)).cgColor
        }
        return NSImage(size: size, flipped: false) { bounds in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            let card = bounds.insetBy(dx: margin, dy: margin)
            let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).path(in: card).cgPath
            context.saveGState()
            context.setShadow(offset: CGSize(width: 0, height: -4), blur: 14, color: NSColor.black.withAlphaComponent(0.4).cgColor)
            context.addPath(shape)
            context.setFillColor(background)
            context.fillPath()
            context.restoreGState()
            context.addPath(shape)
            context.clip()
            content.draw(in: card, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: false, hints: nil)
            // Half of the line is outside of the shape, and cut off.
            context.addPath(shape)
            context.setStrokeColor(edge)
            context.setLineWidth(2)
            context.strokePath()
            return true
        }
    }
}
