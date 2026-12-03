// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Combine
import SwiftUI

final class DeckContextMenu: NSMenu {
    var retainedTargets: [AnyObject] = []

    nonisolated override init(title: String) {
        super.init(title: title)
    }

    @available(*, unavailable)
    nonisolated required init(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}
