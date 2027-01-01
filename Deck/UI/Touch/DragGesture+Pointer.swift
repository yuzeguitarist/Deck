// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

extension DragGesture {
    /// A drag with the mouse or the trackpad. A finger on the screen scrolls instead.
    static func pointer(minimumDistance: CGFloat, coordinateSpace: some CoordinateSpaceProtocol = .local) -> DragGesture {
        // Only the SDK of macOS 27 knows fingers.
        #if compiler(>=6.4)
        if #available(macOS 27.0, *) {
            return DragGesture(minimumDistance: minimumDistance, coordinateSpace: coordinateSpace, inputKinds: .all.subtracting(.directTouch))
        }
        #endif
        return DragGesture(minimumDistance: minimumDistance, coordinateSpace: coordinateSpace)
    }
}
