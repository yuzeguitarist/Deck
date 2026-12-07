// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

/// The legacy settings shell lets SwiftUI manage the split view; AppKit still enforces the minimum window size.
final class LegacySettingsWindow: SettingsWindow, NSWindowDelegate {
    static let minimumFrameSize = NSSize(width: 700, height: 460)
    private weak var sidebarItem: NSSplitViewItem?
    private var collapseObservation: NSKeyValueObservation?
    private var sidebarSearchAccessory: NSViewController?

    func keepSidebarExpanded(_ item: NSSplitViewItem) {
        guard sidebarItem !== item else { return }
        sidebarItem = item
        // Keep observing even if the sidebar subtree is removed while collapsed.
        collapseObservation = item.observe(\.isCollapsed, options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.async { [weak self] in
                guard let item = self?.sidebarItem, item.isCollapsed else { return }
                item.isCollapsed = false
            }
        }
        if #available(macOS 26.0, *) {
            let accessory = LegacySettingsSearchAccessory()
            sidebarSearchAccessory = accessory
            item.addTopAlignedAccessoryViewController(accessory)
        }
    }

    override var minSize: NSSize {
        get { Self.clampedSize(super.minSize) }
        set { super.minSize = Self.clampedSize(newValue) }
    }

    override func setFrame(_ frameRect: NSRect, display flag: Bool) {
        var boundedFrame = frameRect
        boundedFrame.size = Self.clampedSize(frameRect.size)
        boundedFrame.origin.y = frameRect.maxY - boundedFrame.height
        super.setFrame(boundedFrame, display: flag)
    }

    func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
        Self.clampedSize(frameSize)
    }

    private static func clampedSize(_ size: NSSize) -> NSSize {
        NSSize(
            width: max(size.width, minimumFrameSize.width),
            height: max(size.height, minimumFrameSize.height)
        )
    }
}
