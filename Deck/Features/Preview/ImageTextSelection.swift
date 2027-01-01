// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI

/// Lets the text in the picture below it be selected with the pointer: Chinese by characters, English by words.
struct ImageTextSelection: NSViewRepresentable {
    let picture: PreviewPicture
    @Binding var isReading: Bool

    private static let views = NSHashTable<TextView>.weakObjects()

    /// The text that is selected in a picture in the window.
    static func selectedText(in window: NSWindow) -> String? {
        views.allObjects.first { $0.window === window }?.selectedText
    }

    /// A drag selects from the character nearest to where it began to the one nearest to the pointer.
    final class TextView: NSView {
        var pictureID: String?
        var recognition: Task<Void, Never>?
        var copyFromMenu: CopyFromMenu?
        var page: RecognizedPage? {
            didSet { selection = nil }
        }
        private(set) var selection: (start: RecognizedPage.Place, end: RecognizedPage.Place)? {
            didSet { needsDisplay = true }
        }
        private var press: (place: RecognizedPage.Place, point: NSPoint)?
        /// How far a hand strays up or down while it moves along a line, in points. The lines of a screenshot are only
        /// a few points apart in the preview.
        private static let handDrift: CGFloat = 4
        /// How far the pointer slips in a click, in points.
        private static let clickSlip: CGFloat = 3

        override var isFlipped: Bool { true }

        var selectedText: String? {
            guard let page, let selection else { return nil }
            return page.parts(from: selection.start, to: selection.end).map(\.text).joined(separator: "\n")
        }

        /// A picture without text leaves all clicks to the preview.
        override func hitTest(_ point: NSPoint) -> NSView? {
            page?.lines.isEmpty == false ? super.hitTest(point) : nil
        }

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            let point = convert(event.locationInWindow, from: nil)
            selection = nil
            press = nil
            guard let page, let place = page.nearestCharacter(to: point, in: bounds.size) else { return }
            if event.clickCount == 1 || !page.isText(at: point, in: bounds.size) {
                press = (place, point)
            } else if event.clickCount == 2 {
                selection = page.word(at: place)
            } else {
                selection = (.init(line: place.line, character: 0), .init(line: place.line, character: page.lines[place.line].boxes.count - 1))
            }
        }

        override func mouseDragged(with event: NSEvent) {
            guard let page, let press else { return }
            var point = convert(event.locationInWindow, from: nil)
            guard selection != nil || hypot(point.x - press.point.x, point.y - press.point.y) >= Self.clickSlip else { return }
            let rise = point.y - press.point.y
            point.y = press.point.y + rise - min(max(rise, -Self.handDrift), Self.handDrift)
            guard let place = page.nearestCharacter(to: point, in: bounds.size) else { return }
            selection = (press.place, place)
        }

        override func menu(for event: NSEvent) -> NSMenu? {
            guard copyFromMenu != nil, selectedText != nil else { return super.menu(for: event) }
            let menu = NSMenu()
            menu.addItem(withTitle: String(localized: "拷贝"), action: #selector(copySelection), keyEquivalent: "").target = self
            return menu
        }

        @objc private func copySelection() {
            guard let selectedText, let copyFromMenu else { return }
            ClipboardService.shared.copyRecognizedText(selectedText, of: copyFromMenu.item, from: copyFromMenu.origin)
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeAlways, .inVisibleRect], owner: self))
        }

        override func mouseMoved(with event: NSEvent) {
            let isText = page?.isText(at: convert(event.locationInWindow, from: nil), in: bounds.size) == true
            (isText ? NSCursor.iBeam : .arrow).set()
        }

        override func draw(_ dirtyRect: NSRect) {
            guard let page, let selection else { return }
            NSColor.controlAccentColor.withAlphaComponent(0.3).setFill()
            for box in page.parts(from: selection.start, to: selection.end).map(\.box) {
                NSRect(
                    x: box.minX * bounds.width, y: box.minY * bounds.height, width: box.width * bounds.width, height: box.height * bounds.height
                ).fill(using: .sourceOver)
            }
        }
    }

    func makeNSView(context: Context) -> TextView {
        let view = TextView()
        Self.views.add(view)
        return view
    }

    func updateNSView(_ view: TextView, context: Context) {
        view.copyFromMenu = context.environment.copyFromMenu
        guard view.pictureID != picture.id else { return }
        view.pictureID = picture.id
        view.page = nil
        let (picture, isReading) = (picture, $isReading)
        let previous = view.recognition
        previous?.cancel()
        view.recognition = Task { [weak view] in
            // A recognition that has begun can't be stopped. Pictures that are passed by meanwhile are never read.
            await previous?.value
            guard !Task.isCancelled else { return }
            isReading.wrappedValue = true
            defer { isReading.wrappedValue = false }
            guard let source = await picture.source(), !Task.isCancelled else { return }
            let lines = await OCRService.shared.recognizeLines(in: source)
            guard !Task.isCancelled else { return }
            view?.page = RecognizedPage(lines)
        }
    }

    static func dismantleNSView(_ view: TextView, coordinator: ()) {
        view.recognition?.cancel()
    }
}
