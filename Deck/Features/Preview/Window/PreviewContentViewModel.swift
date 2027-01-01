// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

@Observable
final class PreviewContentViewModel {
    var item: ClipboardItem?
    /// What is seen of the preview, with the bar.
    var size = CGSize.zero
}
