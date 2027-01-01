// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI

/// Precomputed immutable row payload snapshot cached by `entry.id` so 120Hz HUD updates never
/// re-split clipboard preview strings or query file icons for unchanged rows.
struct PasteQueueHUDRowSnapshot: Identifiable, Equatable {
    let entry: PasteStackEntry<ClipboardItem>
    let position: Int
    let primaryText: String
    let fileIcon: NSImage?

    var id: UUID { entry.id }

    static func == (lhs: PasteQueueHUDRowSnapshot, rhs: PasteQueueHUDRowSnapshot) -> Bool {
        lhs.entry.id == rhs.entry.id
            && lhs.position == rhs.position
            && lhs.entry.isEphemeral == rhs.entry.isEphemeral
            && lhs.primaryText == rhs.primaryText
    }
}

/// Stable reference callback bridge so `PasteQueueHUDRowView` conforms to `Equatable` without per-render closures.
@MainActor
final class PasteQueueHUDRowActions {
    var onPaste: (UUID) -> Void
    var onRemove: (UUID) -> Void
    /// Where the pointer is while it is on the row, and nil when it leaves.
    var onPointer: (UUID, CGPoint?) -> Void

    init(
        onPaste: @escaping (UUID) -> Void,
        onRemove: @escaping (UUID) -> Void,
        onPointer: @escaping (UUID, CGPoint?) -> Void
    ) {
        self.onPaste = onPaste
        self.onRemove = onRemove
        self.onPointer = onPointer
    }
}

/// Coarse HUD layout mode without item count so `band` and `footer` hosting views do not
/// re-evaluate SwiftUI `body` on every item count increment/decrement.
enum PasteQueueHUDChromeMode: Equatable {
    case emptyReady
    case populated
    case completedDone
}

/// Snapshot view model driving `PasteQueueHUDView` without observing `PasteQueueService.shared` in SwiftUI `body`.
@Observable
final class PasteQueueHUDViewModel {
    var entries: [PasteStackEntry<ClipboardItem>] = []
    var rowSnapshots: [PasteQueueHUDRowSnapshot] = []
    var entryIDs: [UUID] = []
    var chromeMode: PasteQueueHUDChromeMode = .emptyReady
    var isCollectingCopies: Bool = false
    var order: PasteStackOrder = .oldestFirst
    var forcePlainText: Bool = false
    var canUndoLastPaste: Bool = false
    var canPasteAllText: Bool = false
    var footerToast: PasteQueueFooterToast?
    var isShowingDoneConfirmation: Bool = false
    var lastArrivalEntryID: UUID?
    var lastArrivalIsUndo: Bool = false
    var coalescePulseEntryID: UUID?
    var coalescePulseEpoch: Int = 0
    var listPinAlignment: Alignment = .top
    var lastRemovedViaDiscard: Bool = false
    var isRapidFire: Bool = false
    var openEpoch: Int = 0
    var activeShortcutText: String = ""
    var queueShortcutText: String = ""
    var isInterceptingCmdV: Bool = false
    var isHUDHovered: Bool = false

    var displayState: PasteQueueHUDDisplayState {
        if isShowingDoneConfirmation {
            return .completedDone
        }
        if !entries.isEmpty {
            return .items(count: entries.count)
        }
        return .emptyReady
    }

    /// Synchronously releases all `ClipboardItem` references and transient state from RAM.
    func clearImmediately() {
        entries.removeAll()
        rowSnapshots.removeAll()
        entryIDs.removeAll()
        footerToast = nil
        isShowingDoneConfirmation = false
        lastArrivalEntryID = nil
        lastArrivalIsUndo = false
        coalescePulseEntryID = nil
        canUndoLastPaste = false
        canPasteAllText = false
        lastRemovedViaDiscard = false
        isRapidFire = false
        isHUDHovered = false
        chromeMode = .emptyReady
    }
}

// MARK: - Zone-Local Interactive Rect Preference Keys

enum PasteQueueHUDInteractiveZone {
    case header
    case footer
    case ready

    var coordinateSpaceName: String {
        switch self {
        case .header: return PasteQueueHUDView.headerSpace
        case .footer: return PasteQueueHUDView.footerSpace
        case .ready: return PasteQueueHUDView.readySpace
        }
    }
}

struct PasteQueueHUDHeaderRectsKey: PreferenceKey {
    static var defaultValue: [CGRect] { [] }
    static func reduce(value: inout [CGRect], nextValue: () -> [CGRect]) {
        value.append(contentsOf: nextValue())
    }
}

struct PasteQueueHUDFooterRectsKey: PreferenceKey {
    static var defaultValue: [CGRect] { [] }
    static func reduce(value: inout [CGRect], nextValue: () -> [CGRect]) {
        value.append(contentsOf: nextValue())
    }
}

struct PasteQueueHUDReadyRectsKey: PreferenceKey {
    static var defaultValue: [CGRect] { [] }
    static func reduce(value: inout [CGRect], nextValue: () -> [CGRect]) {
        value.append(contentsOf: nextValue())
    }
}
