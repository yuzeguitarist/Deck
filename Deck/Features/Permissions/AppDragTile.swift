// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI

/// Deck as something to drag into a list of apps.
struct AppDragTile<Label: View>: NSViewRepresentable {
    @Binding var isDragging: Bool
    /// Another app took it.
    let onDrop: () -> Void
    @ViewBuilder let label: Label

    func makeNSView(context: Context) -> AppDragView {
        let view = AppDragView()
        let host = NSHostingView(rootView: AnyView(label))
        host.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(host)
        NSLayoutConstraint.activate([
            host.leadingAnchor.constraint(equalTo: view.leadingAnchor), host.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            host.topAnchor.constraint(equalTo: view.topAnchor), host.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        view.host = host
        return view
    }

    func updateNSView(_ view: AppDragView, context: Context) {
        view.host?.rootView = AnyView(label)
        view.onDragging = { isDragging = $0 }
        view.onDrop = onDrop
    }
}

final class AppDragView: NSView, NSDraggingSource {
    private static let iconSize: CGFloat = 48

    fileprivate var host: NSHostingView<AnyView>?
    fileprivate var onDragging: (Bool) -> Void = { _ in }
    fileprivate var onDrop: () -> Void = {}
    private var pressed: NSEvent?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override var mouseDownCanMoveWindow: Bool { false }

    /// The label only shows the tile; the mouse is for the drag.
    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .openHand)
    }

    override func mouseDown(with event: NSEvent) {
        pressed = event
    }

    override func mouseUp(with event: NSEvent) {
        pressed = nil
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = pressed, hypot(event.locationInWindow.x - start.locationInWindow.x, event.locationInWindow.y - start.locationInWindow.y) > 3 else { return }
        pressed = nil
        let item = NSDraggingItem(pasteboardWriter: Bundle.main.bundleURL as NSURL)
        let center = convert(event.locationInWindow, from: nil)
        item.setDraggingFrame(
            NSRect(x: center.x - Self.iconSize / 2, y: center.y - Self.iconSize / 2, width: Self.iconSize, height: Self.iconSize),
            contents: NSApp.applicationIconImage
        )
        beginDraggingSession(with: [item], event: start, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? [.copy, .link, .generic] : []
    }

    func draggingSession(_ session: NSDraggingSession, willBeginAt screenPoint: NSPoint) {
        onDragging(true)
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        onDragging(false)
        if operation != [] { onDrop() }
    }
}
