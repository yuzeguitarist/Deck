// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI
import AppKit
import ImageIO
import UniformTypeIdentifiers

struct ClipItemCardView: View {
    struct AssetTaskID: Equatable {
        let itemID: String
        let imagePixelBounds: CGSize?
    }

    @Bindable var item: ClipboardItem
    let isSelected: Bool
    @Binding var showPreview: Bool
    let cardSize: CGFloat
    let isHorizontalLayout: Bool
    let quickPasteNumber: Int?
    var onDelete: (() -> Void)?
    @AppStorage(PrefKey.instantCalculation.rawValue) var instantCalculationEnabled = DeckUserDefaults.instantCalculation

    @State var vm = DeckViewModel.shared
    @State var pasteQueue = PasteQueueService.shared
    @State var contextMenuID = UUID()
    @State var isEditingTitle = false
    @State var titleDraft = ""
    @State var titleFieldFocused = false
    @Environment(\.colorScheme) var colorScheme
    @Environment(\.displayScale) var displayScale

    // Thumbnail (decoded and downsampled in the background so scrolling does not stall the main thread)
    @State var imageThumbnail: (requestSize: CGSize?, image: CGImage)?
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
    var canAskAI: Bool {
        switch item.itemType {
        case .text, .url, .code, .color:
            return true
        case .image:
            if let ocr = item.ocrTextForImage, !ocr.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return true
            }
            return false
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

    var horizontalCardShadowColor: Color {
        guard isHorizontalLayout else { return .clear }
        if #available(macOS 26.0, *) {
            return Color.black.opacity(0.08)
        }
        return Color.black.opacity(0.10)
    }

    var horizontalCardShadowYOffset: CGFloat {
        guard isHorizontalLayout else { return 0 }
        if #available(macOS 26.0, *) {
            return 0
        }
        return -1
    }

    init(
        item: ClipboardItem,
        isSelected: Bool,
        showPreview: Binding<Bool>,
        cardSize: CGFloat = Const.cardSize,
        isHorizontalLayout: Bool = false,
        quickPasteNumber: Int? = nil,
        onDelete: (() -> Void)? = nil
    ) {
        self.item = item
        self.isSelected = isSelected
        self._showPreview = showPreview
        self.cardSize = cardSize
        self.isHorizontalLayout = isHorizontalLayout
        self.quickPasteNumber = quickPasteNumber
        self.onDelete = onDelete
    }

    var body: some View {
        let ocrText = (item.itemType == .image || item.isFileURLImage) ? item.ocrTextForImage : nil
        cardBody
            .contextMenu { contextMenuContent(ocrText: ocrText) }
            .id(contextMenuID)
            .onDrag {
                createDragItemProvider()
            }
            .onChange(of: item.searchTextVersion) { _, _ in
                contextMenuID = UUID()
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
                if isEditingTitle {
                    titleDraft = item.displayTitle ?? ""
                    isEditingTitle = false
                    titleFieldFocused = false
                    vm.isEditingItemTitle = false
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
        .shadow(
            color: horizontalCardShadowColor,
            radius: isHorizontalLayout ? 2 : 0,
            x: 0,
            y: horizontalCardShadowYOffset
        )
        .overlay {
            if isSelected {
                RoundedRectangle(cornerRadius: Const.radius, style: .continuous)
                    .strokeBorder(
                        Const.selectionBorderColor,
                        lineWidth: 2
                    )
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if let quickPasteNumber {
                QuickPasteBadgeView(number: quickPasteNumber)
                    .padding(.trailing, 4)
                    .padding(.bottom, 7)
            }
        }
        .zIndex(quickPasteNumber == nil ? 0 : 1)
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
