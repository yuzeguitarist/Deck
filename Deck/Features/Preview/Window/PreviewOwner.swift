// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI

/// What a preview belongs to: the panel or the Paste Stack. Each has a preview of its own, so neither can hide, move or
/// change that of the other.
protocol PreviewOwner: AnyObject {
    /// Whether the person types there. In the Paste Stack the keyboard stays with the app in front.
    var hasKeyboard: Bool { get }
    /// Where the preview stands beside the window. It is smaller than `size` where the screen has no room for that.
    func previewFrame(for size: CGSize, beside window: NSWindow) -> CGRect
    /// Where a text belongs that is copied out of the item.
    func copyOrigin(of item: ClipboardItem) -> ClipboardService.CopyOrigin
    /// Opens something in another app.
    func openElsewhere(_ open: @escaping () -> Void)
    func showQRCode(of url: URL)
}

extension EnvironmentValues {
    /// Whether a text marks what is searched in the panel.
    @Entry var marksPanelSearch = true
    /// Set where ⌘C belongs to another app, so that what is selected in a picture needs a menu to be copied.
    @Entry var copyFromMenu: CopyFromMenu?
}

struct CopyFromMenu: Equatable {
    let item: ClipboardItem
    let origin: ClipboardService.CopyOrigin
}
