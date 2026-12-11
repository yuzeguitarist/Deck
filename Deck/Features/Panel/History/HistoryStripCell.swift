// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Observation
import SwiftUI

/// One generic SwiftUI place of the history strip (used by `HistoryStripCheck` and the survey card).
/// Only the card itself takes the pointer; its shadow and the spacing do not.
final class HistoryStripCell: NSHostingView<HistoryStripCellContent> {
    /// The card inside the cell, where clicks count.
    var cardRect: NSRect = .zero

    convenience init() {
        self.init(rootView: HistoryStripCellContent(card: HistoryStripCellContent.Card()))
        sizingOptions = []
        safeAreaRegions = []
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.drawsAsynchronously = false
    }

    /// Shows `card`. Inside `withTransaction`, SwiftUI animates the change as the stack did.
    func show(_ card: AnyView) {
        rootView.card.view = card
    }

    /// Lets go of the card. Its view disappears, as a card that scrolls out of a lazy stack does.
    func retire() {
        rootView.card.view = AnyView(EmptyView())
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let superview, cardRect.contains(convert(point, from: superview)) else { return nil }
        return super.hitTest(point)
    }
}

/// What a generic cell of the history strip draws.
struct HistoryStripCellContent: View {
    @Observable
    final class Card {
        var view = AnyView(EmptyView())
    }

    let card: Card

