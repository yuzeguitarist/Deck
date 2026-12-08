// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

/// Holds a part of the chat window. A button in it works at the first click, also when another app is
/// in front: the window floats over it.
final class AIChatHostingView<Content: View>: NSHostingView<Content> {
    required init(rootView: Content) {
        super.init(rootView: rootView)
        // The window decides how large its parts are.
        sizingOptions = []
    }

    @available(*, unavailable)
    @MainActor @preconcurrency required dynamic init?(coder: NSCoder) {
        return nil
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
