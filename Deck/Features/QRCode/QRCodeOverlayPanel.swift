// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

final class QRCodeOverlayPanel: NSPanel {
    let takesKeyboard: Bool

    init(contentRect: NSRect, takesKeyboard: Bool) {
        self.takesKeyboard = takesKeyboard
        super.init(
            contentRect: contentRect, styleMask: takesKeyboard ? [.borderless] : [.borderless, .nonactivatingPanel], backing: .buffered, defer: false
        )
    }

    override var canBecomeKey: Bool { takesKeyboard }
    override var canBecomeMain: Bool { takesKeyboard }
}
