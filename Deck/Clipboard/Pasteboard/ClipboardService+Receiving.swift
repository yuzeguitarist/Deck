// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

// The clipboard holds what was copied last on any of the person's devices.
extension ClipboardService {
    /// Counts what the pasteboard holds as copied now, unless Deck knows it already.
    func noteContents(_ count: Int) {
        if contents.changeCount != count { contents = (count, .now) }
    }

    /// Takes what another device copied, for the next paste in any app. What was copied later stays on the clipboard,
    /// whichever device it is from.
    func receive(_ item: ClipboardItem, copied: Date) {
        if let received, received.copied > copied { return }
        received = (item, copied)
        // Deck first looks at what was copied here meanwhile.
        Task { await checkForChanges() }
    }

    func placeReceived() {
        // Touching the pasteboard now would wait for the device that is asked.
        guard let received, universalClipboardFetch?.state != .underWay else { return }
        self.received = nil
        let (item, copied) = received
        guard !isPaused, !isHandedOver, item.isSearchTextComplete,
              pasteboard.changeCount == contents.changeCount, copied >= contents.copied else { return }
        guard !isOnPasteboard(item) else {
            contents.copied = copied
            return
        }
        var revision: Int?
        let asCopied = SmartPasteDecision(forcePlainText: false, shouldSanitize: false, sanitizedData: nil)
        let isWritten = writeContent(of: item, as: asCopied) {
            // Other devices sync it themselves. Handing it on would take the place of their own copy.
            revision = pasteboard.prepareForNewContents(with: .currentHostOnly)
        }
        guard isWritten, let revision, markPasteboardWrite(startedAt: revision) else { return }
        lastPastedItem = nil
        lastPastedChangeCount = revision
        changeCount = revision
        contents.copied = copied
    }

    /// Whether the pasteboard has all that the item would bring. A phone that got a copy of this Mac through Universal
    /// Clipboard saves it with fewer formats and sends it back.
    private func isOnPasteboard(_ item: ClipboardItem) -> Bool {
        guard !isWaitingForUniversalClipboard(pasteboard) else { return false }
        func has(_ type: PasteboardType, _ data: Data?) -> Bool { data.map { $0 == pasteboard.data(forType: type) } ?? false }
        guard let representations = item.resolvedRepresentationData().flatMap(ClipboardRepresentations.decode) else {
            return has(item.pasteboardType, item.resolvedData())
        }
        return representations.entries.allSatisfy { has(PasteboardType($0.type), $0.data ?? item.resolvedData()) }
    }
}
