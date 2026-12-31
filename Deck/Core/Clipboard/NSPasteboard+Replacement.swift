// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

extension NSPasteboard {
    /// Only replace the copy that was inspected. Never restore over somebody else's later copy.
    @MainActor
    func replaceItem(ifUnchangedSince revision: Int, with replacement: NSPasteboardItem, backup: NSPasteboardItem) -> Int? {
        guard changeCount == revision else { return nil }
        let writeCount = clearContents()
        guard changeCount == writeCount else { return nil }
        if writeObjects([replacement]) {
            return changeCount == writeCount ? writeCount : nil
        }
        if changeCount == writeCount {
            _ = writeObjects([backup])
        }
        return nil
    }
}
