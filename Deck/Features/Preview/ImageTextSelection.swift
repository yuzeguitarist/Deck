// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI
import VisionKit

/// Lets text in the image below it be selected with the pointer.
struct ImageTextSelection: NSViewRepresentable {
    let itemID: String
    let image: CGImage

    private static var analyzer: ImageAnalyzer?
    private static weak var current: ImageAnalysisOverlayView?

    /// Releases the shared VisionKit analyzer when the preview window tears down so ML models unload.
    static func releaseResources() {
        current?.analysis = nil
        current = nil
        analyzer = nil
    }

    private static func sharedAnalyzer() -> ImageAnalyzer {
        if let existing = analyzer {
            return existing
        }
        let created = ImageAnalyzer()
        analyzer = created
        return created
    }

    /// The text that is selected in the preview.
    static var selectedText: String? {
        guard let current, current.window?.isVisible == true, current.hasActiveTextSelection else { return nil }
        let text = current.selectedText
        return text.isEmpty ? nil : text
    }

    /// Leaves clicks beside text to the image, which zooms on a double click.
    final class ContainerView: NSView {
        let overlay = ImageAnalysisOverlayView()
        var analysis: Task<Void, Never>?
        /// The item and the size of the image its text was found in. A zoom keeps both and the selection.
        var analyzed: (itemID: String, pixels: Int)?

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            overlay.frame = bounds
            overlay.autoresizingMask = [.width, .height]
            overlay.preferredInteractionTypes = .textSelection
            overlay.isSupplementaryInterfaceHidden = true
            addSubview(overlay)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { nil }

        /// VisionKit counts the places in an image from its top left corner, though the overlay itself is not flipped.
        override var isFlipped: Bool { true }

        override func hitTest(_ point: NSPoint) -> NSView? {
            let location = convert(point, from: superview)
            guard overlay.hasActiveTextSelection || overlay.hasInteractiveItem(at: location) else { return nil }
            return super.hitTest(point)
        }
    }

    func makeNSView(context: Context) -> ContainerView {
        let view = ContainerView()
        Self.current = view.overlay
        return view
    }

    func updateNSView(_ view: ContainerView, context: Context) {
        let pixels = image.width * image.height
        guard ImageAnalyzer.isSupported else { return }
        if let analyzed = view.analyzed, analyzed.itemID == itemID, pixels <= analyzed.pixels * 2 { return }
        if view.analyzed?.itemID != itemID {
            view.overlay.analysis = nil
        }
        view.analyzed = (itemID, pixels)
        view.analysis?.cancel()
        let image = image
        view.analysis = Task { [weak view] in
            // The preview follows the selection, which may already be moving on.
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            let analyzer = Self.sharedAnalyzer()
            let analysis = try? await analyzer.analyze(
                image, orientation: .up, configuration: ImageAnalyzer.Configuration([.text])
            )
            guard !Task.isCancelled else { return }
            view?.overlay.analysis = analysis
        }
    }

    static func dismantleNSView(_ view: ContainerView, coordinator: ()) {
        view.analysis?.cancel()
    }
}
