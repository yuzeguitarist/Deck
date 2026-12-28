// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#if DEBUG
// Drags cards and rows in the panel (DECK_MEMOPT_SCENARIO=panel, alone with DECK_MEMOPT_RUN=dragging): an outline takes
// the place of what is dragged, the picture shows it, and a tag takes the item. The check calls the panel as
// the system does, since a real drag needs the pointer of the Mac.

import AppKit

extension PanelCheck {
    /// What a view gets to know of a drag over it.
    private final class DragOver: NSObject, NSDraggingInfo {
        let draggingDestinationWindow: NSWindow?
        let draggingLocation: NSPoint
        let draggingSource: Any?
        let draggingPasteboard: NSPasteboard
        let draggingSourceOperationMask = NSDragOperation.copy
        let draggedImageLocation = NSPoint.zero
        let draggedImage: NSImage? = nil
        let draggingSequenceNumber = 1
        var draggingFormation = NSDraggingFormation.none
        var animatesToDestination = false
        var numberOfValidItemsForDrop = 1
        let springLoadingHighlight = NSSpringLoadingHighlight.none

        init(_ window: NSWindow, at location: NSPoint, source: Any?, pasteboard: NSPasteboard) {
            (draggingDestinationWindow, draggingLocation, draggingSource, draggingPasteboard) = (window, location, source, pasteboard)
        }

        func slideDraggedImage(to screenPoint: NSPoint) {}
        func resetSpringLoading() {}
        func enumerateDraggingItems(
            options: NSDraggingItemEnumerationOptions, for view: NSView?, classes: [AnyClass],
            searchOptions: [NSPasteboard.ReadingOptionKey: Any], using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
        ) {}
    }

    static func dragging(_ manager: DeckSQLManager, _ folder: URL?) async throws {
        let names = ["Work", "Recipes", "Travel plans"]
        for (index, name) in names.enumerated() { viewModel.addTag(name: name, color: DeckTag.colorPalette[index + 3]) }
        let own = viewModel.tags.filter { names.contains($0.name) }
        defer { own.forEach(viewModel.removeTag) }

        for (layout, isCompact) in [(LayoutMode.horizontal, false), (.vertical, false), (.vertical, true)] {
            let name = layout == .horizontal ? "card" : isCompact ? "compact-row" : "row"
            viewModel.usesCompactRows = isCompact
            try await open(layout, animated: true)
            for (number, tag) in [(2, own[0]), (3, own[1])] {
                try await drag(try item(number), onto: tag, name: "drag-\(name)-\(number)", manager, number == 2 ? folder : nil)
            }
        }
        viewModel.usesCompactRows = false
        try await pictureOfLink(manager, folder)
    }