    var body: some View {
        card.view
            // A slot that narrows keeps its leading edge, as it did in the stack.
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

// MARK: - Recycled Clipboard Card Cell (Zero Graph Teardown + Lazy NSMenu)

/// Mutable slot backing one recycled horizontal `ClipItemCardView`.
///
/// Recycling mutates these properties in place without tearing down the SwiftUI AttributeGraph
/// or rebuilding `NSHostingView`. Context menus are constructed lazily in `menu(for:)` only
/// when the user right-clicks.
@Observable
final class HistoryStripCardSlot {
    var item: ClipboardItem?
    var cardSize: CGFloat = Const.cardSize
    var trailingSpacing: CGFloat = Const.cardSpace
    var isSelected: Bool = false
    var quickPasteNumber: Int?
    var selectionNumber: Int?
    var isBlurred: Bool = false
    var isFading: Bool = false
    var isWidthCollapsing: Bool = false
    var isPreviewActive: Bool = false
    var dwellGeneration: UInt64 = 0
    var isActive: Bool = false
    var titleEditTrigger: Int = 0
    var warmSurfaceLease: CardSurfacePool.SurfaceLease?

    @ObservationIgnored var onTap: ((ClipboardItem) -> Void)?
    @ObservationIgnored var onTogglePreview: ((ClipboardItem.ID?) -> Void)?
    @ObservationIgnored var onDelete: ((ClipboardItem) -> Void)?

    @ObservationIgnored var cardIdentity: ObjectIdentifier {
        ObjectIdentifier(self)
    }
}

/// Recycled AppKit host for one clipboard card in the horizontal strip.
final class HistoryStripCardCell: NSHostingView<HistoryStripCardCellRoot> {
    let slot: HistoryStripCardSlot
    var cardRect: NSRect = .zero

    init() {
        let slot = HistoryStripCardSlot()
        self.slot = slot
        super.init(rootView: HistoryStripCardCellRoot(slot: slot))
        sizingOptions = []
        safeAreaRegions = []
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.drawsAsynchronously = false
    }

    @available(*, unavailable)
    @MainActor required dynamic init?(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @available(*, unavailable)
    @MainActor required init(rootView: HistoryStripCardCellRoot) {
        fatalError("init(rootView:) has not been implemented")
    }

    func configure(
        item: ClipboardItem,
        cardSize: CGFloat,
        trailingSpacing: CGFloat,
        isSelected: Bool,
        quickPasteNumber: Int?,
        selectionNumber: Int?,
        isBlurred: Bool,
        isFading: Bool,
        isWidthCollapsing: Bool,
        isPreviewActive: Bool,
        dwellGeneration: UInt64,
        backingScale: CGFloat,
        onTap: @escaping (ClipboardItem) -> Void,
        onTogglePreview: @escaping (ClipboardItem.ID?) -> Void,
        onDelete: @escaping (ClipboardItem) -> Void
    ) {
        let itemChanged = slot.item !== item
        if itemChanged {
            CardSurfacePool.shared.unbind(cardID: slot.cardIdentity)
            if item.itemType == .image {
                let bounds = Self.imagePixelBounds(cardSize: cardSize, scale: backingScale)
                slot.warmSurfaceLease = CardSurfacePool.shared.lookupWarmSurface(
                    for: item.uniqueId,
                    cardID: slot.cardIdentity,
                    targetPixelSize: bounds
                )
            } else {
                slot.warmSurfaceLease = nil
            }
            slot.item = item
        } else if !slot.isActive, item.itemType == .image, slot.warmSurfaceLease == nil {
            let bounds = Self.imagePixelBounds(cardSize: cardSize, scale: backingScale)
            slot.warmSurfaceLease = CardSurfacePool.shared.lookupWarmSurface(
                for: item.uniqueId,
                cardID: slot.cardIdentity,
                targetPixelSize: bounds
            )
        }

        if slot.cardSize != cardSize { slot.cardSize = cardSize }
        if slot.trailingSpacing != trailingSpacing { slot.trailingSpacing = trailingSpacing }
        if slot.isSelected != isSelected { slot.isSelected = isSelected }
        if slot.quickPasteNumber != quickPasteNumber { slot.quickPasteNumber = quickPasteNumber }
        if slot.selectionNumber != selectionNumber { slot.selectionNumber = selectionNumber }
        if slot.isBlurred != isBlurred { slot.isBlurred = isBlurred }
        if slot.isFading != isFading { slot.isFading = isFading }
        if slot.isWidthCollapsing != isWidthCollapsing { slot.isWidthCollapsing = isWidthCollapsing }
        if slot.isPreviewActive != isPreviewActive { slot.isPreviewActive = isPreviewActive }
        if slot.dwellGeneration != dwellGeneration { slot.dwellGeneration = dwellGeneration }
        if !slot.isActive { slot.isActive = true }

        slot.onTap = onTap
        slot.onTogglePreview = onTogglePreview
        slot.onDelete = onDelete
    }

    /// Marks the cell inactive and unbinds its IOSurface slot without tearing down its SwiftUI graph.
    func retireToPool() {
        CardSurfacePool.shared.unbind(cardID: slot.cardIdentity)
        if slot.warmSurfaceLease != nil { slot.warmSurfaceLease = nil }
        if slot.isActive { slot.isActive = false }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let superview, cardRect.contains(convert(point, from: superview)) else { return nil }
        return super.hitTest(point)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard slot.isActive, let item = slot.item,
              !slot.isBlurred, !slot.isFading, !slot.isWidthCollapsing else {
            return nil
        }
        let point = convert(event.locationInWindow, from: nil)
        guard cardRect.contains(point) else { return nil }
        let onDelete = slot.onDelete
        let onTogglePreview = slot.onTogglePreview
        return ClipItemNativeContextMenu.makeMenu(
            for: .init(
                item: item,
                isMultiSelected: slot.selectionNumber != nil,
                onStartTitleEditing: { [weak self] in
                    self?.slot.titleEditTrigger &+= 1
                },
                onTogglePreview: {
                    onTogglePreview?(item.id)
                },
                onDelete: {
                    onDelete?(item)
                }
            )
        )
    }

    private static func imagePixelBounds(cardSize: CGFloat, scale: CGFloat) -> CGSize {
        let previewWidth = cardSize - 2 * Const.space8
        let previewHeight = cardSize - Const.cardHeaderSize - 3 * Const.space4
        let pixelStep: CGFloat = 32
        func bucketed(_ points: CGFloat) -> CGFloat {
            max(1, (points * scale / pixelStep).rounded(.up)) * pixelStep
        }
        return CGSize(width: bucketed(previewWidth), height: bucketed(previewHeight))
    }
}

struct HistoryStripCardCellRoot: View {
    let slot: HistoryStripCardSlot

    var body: some View {
        Group {
            if let item = slot.item {
                let previewBinding = Binding<Bool>(
                    get: { slot.isPreviewActive },
                    set: { _ in slot.onTogglePreview?(item.id) }
                )
                HorizontalCardRemovalSlot(
                    cardWidth: slot.cardSize,
                    trailingSpacing: slot.trailingSpacing,
                    isBlurred: slot.isBlurred,
                    isFading: slot.isFading,
                    isWidthCollapsing: slot.isWidthCollapsing
                ) {
                    ClipItemCardView(
                        item: item,
                        isSelected: slot.isSelected,
                        showPreview: previewBinding,
                        cardSize: slot.cardSize,
                        isHorizontalLayout: true,
                        quickPasteNumber: slot.quickPasteNumber,
                        selectionNumber: slot.selectionNumber,
                        dwellGeneration: slot.dwellGeneration,
                        isSlotActive: slot.isActive,
                        useNativeContextMenu: true,
                        titleEditTrigger: slot.titleEditTrigger,
                        externalSurfaceID: slot.cardIdentity,
                        warmSurfaceLease: slot.warmSurfaceLease,
                        onDelete: { slot.onDelete?(item) }
                    )
                    .onTapGesture {
                        guard !slot.isBlurred, !slot.isFading, !slot.isWidthCollapsing else { return }
                        slot.onTap?(item)
                    }
                }
                .padding(HistoryStripView.margin)
            } else {
                Color.clear
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}
