// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import IOSurface
import QuartzCore
import SwiftUI

/// Renders a pooled BGRA8 `IOSurface` directly on a child `CALayer` without retaining a SwiftUI
/// `Image` or triggering `CABackingStoreUpdate_` / `CA::CG::AccelRenderer` GPU rasterization.
struct CardImageSurfaceView: NSViewRepresentable {
    let lease: CardSurfacePool.SurfaceLease?
    var expectedItemID: String? = nil

    func makeNSView(context: Context) -> CardImageSurfaceNSView {
        let view = CardImageSurfaceNSView()
        view.apply(lease: lease, expectedItemID: expectedItemID)
        return view
    }

    func updateNSView(_ nsView: CardImageSurfaceNSView, context: Context) {
        nsView.apply(lease: lease, expectedItemID: expectedItemID)
    }

    static func dismantleNSView(_ nsView: CardImageSurfaceNSView, coordinator: ()) {
        nsView.apply(lease: nil)
    }
}

final class CardImageSurfaceNSView: NSView {
    private let imageLayer = CALayer()
    private var currentLease: CardSurfacePool.SurfaceLease?
    private var displayedSlotID: Int = -1
    private var displayedGeneration: UInt64 = 0

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        setupLayers()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        wantsLayer = true
        setupLayers()
    }

    override var isOpaque: Bool { false }
    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }

    #if DEBUG
    var debugDisplayedSurface: IOSurfaceRef? {
        guard let contents = imageLayer.contents,
              CFGetTypeID(contents as CFTypeRef) == IOSurfaceGetTypeID() else {
            return nil
        }
        return (contents as! IOSurfaceRef)
    }

    var debugDisplayedLeaseItemID: String? {
        currentLease?.itemID
    }
    #endif

    /// Passive display surface: let clicks, drags, and context menus hit the enclosing card view.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private func setupLayers() {
        guard let root = layer else { return }
        root.contentsFormat = .RGBA8Uint
        root.drawsAsynchronously = false
        root.backgroundColor = NSColor.clear.cgColor
        root.isOpaque = false

        // The view is laid out after its card, outside the card's transaction. Without this Core
        // Animation grew the picture out of the corner it was first placed in.
        imageLayer.actions = Dictionary(
            uniqueKeysWithValues: ["bounds", "position", "contents", "contentsRect", "hidden", "opacity"].map { ($0, NSNull()) }
        )
        imageLayer.cornerRadius = Const.smallRadius
        imageLayer.cornerCurve = .continuous
        imageLayer.masksToBounds = true
        imageLayer.contentsGravity = .resize
        imageLayer.contentsFormat = .RGBA8Uint
        imageLayer.drawsAsynchronously = false
        imageLayer.backgroundColor = NSColor.clear.cgColor
        imageLayer.isOpaque = false
        imageLayer.minificationFilter = .linear
        imageLayer.magnificationFilter = .linear
        root.addSublayer(imageLayer)
    }

    override func layout() {
        super.layout()
        layoutImageLayer()
    }

    func apply(lease: CardSurfacePool.SurfaceLease?, expectedItemID: String? = nil) {
        let verifiedLease: CardSurfacePool.SurfaceLease?
        if let lease, let expectedItemID, lease.itemID != expectedItemID {
            verifiedLease = nil
        } else {
            verifiedLease = lease
        }
        currentLease = verifiedLease
        if verifiedLease == nil { imageLayer.removeAnimation(forKey: "fadeIn") }
        guard let lease = verifiedLease else {
            if displayedSlotID != -1 || imageLayer.contents != nil {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                imageLayer.contents = nil
                imageLayer.contentsRect = CGRect(x: 0, y: 0, width: 1, height: 1)
                CATransaction.commit()
                displayedSlotID = -1
                displayedGeneration = 0
            }
            return
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if displayedSlotID != lease.slotID || displayedGeneration != lease.generation {
            // Clear first when reusing the same IOSurface pointer so CoreAnimation registers the updated surface seed.
            if displayedSlotID == lease.slotID {
                imageLayer.contents = nil
            }
            imageLayer.contentsRect = lease.contentsRect
            imageLayer.contents = lease.surface
            displayedSlotID = lease.slotID
            displayedGeneration = lease.generation
        }
        layoutImageLayer()
        CATransaction.commit()
    }

    /// Where the picture of `lease` lies in a box of `size`.
    static func pictureFrame(of lease: CardSurfacePool.SurfaceLease, in size: CGSize) -> CGRect {
        let srcW = CGFloat(max(1, lease.contentWidth))
        let srcH = CGFloat(max(1, lease.contentHeight))
        let scale = min(size.width / srcW, size.height / srcH)
        let drawW = srcW * scale
        let drawH = srcH * scale
        return CGRect(x: (size.width - drawW) * 0.5, y: (size.height - drawH) * 0.5, width: drawW, height: drawH)
    }

    /// Fades in a picture that had to be read first. One that was ready is simply there.
    func fadeIn() {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        fade.duration = 0.14
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        imageLayer.add(fade, forKey: "fadeIn")
    }

    private func layoutImageLayer() {
        guard let lease = currentLease, bounds.width > 0, bounds.height > 0 else {
            imageLayer.frame = bounds
            return
        }
        imageLayer.frame = Self.pictureFrame(of: lease, in: bounds.size)
    }
}
