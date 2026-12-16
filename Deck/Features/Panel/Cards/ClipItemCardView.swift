// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

struct ClipItemCardView: View {
    final class SurfaceIdentity {}

    struct AssetTaskID: Equatable {
        let itemID: String
        let imagePixelBounds: CGSize?
        let dwellGeneration: UInt64
        let isActive: Bool
    }

    @Bindable var item: ClipboardItem
    let isSelected: Bool
    @Binding var showPreview: Bool
    let cardSize: CGFloat
    let isHorizontalLayout: Bool
    let quickPasteNumber: Int?
    let selectionNumber: Int?
    let dwellGeneration: UInt64
    let isSlotActive: Bool
    let useNativeContextMenu: Bool
    let titleEditTrigger: Int
    let externalSurfaceID: ObjectIdentifier?
    let warmSurfaceLease: CardSurfacePool.SurfaceLease?
    var onDelete: (() -> Void)?
    @AppStorage(PrefKey.instantCalculation.rawValue, store: DeckUserDefaults.storage) var instantCalculationEnabled = DeckUserDefaults.instantCalculation

    @State var vm = DeckViewModel.shared
    @State var pasteQueue = PasteQueueService.shared
    @State var minuteClock = PanelMinuteClock.shared
    @State var contextMenuID = UUID()
    @State var isEditingTitle = false
    @State var titleDraft = ""
    @State var titleFieldFocused = false
    @State var fallbackSurfaceIdentity = SurfaceIdentity()
    @Environment(\.colorScheme) var colorScheme
    @Environment(\.displayScale) var displayScale

    // Thumbnail (pooled BGRA8 IOSurface rendered on CPU; zero retained CGImage or CA duplicate copy)
    @State var imageBindingGeneration: UInt64 = 0
    @State var imageSurfaceLease: CardSurfacePool.SurfaceLease?
    @State var imageSurfaceRequestSize: CGSize?
    @State var imageThumbnailLoadID: UUID?
    @State var imageDimensionText: String?
    @State var imageStateItemID: String?

    // Image file size (computed asynchronously)
    @State var imageFileSizeText: String?
    @State var isImageFileSizeLoading: Bool = false

    // Base64 image thumbnail (loaded only when text/code is detected to be a base64 image)
    @State var base64Thumbnail: CGImage?
    @State var base64StateItemID: String?
    @State var didAttemptBase64Decode: Bool = false
    @State var isBase64ThumbnailLoading: Bool = false

    // Async smart-analysis state
    @State var smartState = SmartContentState()
    @State var smartStateItemID: String?

    var effectiveSurfaceCardID: ObjectIdentifier {
        externalSurfaceID ?? ObjectIdentifier(fallbackSurfaceIdentity)
    }

    var activeImageSurfaceLease: CardSurfacePool.SurfaceLease? {
        if imageStateItemID == item.uniqueId, let lease = imageSurfaceLease, lease.itemID == item.uniqueId {
            return lease
        }
        if let warm = warmSurfaceLease, warm.itemID == item.uniqueId {
            return warm
        }
        return nil
    }

    var smartTaskID: SmartAnalysisTaskKey {
        item.smartAnalysisTaskKey(instantCalculationEnabled: instantCalculationEnabled)
    }

    func shouldRunCardAssetPrefetchTask(imagePixelBounds: CGSize?) -> Bool {
        guard !item.isUnsupported, !item.isMissingFile else { return false }

        switch item.itemType {
        case .image:
            guard let imagePixelBounds else { return false }
            return imageStateItemID != item.uniqueId ||
                !hasImageThumbnail(fitting: imagePixelBounds) ||
                imageFileSizeText == nil
        case .text, .code:
            return base64StateItemID != item.uniqueId ||
                (!didAttemptBase64Decode && !isBase64ThumbnailLoading)
        default:
            return false
        }
    }

    var shouldRunSmartAnalysisTask: Bool {
        guard !item.listText.isEmpty else { return false }

        switch item.itemType {
        case .text, .richText:
            return true
        default:
            return false
        }
    }

