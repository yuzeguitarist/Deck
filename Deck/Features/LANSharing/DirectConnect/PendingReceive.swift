// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

struct PendingReceive: Identifiable {
    let id = UUID()
    let item: ClipboardItem
    let fromIP: String
    let fromName: String
    let preview: String
    let timestamp: Date
}
