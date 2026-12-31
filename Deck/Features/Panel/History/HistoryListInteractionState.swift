// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import AppKit

/// Interaction state that does not affect UI rendering but must outlive body evaluations.
/// Kept in @State, these fields would make body recompute on every wheel/key event and drop frames.
final class HistoryListInteractionState {
    var previewUpdateTask: Task<Void, Never>?
    var deferredPreviewSelectionId: ClipboardItem.ID?
    var lastPreviewCommitTime: TimeInterval = 0
    var lastSelectionWasRepeating: Bool = false
    var lastTapId: ClipboardItem.ID?
    /// The panel selects the first item by itself. A ⌘-click then starts a selection instead of adding to it.
    var isSelectionAutomatic = true
    /// Where a range with ⇧ starts, and the items that were selected before that.
    var markAnchor: Int64?
    var marksBeforeAnchor: [Int64] = []
    var marksBeforeTap: [Int64] = []
    var lastTapTime: TimeInterval = 0
    var scrollMonitor: Any?
    var routedScrollRemainder: CGFloat = 0
    var lastRoutedScrollTimestamp: TimeInterval?
    var lastPayloadEvictionPublication: UInt64 = 0
    var lastPayloadEvictionLower: Int?
    weak var historyScrollView: NSScrollView?
    /// The AppKit strip of the horizontal layout, which scrolls to a card itself.
    weak var historyStrip: HistoryStripView?
    /// The AppKit recycled strip of the vertical layout, which scrolls to a row itself.
    weak var verticalStrip: VerticalHistoryStripView?
    var scrollTask: Task<Void, Never>?
    var pendingSearchScroll: (publication: UInt64, id: Int64, token: Int)?
    var listJumpTask: Task<Void, Never>?
    var previousPageLoadTask: Task<Void, Never>?
    var appliedSearchPublication: UInt64 = 0
    var pendingSelectionScrollDelay: TimeInterval?
    var lastVimKeyCode: UInt16 = 0
    var lastVimKeyTime: Date = .distantPast
    /// Only this selection has already been positioned by the edit or a pointer gesture.
    var positionedSelectionID: Int64?
    var restoredSelection: HistoryEdit?
    var lastVisibleRange: ClosedRange<Int>?

    func resetRoutedScroll() {
        routedScrollRemainder = 0
        lastRoutedScrollTimestamp = nil
    }
}