    /// Whether the "Ask AI" context menu item should be shown.
    func canAskAI(hasOCRText: Bool) -> Bool {
        switch item.itemType {
        case .text, .url, .code, .color:
            return true
        case .image:
            return hasOCRText
        default:
            return false
        }
    }

    var effectiveCardSize: CGFloat {
        isHorizontalLayout ? cardSize : Const.cardSize
    }

    /// Scale factor relative to the reference card size.
    var cardScale: CGFloat {
        effectiveCardSize / Const.cardSize
    }

    var contentFontIncrease: CGFloat {
        guard isHorizontalLayout else { return 0 }
        return 2 + min(max(cardScale - 1, 0) * 3, 2)
    }

    var titleFontSize: CGFloat {
        15 + contentFontIncrease / 2
    }

    var effectiveHeaderHeight: CGFloat {
        Const.cardHeaderSize * cardScale
    }

    var headerAppIconSize: CGFloat {
        min(Const.cardAppIconSize, max(Const.appIconSize, effectiveHeaderHeight - 12))
    }

    var textPrefixLength: Int {
        Int(400 * cardScale)
    }

    var markdownCardPrefixLength: Int {
        Int(1_400 * cardScale)
    }

    var codePrefixLength: Int {
        Int(600 * cardScale)
    }

    var textLineLimit: Int {
        Int(6 * cardScale * 1.5)
    }

    var codeLineLimit: Int {
        Int(8 * cardScale * 1.5)
    }

    struct CardShadow {
        let opacity: Double
        let radius: CGFloat
        let y: CGFloat
    }

    var horizontalCardShadows: [CardShadow] {
        isHorizontalLayout ? Self.cardShadows(isDark: colorScheme == .dark) : []
    }