    /// The panel follows what is behind it, so it can be dark in a light Mac and light in a dark one. SwiftUI
    /// draws the card of a link.
    private static func pictureOfLink(_ manager: DeckSQLManager, _ folder: URL?) async throws {
        let address = "https://deck.invalid/a-page"
        let link = ClipboardItem(
            pasteboardType: .string, data: Data(address.utf8), previewData: nil, timestamp: Int64(Date().timeIntervalSince1970),
            appPath: "/System/Applications/Notes.app", appName: "Notes", searchText: address, contentLength: address.count
        )
        store.insertItem(link)
        try await settle(800)
        itemCount += 1
        try await open(.horizontal, animated: true)
        guard let window = panel.window, let content = window.contentView, let shown = store.items.first(where: { $0.searchText == address }) else {
            throw Failure(description: "no link in the panel")
        }
        let appearance = window.appearance
        defer { window.appearance = appearance }
        for isDark in [true, false] {
            window.appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
            try await settle(600)
            guard let (view, frame) = place(of: shown, in: content),
                  ClipItemDrag.shared.take(shown, from: view, in: frame, cornerRadius: 16, without: marks(of: view), at: view.convert(NSPoint(x: frame.midX, y: frame.midY), to: nil)) != nil,
                  let bitmap = ClipItemDrag.shared.picture.tiffRepresentation.flatMap(NSBitmapImageRep.init) else { throw Failure(description: "no picture of the link") }
            ClipItemDrag.shared.end()
            // The name of the site is at the bottom of the card.
            let edge = Int(26 * CGFloat(bitmap.pixelsWide) / ClipItemDrag.shared.picture.size.width)
            let lower = (bitmap.pixelsHigh * 3 / 4..<bitmap.pixelsHigh - edge).flatMap { y in
                (edge..<bitmap.pixelsWide - edge).compactMap { bitmap.colorAt(x: $0, y: y)?.usingColorSpace(.sRGB)?.brightnessComponent }
            }
            let name = isDark ? "dark" : "light"
            expect(isDark ? (lower.max() ?? 0) > 0.8 : (lower.min() ?? 1) < 0.2, "the picture of a link in a \(name) panel has text from \(lower.min() ?? 0) to \(lower.max() ?? 0)")
            // The first card is the selected one. Neither the mark of the selection nor a gap is at the edge below the header.
            let scale = CGFloat(bitmap.pixelsWide) / ClipItemDrag.shared.picture.size.width
            let edges = [CGFloat(2), 12, 90].map { below in
                bitmap.colorAt(x: Int(22 * scale), y: Int((20 + Const.cardHeaderSize + below) * scale))?.usingColorSpace(.sRGB)?.brightnessComponent ?? -1
            }
            expect((edges.max() ?? 1) - (edges.min() ?? 0) < 0.02, "the edge of a link in a \(name) panel has the shades \(edges)")
            if let folder { try bitmap.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent("drag-link-\(name).png")) }
        }
    }

    private static func drag(_ item: ClipboardItem, onto tag: DeckTag, name: String, _ manager: DeckSQLManager, _ folder: URL?) async throws {
        guard let window = panel.window, let content = window.contentView else { throw Failure(description: "no panel") }
        let drag = ClipItemDrag.shared
        guard let (view, frame) = place(of: item, in: content) else { throw Failure(description: "\(name): the item is not in sight") }
        let home = view.convert(frame, to: nil)
        let outlines = { views(of: DragPlaceholderView.self, in: content).filter { !$0.isHiddenOrHasHiddenAncestor } }
        expect(outlines().isEmpty, "\(name): an outline before the drag")

        guard let items = drag.take(item, from: view, in: frame, cornerRadius: 16, without: marks(of: view), at: NSPoint(x: home.midX, y: home.midY)) else {
            throw Failure(description: "\(name): nothing to drag")
        }
        try await settle()
        expect(outlines().map { $0.convert($0.bounds, to: nil) } == [home], "\(name): the outline is at \(outlines().map(\.frame)) instead of \(home)")
        expect(view.alphaValue == 0, "\(name): the item is still in its place")
        let components = items.first?.imageComponents ?? []
        guard let card = components.last, let image = card.contents as? NSImage, let bitmap = image.tiffRepresentation.flatMap(NSBitmapImageRep.init) else {
            throw Failure(description: "\(name): the drag has no picture")
        }
        expect(card.frame.size == image.size && card.frame.width > frame.width && card.frame.height > frame.height, "\(name): the picture is \(card.frame.size), the item \(frame.size)")
        expect(hasContent(bitmap), "\(name): the picture has no background or nothing on it")
        if let folder { try bitmap.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent("\(name)-picture.png")) }

        // The system asks the view under the pointer that takes what is on the pasteboard.
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.writeObjects(items.compactMap { $0.item as? any NSPasteboardWriting })
        guard let area = views(of: TagDropView.self, in: content).first else { throw Failure(description: "\(name): the tags take nothing") }
        func over(_ tag: DeckTag, source: Any? = ClipItemDrag.shared) throws -> DragOver {
            guard let frame = area.frames[tag.id] else { throw Failure(description: "\(name): no place for the tag \(tag.name)") }
            return DragOver(window, at: area.convert(NSPoint(x: frame.midX, y: frame.midY), to: nil), source: source, pasteboard: pasteboard)
        }
        expect(Set(area.registeredDraggedTypes).intersection(pasteboard.types ?? []).isEmpty == false, "\(name): the tags do not take \(pasteboard.types ?? [])")
        for other in viewModel.tags {
            expect((try area.draggingUpdated(over(other)) == .copy) == other.isAssignable, "\(name): wrong answer over the tag \(other.name)")
        }
        expect(try area.draggingUpdated(over(tag, source: nil)) == [], "\(name): a tag takes what another app drags")
        let wasTemporary = item.isTemporary
        item.isTemporary = true
        if let important = viewModel.tags.first(where: \.isImportant) {
            expect(try area.draggingUpdated(over(important)) == [], "\(name): a temporary item can become important")
        }
        item.isTemporary = wasTemporary

        let drop = try over(tag)
        expect(area.draggingUpdated(drop) == .copy, "\(name): the tag \(tag.name) does not take the item")
        try await settle()
        try await picture(name, folder)
        expect(area.prepareForDragOperation(drop) && drop.animatesToDestination && area.performDragOperation(drop), "\(name): the drop fails")
        area.concludeDragOperation(drop)
        drag.end()
        try await settle(500)
        expect(outlines().isEmpty && view.alphaValue == 1, "\(name): the item is not back after the drop")
        expect(item.tagId == tag.id, "\(name): the item has the tag \(item.tagId) instead of \(tag.id)")
        let stored = await manager.fetchTagId(uniqueId: item.uniqueId)
        expect(stored == tag.id, "\(name): the history has the tag \(stored ?? 0) instead of \(tag.id)")
        try await picture("\(name)-after", folder)
    }

    /// The view that shows `item`, and the part of it that is the card or row.
    private static func place(of item: ClipboardItem, in content: NSView) -> (NSView, NSRect)? {
        if let card = views(of: HorizontalHistoryCardView.self, in: content).first(where: { !$0.isHidden && $0.currentItemID == item.uniqueId }) { return (card, card.cardRect) }
        return views(of: VerticalHistoryRowView.self, in: content).first { !$0.isHidden && $0.currentItem?.uniqueId == item.uniqueId }.map { ($0, $0.bounds) }
    }

    private static func marks(of view: NSView) -> [CALayer] { (view as? HorizontalHistoryCardView).map { [$0.selectionBorderLayer] } ?? [] }

    private static func views<View: NSView>(of type: View.Type, in root: NSView) -> [View] {
        (root as? View).map { [$0] } ?? root.subviews.flatMap { views(of: type, in: $0) }
    }

    /// Whether the card in the picture has a background, whose color is to the left of what it shows, and more than that.
    private static func hasContent(_ bitmap: NSBitmapImageRep) -> Bool {
        guard let ground = bitmap.colorAt(x: 26, y: bitmap.pixelsHigh / 2)?.usingColorSpace(.sRGB), ground.alphaComponent == 1 else { return false }
        return (0..<bitmap.pixelsHigh).contains { y in
            (26..<bitmap.pixelsWide - 26).contains { x in
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), color.alphaComponent == 1 else { return false }
                return abs(color.redComponent - ground.redComponent) + abs(color.greenComponent - ground.greenComponent) > 0.3
            }
        }
    }
}
#endif
