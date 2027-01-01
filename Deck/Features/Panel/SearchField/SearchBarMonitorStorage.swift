// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

/// Stores a weak reference to the search bar anchor and the click-outside monitor token.
final class SearchBarMonitorStorage {
    var clickOutsideMonitor: Any?
    var tapMonitor: TouchMonitor?
    weak var searchAnchor: NSView?
    weak var tagAnchor: NSView?
    var tagLocalRects: [NSRect] = []
}