    static func cardShadows(isDark: Bool) -> [CardShadow] {
        guard #available(macOS 26.0, *) else {
            return [CardShadow(opacity: 0.10, radius: 2, y: -1)]
        }
        return [
            // Tight contact shadow: marks the card's edge without drawing a stroke.
            CardShadow(opacity: isDark ? 0.50 : 0.12, radius: isDark ? 1 : 0.75, y: isDark ? 0 : 0.5),
            // Soft ambient shadow: lifts the card off the glass panel.
            CardShadow(opacity: isDark ? 0.40 : 0.14, radius: 14, y: 5)
        ]
    }

    init(
        item: ClipboardItem,
        isSelected: Bool,
        showPreview: Binding<Bool>,
        cardSize: CGFloat = Const.cardSize,
        isHorizontalLayout: Bool = false,
        quickPasteNumber: Int? = nil,
        selectionNumber: Int? = nil,
        dwellGeneration: UInt64 = 0,
        isSlotActive: Bool = true,
        useNativeContextMenu: Bool = false,
        titleEditTrigger: Int = 0,
        externalSurfaceID: ObjectIdentifier? = nil,
        warmSurfaceLease: CardSurfacePool.SurfaceLease? = nil,
        onDelete: (() -> Void)? = nil
    ) {
        self.item = item
        self.isSelected = isSelected
        self._showPreview = showPreview
        self.cardSize = cardSize
        self.isHorizontalLayout = isHorizontalLayout
        self.quickPasteNumber = quickPasteNumber
        self.selectionNumber = selectionNumber
        self.dwellGeneration = dwellGeneration
        self.isSlotActive = isSlotActive
        self.useNativeContextMenu = useNativeContextMenu
        self.titleEditTrigger = titleEditTrigger
        self.externalSurfaceID = externalSurfaceID
        self.warmSurfaceLease = warmSurfaceLease
        self.onDelete = onDelete
    }

    @ViewBuilder
    var body: some View {
        let interactiveCard = cardBody
            .onDrag {
                createDragItemProvider()
            }
            .onChange(of: item.uniqueId) { _, _ in
                if isEditingTitle {
                    titleDraft = item.displayTitle ?? ""
                    isEditingTitle = false
                    titleFieldFocused = false
                    vm.isEditingItemTitle = false
                }
            }
            .onChange(of: titleEditTrigger) { _, _ in
                if isSlotActive {
                    startTitleEditing()
                }
            }
            .onChange(of: vm.titleEditingResetToken) { _, _ in
                if isEditingTitle {
                    titleDraft = item.displayTitle ?? ""
                    isEditingTitle = false
                    titleFieldFocused = false
                }
                vm.isEditingItemTitle = false
            }
            .onDisappear {
                imageBindingGeneration &+= 1
                imageStateItemID = nil
                imageThumbnailLoadID = nil
                imageSurfaceLease = nil
                imageSurfaceRequestSize = nil
                CardSurfacePool.shared.unbind(cardID: effectiveSurfaceCardID)
                if isEditingTitle {
                    titleDraft = item.displayTitle ?? ""
                    isEditingTitle = false
                    titleFieldFocused = false
                    vm.isEditingItemTitle = false
                }
            }

        if useNativeContextMenu {
            interactiveCard
        } else {
            interactiveCard
                .contextMenu {
                    if selectionNumber != nil {
                        ClipItemSelectionMenu(item: item, onDelete: onDelete)
                    } else {
                        contextMenuContent(hasOCRText: item.hasOCRTextForImage)
                    }
                }
                .id(contextMenuID)
                .onChange(of: item.searchTextVersion) { _, _ in
                    contextMenuID = UUID()
                }
        }
    }

    var cardBody: some View {
        VStack(spacing: 0) {
            cardHeader
            
            cardContent
        }
        .frame(width: effectiveCardSize, height: effectiveCardSize)
        .clipShape(RoundedRectangle(cornerRadius: Const.radius, style: .continuous))
        .background {
            // Shadows are cast by a plain shape under the card, not by the card's content.
            ZStack {
                ForEach(Array(horizontalCardShadows.enumerated()), id: \.offset) { _, shadow in
                    RoundedRectangle(cornerRadius: Const.radius, style: .continuous)
                        .fill(Const.cardContentBackground)
                        .shadow(color: .black.opacity(shadow.opacity), radius: shadow.radius, x: 0, y: shadow.y)
                }
            }
        }
        .overlay {
            if isSelected {
                RoundedRectangle(cornerRadius: Const.radius, style: .continuous)
                    .strokeBorder(
                        Const.selectionBorderColor,
                        lineWidth: 2
                    )
            }
        }
        .selectionBadge(selectionNumber, alignment: .bottomTrailing, padding: EdgeInsets(top: 0, leading: 0, bottom: 8, trailing: 10))
        .overlay(alignment: .bottomTrailing) {
            if selectionNumber == nil, let quickPasteNumber {
                QuickPasteBadgeView(number: quickPasteNumber)
                    .padding(.trailing, 4)
                    .padding(.bottom, 7)
            }
        }
        .zIndex(quickPasteNumber == nil && selectionNumber == nil ? 0 : 1)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityValue(selectionNumber.map { String(format: NSLocalizedString("已选第 %lld 项", comment: "VoiceOver: the place of an item among the selected ones"), Int64($0)) } ?? "")
    }

}

#Preview {
    HStack(spacing: 20) {
        ClipItemCardView(
            item: ClipboardItem(
                pasteboardType: .string,
                data: "Hello World".data(using: .utf8)!,
                previewData: nil,
                timestamp: Int64(Date().timeIntervalSince1970),
                appPath: "/Applications/Safari.app",
                appName: "Safari",
                searchText: "Hello World",
                contentLength: 11,
                tagId: -1
            ),
            isSelected: true,
            showPreview: .constant(false)
        )
        
        ClipItemCardView(
            item: ClipboardItem(
                pasteboardType: .string,
                data: "#FF5733".data(using: .utf8)!,
                previewData: nil,
                timestamp: Int64(Date().timeIntervalSince1970),
                appPath: "",
                appName: "Xcode",
                searchText: "#FF5733",
                contentLength: 7,
                tagId: -1
            ),
            isSelected: false,
            showPreview: .constant(false)
        )
    }
    .padding()
    .background(Color.black.opacity(0.5))
}
