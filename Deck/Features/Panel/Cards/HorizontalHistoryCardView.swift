// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import QuartzCore
import SwiftUI

/// Pure-AppKit recycled horizontal clipboard card view (`CALayer` + `CardSurfacePool` + `CardTextSurfacePool`).
///
/// Replaces per-card SwiftUI `NSHostingView<ClipItemCardView>` and per-card `CATextLayer`s:
/// - Zero SwiftUI `AttributeGraph` / `ObservationRegistrar` per card on ballistic 120 Hz scroll.
/// - Zero `CATextLayer`s / zero `CABackingStore`s (eliminates `CABackingStoreSynchronize` stalls).
/// - Zero `NSView.draw(_:)` or `SwiftUI.Canvas` (guarantees `0.02 MB` graphics ledger, zero Whippet AGX).
/// - Precomputed continuous-squircle `shadowPath`, cached SF Symbols, shared checkerboard pattern tile,
///   pooled BGRA8 `IOSurface` image & text rendering, and a context menu made on demand.
final class HorizontalHistoryCardView: NSView, NSDraggingSource, NSTextFieldDelegate, DeferredTextSurfaceClient {
    private static let disabledActions: [String: CAAction] = [
        "bounds": NSNull(),
        "position": NSNull(),
        "frame": NSNull(),
        "backgroundColor": NSNull(),
        "borderColor": NSNull(),
        "borderWidth": NSNull(),
        "cornerRadius": NSNull(),
        "contents": NSNull(),
        "contentsRect": NSNull(),
        "hidden": NSNull(),
        "opacity": NSNull(),
        "shadowPath": NSNull(),
        "shadowOpacity": NSNull(),
        "shadowRadius": NSNull(),
        "shadowOffset": NSNull(),
        "transform": NSNull(),
    ]

    private struct SymbolKey: Hashable {
        let name: String
        let pointSize: Int
        let weight: Int
        let colorKey: Int
    }

    private struct CheckerPatternKey: Hashable {
        let scale: Int
        let isDark: Bool
    }

    private static var symbolCache: [SymbolKey: CGImage] = [:]
    private static var checkerPatternCache: [CheckerPatternKey: CGColor] = [:]
    private static var smartStateCache: [String: SmartContentState] = [:]
    static var continuousShadowPathCache: [Int: CGPath] = [:]

    static func clearCaches() {
        symbolCache.removeAll()
        checkerPatternCache.removeAll()
        smartStateCache.removeAll()
        continuousShadowPathCache.removeAll()
    }

    static func continuousShadowPath(for size: CGFloat) -> CGPath {
        let key = Int((size * 2).rounded())
        if let cached = continuousShadowPathCache[key] {
            return cached
        }
        let rect = CGRect(origin: .zero, size: CGSize(width: size, height: size))
        let path = RoundedRectangle(cornerRadius: Const.radius, style: .continuous).path(in: rect).cgPath
        if continuousShadowPathCache.count >= 8 {
            continuousShadowPathCache.removeAll()
        }
        continuousShadowPathCache[key] = path
        return path
    }

    // MARK: - Slot State

    /// Hit-testable card box inside the cell's padded bounds (excluding shadow margin & trailing spacing).
    var cardRect: NSRect = .zero

    private(set) var item: ClipboardItem?
    private(set) var currentItemID: String = ""
    private(set) var isSlotActive: Bool = false
    var cardSize: CGFloat = Const.cardSize
    var isSelected: Bool = false
    var quickPasteNumber: Int?
    private var drawnAsMissing = false
    var selectionNumber: Int?
    var queuePosition: Int?
    var isBlurred: Bool = false
    var isFading: Bool = false
    var isWidthCollapsing: Bool = false
    var isPreviewActive: Bool = false
    var dwellGeneration: UInt64 = 0
    var backingScale: CGFloat = 2.0

    var onTap: ((ClipboardItem) -> Void)?
    var onTogglePreview: ((ClipboardItem.ID?) -> Void)?
    var onDelete: ((ClipboardItem) -> Void)?

    // Async asset state
    var surfaceCardID: ObjectIdentifier { ObjectIdentifier(self) }
    var imageBindingGeneration: UInt64 = 0
    var imageSurfaceLease: CardSurfacePool.SurfaceLease?
    var imageRequestSize: CGSize?
    var imageDimensionText: String?
    var imageFileSizeText: String?
    var base64Thumbnail: CGImage?
    var base64CheckedItemID: String = ""
    var smartState = SmartContentState()
    var smartItemID: String = ""
    var markdownAttributed: NSAttributedString?
    var markdownItemID: String = ""
    var fileIconCGImages: [CGImage?] = [nil, nil, nil]

    private var assetTask: Task<Void, Never>?
    private var smartTask: Task<Void, Never>?
    private var markdownTask: Task<Void, Never>?
    private var iconTask: Task<Void, Never>?
    private var lastRenderedCardSize: CGFloat = 0
    private var lastAppearanceDark: Bool?

    // Mouse / drag / inline rename
    private var mouseDownPoint: NSPoint?
    private var didStartDrag = false
    private var titleField: NSTextField?
    private(set) var isEditingTitle = false

    // MARK: - Layer Hierarchy

    let ambientShadowLayer = HorizontalHistoryCardView.makeLayer()
    let contactShadowLayer = HorizontalHistoryCardView.makeLayer()
    let cardContainerLayer = HorizontalHistoryCardView.makeLayer()
    let selectionBorderLayer = HorizontalHistoryCardView.makeLayer()

    // Header
    let headerLayer = HorizontalHistoryCardView.makeLayer()
    let appIconLayer = HorizontalHistoryCardView.makeLayer()
    let headerTextSurfaceLayer = HorizontalHistoryCardView.makeLayer()
    let typeIconLayer = HorizontalHistoryCardView.makeLayer()
    let timerIconLayer = HorizontalHistoryCardView.makeLayer()

    // Body
    let contentLayer = HorizontalHistoryCardView.makeLayer()
    let checkerLayer = HorizontalHistoryCardView.makeLayer()
    let imageSurfaceView = CardImageSurfaceNSView(frame: .zero)
    let imagePlaceholderLayer = HorizontalHistoryCardView.makeLayer()
    let imagePlaceholderIconLayer = HorizontalHistoryCardView.makeLayer()
    let base64ImageLayer = HorizontalHistoryCardView.makeLayer()
    let contentTextSurfaceLayer = HorizontalHistoryCardView.makeLayer()
    let footerIconLayer = HorizontalHistoryCardView.makeLayer()

    // Color card
    let colorSwatchLayer = HorizontalHistoryCardView.makeLayer()

    // File card icons (up to 3 rows)
    let fileRowIconLayers: [CALayer] = (0..<3).map { _ in HorizontalHistoryCardView.makeLayer() }

    // Missing / Unsupported / URL fallback icon
    let centerIconLayer = HorizontalHistoryCardView.makeLayer()

    // Selection / quick-paste badge (only leased when badge is visible)
    let badgeSurfaceLayer = HorizontalHistoryCardView.makeLayer()

    // Text surface cache keys, owners & deferred pre-commit flags
    var headerTextOwnerID: ObjectIdentifier { ObjectIdentifier(headerTextSurfaceLayer) }
    var contentTextOwnerID: ObjectIdentifier { ObjectIdentifier(contentTextSurfaceLayer) }
    var badgeSurfaceOwnerID: ObjectIdentifier { ObjectIdentifier(badgeSurfaceLayer) }
    var lastHeaderCacheKey: String = ""
    var lastContentCacheKey: String = ""
    var lastBadgeCacheKey: String = ""
    var needsHeaderRender = false
    var needsContentRender = false
    var needsBadgeRender = false
    var lastThemeDarkApplied: Bool?
    var lastScaleApplied: CGFloat = 0

    // Rare exotic content fallback (rich LinkPreviewCard / PDFThumbnailView / non-calc SmartContentBadge)
    var fallbackHostingView: NSHostingView<AnyView>?
    var fallbackHostItemID: String = ""

    // MARK: - Init

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.drawsAsynchronously = false

        setupLayerTree()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        return nil
    }

    deinit {
        MainActor.assumeIsolated {
            cancelTasks()
            CardTextSurfacePool.shared.cancelDeferredRender(for: self)
            CardSurfacePool.shared.unbind(cardID: ObjectIdentifier(self))
            CardTextSurfacePool.shared.unbind(ownerID: ObjectIdentifier(headerTextSurfaceLayer))
            CardTextSurfacePool.shared.unbind(ownerID: ObjectIdentifier(contentTextSurfaceLayer))
            CardTextSurfacePool.shared.unbind(ownerID: ObjectIdentifier(badgeSurfaceLayer))
        }
    }

    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { false }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    var isDarkAppearance: Bool {
        effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil, isSlotActive, let item else { return }
        let windowScale = window?.backingScaleFactor ?? backingScale
        if abs(windowScale - backingScale) > 0.01 {
            backingScale = windowScale
            lastHeaderCacheKey = ""
            lastContentCacheKey = ""
            lastBadgeCacheKey = ""
            needsHeaderRender = true
            needsContentRender = true
            needsBadgeRender = true
        }
        let expectsContentSurface = fallbackHostingView == nil && !(item.isUnsupported && item.isFigmaClipboard)
        if headerTextSurfaceLayer.contents == nil {
            needsHeaderRender = true
        }
        if expectsContentSurface && contentTextSurfaceLayer.contents == nil {
            needsContentRender = true
        }
        if (selectionNumber != nil || quickPasteNumber != nil) && badgeSurfaceLayer.contents == nil {
            needsBadgeRender = true
        }
        if needsHeaderRender || needsContentRender || needsBadgeRender {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            flushDeferredTextSurfaces()
            CATransaction.commit()
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        guard let item, isSlotActive else { return }
        lastAppearanceDark = isDarkAppearance
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        applyColorsAndTypography(for: item)
        updateContentPresentation(for: item)
        // Repaint text surfaces synchronously in the same Core Animation transaction so
        // cards flip atomically with Liquid Glass and the top bar in a single pass.
        layoutCardLayers(for: item, allowDeferredText: false)
        CATransaction.commit()
    }

    // MARK: - Configuration & Recycling

    func configure(
        item: ClipboardItem,
        cardSize: CGFloat,
        trailingSpacing _: CGFloat,
        isSelected: Bool,
        quickPasteNumber: Int?,
        queuePosition: Int?,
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
        let itemChanged = self.item !== item || currentItemID != item.uniqueId
        let sizeChanged = abs(self.cardSize - cardSize) > 0.25 || abs(self.backingScale - backingScale) > 0.01
        let queueChanged = self.queuePosition != queuePosition
        let dwellChanged = self.dwellGeneration != dwellGeneration
        let appearanceDark = isDarkAppearance
        let appearanceChanged = lastAppearanceDark != appearanceDark
        let missingChanged = drawnAsMissing != item.isMissingFile

        self.onTap = onTap
        self.onTogglePreview = onTogglePreview
        self.onDelete = onDelete
        self.cardSize = cardSize
        self.backingScale = backingScale
        self.isSelected = isSelected
        self.quickPasteNumber = quickPasteNumber
        self.selectionNumber = selectionNumber
        self.queuePosition = queuePosition
        self.isBlurred = isBlurred
        self.isFading = isFading
        self.isWidthCollapsing = isWidthCollapsing
        self.isPreviewActive = isPreviewActive
        self.dwellGeneration = dwellGeneration
        self.lastAppearanceDark = appearanceDark
        self.drawnAsMissing = item.isMissingFile

        let wasActive = isSlotActive
        self.isSlotActive = true

        if itemChanged {
            cancelTasks()
            endTitleEditingIfNeeded(commit: false)
            imageBindingGeneration &+= 1
            let bindingGen = imageBindingGeneration
            removeFallbackHostingView()

            self.item = item
            self.currentItemID = item.uniqueId
            self.imageSurfaceLease = nil
            self.imageRequestSize = nil
            self.imageSurfaceView.apply(lease: nil)
            self.imageDimensionText = Self.formatPixelSize(item.cachedHistoryImageDimensions)
            self.imageFileSizeText = Self.cachedFileSizeText(for: item)
            self.base64Thumbnail = nil
            self.base64CheckedItemID = ""
            self.smartState = SmartContentState()
            self.smartItemID = ""
            self.markdownAttributed = nil
            self.markdownItemID = ""
            self.fileIconCGImages = [nil, nil, nil]

            // O(1) warm IOSurface lookup before anything draws.
            if item.itemType == .image {
                CardSurfacePool.shared.bindCard(cardID: surfaceCardID, itemID: item.uniqueId, generation: bindingGen)
                let bounds = Self.imagePixelBounds(cardSize: cardSize, scale: backingScale)
                if let warm = CardSurfacePool.shared.lookupWarmSurface(
                    for: item.uniqueId,
                    cardID: surfaceCardID,
                    bindingGeneration: bindingGen,
                    targetPixelSize: bounds
                ), warm.itemID == item.uniqueId {
                    imageSurfaceLease = warm
                    imageRequestSize = bounds
                    if let sz = warm.sourceSize ?? item.cachedHistoryImageDimensions {
                        imageDimensionText = Self.formatPixelSize(sz)
                    }
                }
            } else {
                CardSurfacePool.shared.unbind(cardID: surfaceCardID)
            }

            if item.itemType == .text || item.itemType == .richText {
                prepareText(of: item, isDark: appearanceDark)
            }
        } else if !wasActive, item.itemType == .image, imageSurfaceLease == nil {
            imageBindingGeneration &+= 1
            let bindingGen = imageBindingGeneration
            CardSurfacePool.shared.bindCard(cardID: surfaceCardID, itemID: item.uniqueId, generation: bindingGen)
            let bounds = Self.imagePixelBounds(cardSize: cardSize, scale: backingScale)
            if let warm = CardSurfacePool.shared.lookupWarmSurface(
                for: item.uniqueId,
                cardID: surfaceCardID,
                bindingGeneration: bindingGen,
                targetPixelSize: bounds
            ), warm.itemID == item.uniqueId {
                imageSurfaceLease = warm
                imageRequestSize = bounds
            }
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        applyRemovalVisualState()
        if itemChanged || sizeChanged || appearanceChanged || queueChanged || missingChanged || !wasActive {
            applyColorsAndTypography(for: item)
            updateContentPresentation(for: item)
        } else {
            updateDynamicOverlays(for: item)
        }
        layoutCardLayers(for: item)
        CATransaction.commit()

        if itemChanged || !wasActive || dwellChanged || sizeChanged {
            triggerAsyncLoadsIfNeeded(for: item)
        }
    }

    /// Finds out whether the text is Markdown before the card is first drawn, so it never shows the source
    /// first and the formatted text a moment later. Both take well under a millisecond for what fits a card.
    private func prepareText(of item: ClipboardItem, isDark: Bool) {
        if let known = Self.smartStateCache[item.uniqueId] {
            smartState = known
            smartItemID = item.uniqueId
        } else if !item.listText.isEmpty, item.isMarkdown {
            smartState.isMarkdown = true
            smartItemID = item.uniqueId
            Self.remember(smartState, of: item.uniqueId)
        }
        guard smartItemID == item.uniqueId, smartState.isMarkdown else { return }
        let source = String(item.listText.prefix(markdownCardPrefixLength))
        guard let rendered = MarkdownCardPreview.cardAttributed(sourceText: source, maxLength: markdownCardPrefixLength, isDark: isDark) else { return }
        markdownAttributed = rendered
        markdownItemID = item.uniqueId
    }

    private static func remember(_ state: SmartContentState, of itemID: String) {
        if smartStateCache.count >= 512 { smartStateCache.removeAll() }
        smartStateCache[itemID] = state
    }

    /// Retires the cell back into the strip's reuse pool without allocating or tearing down layers.
    func retireToPool() {
        cancelTasks()
        endTitleEditingIfNeeded(commit: false)
        imageBindingGeneration &+= 1
        CardTextSurfacePool.shared.cancelDeferredRender(for: self)
        needsHeaderRender = false
        needsContentRender = false
        needsBadgeRender = false
        CardSurfacePool.shared.unbind(cardID: surfaceCardID)
        CardTextSurfacePool.shared.unbind(ownerID: headerTextOwnerID)
        CardTextSurfacePool.shared.unbind(ownerID: contentTextOwnerID)
        CardTextSurfacePool.shared.unbind(ownerID: badgeSurfaceOwnerID)
        lastHeaderCacheKey = ""
        lastContentCacheKey = ""
        lastBadgeCacheKey = ""
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        headerTextSurfaceLayer.contents = nil
        contentTextSurfaceLayer.contents = nil
        badgeSurfaceLayer.contents = nil
        badgeSurfaceLayer.isHidden = true
        CATransaction.commit()
        imageSurfaceLease = nil
        imageRequestSize = nil
        imageSurfaceView.apply(lease: nil)
        imageSurfaceView.isHidden = true
        removeFallbackHostingView()
        mouseDownPoint = nil
        didStartDrag = false
        isSlotActive = false
    }

    func refreshTimestamp() {
        guard isSlotActive, let item, item.displayTitle == nil else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        renderHeaderTextSurface(for: item, allowDeferred: true)
        CATransaction.commit()
    }

    func onDwellSettled(_ generation: UInt64) {
        dwellGeneration = generation
        guard isSlotActive, let item else { return }
        triggerAsyncLoadsIfNeeded(for: item)
    }

    private func cancelTasks() {
        assetTask?.cancel()
        assetTask = nil
        smartTask?.cancel()
        smartTask = nil
        markdownTask?.cancel()
        markdownTask = nil
        iconTask?.cancel()
        iconTask = nil
    }

    func removeFallbackHostingView() {
        if let host = fallbackHostingView {
            host.removeFromSuperview()
            fallbackHostingView = nil
            fallbackHostItemID = ""
        }
    }

    // MARK: - Async Assets (Dwell-Gated, Off-Main)

    private func triggerAsyncLoadsIfNeeded(for item: ClipboardItem) {
        let targetID = item.uniqueId
        let gate = ClipItemThumbnailDecodeGate.shared

        // 1) Header app icon (non-blocking cache lookup + background load)
        if let sourcePath = item.sourceIconFilePath,
           IconCache.shared.cachedCGImage(forFile: sourcePath) == nil {
            iconTask?.cancel()
            iconTask = Task(priority: .userInitiated) { [weak self] in
                guard let cg = await IconCache.shared.loadCGImage(forFile: sourcePath),
                      !Task.isCancelled, let self, self.isSlotActive, self.currentItemID == targetID else { return }
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                self.showAppIcon(cg, at: sourcePath)
                CATransaction.commit()
            }
        }

        // 2) File row icons (up to 3)
        if item.itemType == .file, !item.isPDF, !item.isMarkdownFile, let paths = item.filePaths {
            let prefixPaths = Array(paths.prefix(3))
            let needsAny = prefixPaths.enumerated().contains { idx, p in
                fileIconCGImages[idx] == nil && IconCache.shared.cachedCGImage(forFile: p) == nil
            }
            if needsAny {
                Task(priority: .utility) { [weak self] in
                    for (idx, path) in prefixPaths.enumerated() {
                        guard !Task.isCancelled else { return }
                        if let cg = await IconCache.shared.loadCGImage(forFile: path) {
                            guard !Task.isCancelled, let self, self.isSlotActive, self.currentItemID == targetID else { return }
                            self.fileIconCGImages[idx] = cg
                            CATransaction.begin()
                            CATransaction.setDisableActions(true)
                            self.fileRowIconLayers[idx].contents = cg
                            CATransaction.commit()
                        }
                    }
                }
            }
        }

        // 3) Heavy image / file-size / missing-file / base64 assets (strictly gated during ballistic scroll!)
        guard !gate.isScrollingFast, !gate.isPanelClosing, !item.isUnsupported, !item.isMissingFile else { return }

        switch item.itemType {
        case .image:
            let bounds = Self.imagePixelBounds(cardSize: cardSize, scale: backingScale)
            let hasSurface = imageSurfaceLease != nil
                && imageSurfaceLease?.itemID == targetID
                && (imageRequestSize.map { $0.width >= bounds.width && $0.height >= bounds.height } ?? false)
            if !hasSurface || imageFileSizeText == nil {
                if !hasSurface, let currentLease = imageSurfaceLease, currentLease.itemID == targetID {
                    // Same-item resize / HiDPI upgrade while keeping the displayed surface owned:
                    // advance generation so any prior detached resize commit is rejected under lock.
                    imageBindingGeneration &+= 1
                    CardSurfacePool.shared.bindCard(
                        cardID: surfaceCardID,
                        itemID: targetID,
                        generation: imageBindingGeneration,
                        keepingSlotID: currentLease.slotID
                    )
                }
                let bindingGen = imageBindingGeneration
                assetTask?.cancel()
                assetTask = Task(priority: .userInitiated) { [weak self] in
                    await self?.loadImageAssets(for: item, targetID: targetID, bindingGeneration: bindingGen, pixelBounds: bounds)
                }
            }
        case .text, .richText:
            if smartItemID != targetID && !item.listText.isEmpty {
                smartTask?.cancel()
                smartTask = Task(priority: .userInitiated) { [weak self] in
                    await self?.loadSmartAnalysis(for: item, targetID: targetID)
                }
            } else if smartState.isMarkdown, markdownItemID != targetID {
                loadMarkdownPreviewIfNeeded(for: item, targetID: targetID)
            }
        case .file:
            if item.isMarkdownFile, markdownItemID != targetID {
                loadMarkdownPreviewIfNeeded(for: item, targetID: targetID)
            }
            assetTask?.cancel()
            assetTask = Task(priority: .userInitiated) { [weak self] in
                guard await item.isMissingOnDisk(), !Task.isCancelled else { return }
                self?.showMissing(item, targetID: targetID)
            }
        default:
            break
        }
    }

    /// The card tells of files that are gone as soon as it is in sight, not first when it is opened.
    private func showMissing(_ item: ClipboardItem, targetID: String) {
        guard isSlotActive, currentItemID == targetID else { return }
        item.isMissingFile = true
        drawnAsMissing = true
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        updateContentPresentation(for: item)
        layoutCardLayers(for: item)
        CATransaction.commit()
    }

    private func loadImageAssets(for item: ClipboardItem, targetID: String, bindingGeneration: UInt64, pixelBounds: CGSize) async {
        guard !Task.isCancelled, isSlotActive, currentItemID == targetID, imageBindingGeneration == bindingGeneration else { return }

        // Check missing file off-main if fileURL
        if await item.isMissingOnDisk() {
            guard !Task.isCancelled, imageBindingGeneration == bindingGeneration else { return }
            DeckDataStore.shared.markMissingFileItem(item)
            showMissing(item, targetID: targetID)
            return
        }
        guard !Task.isCancelled, isSlotActive, currentItemID == targetID, imageBindingGeneration == bindingGeneration else { return }

        // Decode image into CardSurfacePool (O(1) warm hit or single-concurrency decode gate)
        let cardID = surfaceCardID
        let needsSurface = imageSurfaceLease == nil
            || imageSurfaceLease?.itemID != targetID
            || !(imageRequestSize.map { $0.width >= pixelBounds.width && $0.height >= pixelBounds.height } ?? false)
        if needsSurface {
            if let warm = CardSurfacePool.shared.lookupWarmSurface(
                for: targetID,
                cardID: cardID,
                bindingGeneration: bindingGeneration,
                targetPixelSize: pixelBounds
            ), warm.itemID == targetID, warm.bindingGeneration == bindingGeneration {
                guard !Task.isCancelled, isSlotActive, currentItemID == targetID, imageBindingGeneration == bindingGeneration else { return }
                applyDecodedLease(warm, sourceSize: warm.sourceSize ?? item.cachedHistoryImageDimensions, requestSize: pixelBounds, for: item)
            } else {
                let gate = ClipItemThumbnailDecodeGate.shared
                guard !gate.isScrollingFast, !gate.isPanelClosing else { return }
                guard await gate.acquire(priority: .userInitiated) else { return }
                defer { gate.release() }
                guard !Task.isCancelled, isSlotActive, currentItemID == targetID, imageBindingGeneration == bindingGeneration else { return }

                if let thumbnail = await item.loadHistoryImageThumbnail(fitting: pixelBounds) {
                    guard !Task.isCancelled, isSlotActive, currentItemID == targetID, imageBindingGeneration == bindingGeneration else { return }
                    let sourceSize = thumbnail.sourceSize ?? item.cachedHistoryImageDimensions
                    let decodedImage = thumbnail.image
                    let lease = await Task.detached(priority: .userInitiated) {
                        autoreleasepool {
                            CardSurfacePool.shared.commitImage(
                                decodedImage,
                                sourceSize: sourceSize,
                                for: targetID,
                                cardID: cardID,
                                bindingGeneration: bindingGeneration,
                                targetPixelSize: pixelBounds
                            )
                        }
                    }.value
                    guard let lease else { return }
                    guard !Task.isCancelled,
                          isSlotActive,
                          currentItemID == targetID,
                          imageBindingGeneration == bindingGeneration,
                          lease.itemID == targetID,
                          lease.bindingGeneration == bindingGeneration else {
                        CardSurfacePool.shared.discardUnappliedLease(lease, cardID: cardID)
                        return
                    }
                    applyDecodedLease(lease, sourceSize: sourceSize, requestSize: thumbnail.satisfiesRequest ? pixelBounds : nil, for: item)
                }
            }
        }

        // File size (cached or off-main stat)
        guard !Task.isCancelled, isSlotActive, currentItemID == targetID, imageBindingGeneration == bindingGeneration, imageFileSizeText == nil else { return }
        let cacheKey = ("img-size:" + targetID) as NSString
        let resolvedText: String
        if let cached = ClipItemCardCache.imageFileSizeCache.object(forKey: cacheKey) {
            let value = cached.intValue
            resolvedText = value >= 0 ? ClipItemCardView.formatFileSize(value) : "—"
        } else {
            let isFileURL = item.pasteboardType == .fileURL
            let blobPath = item.blobPath
            let bytes: Int?
            if isFileURL {
                let paths = item.normalizedFilePaths
                bytes = await Task.detached(priority: .utility) { ClipItemCardView.totalFileSize(for: paths) }.value
            } else if let blobPath {
                bytes = await Task.detached(priority: .utility) { ClipItemCardView.fileSize(at: blobPath) }.value
            } else {
                bytes = item.data.count > 0 ? item.data.count : (item.contentLength > 0 ? item.contentLength : nil)
            }
            guard !Task.isCancelled, isSlotActive, currentItemID == targetID, imageBindingGeneration == bindingGeneration else { return }
            if let bytes, bytes > 0 {
                ClipItemCardCache.imageFileSizeCache.setObject(NSNumber(value: bytes), forKey: cacheKey)
                resolvedText = ClipItemCardView.formatFileSize(bytes)
            } else {
                ClipItemCardCache.imageFileSizeCache.setObject(NSNumber(value: ClipItemCardView.imageFileSizeUnavailableSentinel), forKey: cacheKey)
                resolvedText = "—"
            }
        }
        imageFileSizeText = resolvedText
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        renderContentTextSurface(for: item, allowDeferred: false)
        CATransaction.commit()
    }

    private func applyDecodedLease(
        _ lease: CardSurfacePool.SurfaceLease,
        sourceSize: CGSize?,
        requestSize: CGSize?,
        for item: ClipboardItem
    ) {
        guard isSlotActive,
              currentItemID == item.uniqueId,
              imageBindingGeneration == lease.bindingGeneration,
              lease.itemID == item.uniqueId else {
            CardSurfacePool.shared.discardUnappliedLease(lease, cardID: surfaceCardID)
            return
        }
        guard CardSurfacePool.shared.activateLease(lease, cardID: surfaceCardID) else { return }
        let isFirstPicture = imageSurfaceLease?.itemID != lease.itemID
        imageSurfaceLease = lease
        imageRequestSize = requestSize
        if let sourceSize {
            imageDimensionText = Self.formatPixelSize(sourceSize)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imagePlaceholderLayer.isHidden = true
        imageSurfaceView.isHidden = false
        imageSurfaceView.apply(lease: lease, expectedItemID: item.uniqueId)
        layoutCardLayers(for: item)
        if isFirstPicture { imageSurfaceView.fadeIn() }
        CATransaction.commit()
    }

    private func loadSmartAnalysis(for item: ClipboardItem, targetID: String) async {
        // Cards that only fly past are not looked at.
        if CardTextSurfacePool.shared.isActivelyScrolling {
            try? await Task.sleep(for: .milliseconds(120))
        }
        guard !Task.isCancelled, isSlotActive, currentItemID == targetID else { return }
        let cached = await SmartContentCache.shared.analysis(for: item)
        guard !Task.isCancelled, isSlotActive, currentItemID == targetID else { return }

        var next = SmartContentState()
        next.analysis = cached.analysis
        next.isMarkdown = cached.isMarkdown
        next.containsLaTeX = cached.containsLaTeX
        next.calculationResult = cached.calculationResult
        smartState = next
        smartItemID = targetID
        Self.remember(next, of: targetID)

        if next.isMarkdown {
            loadMarkdownPreviewIfNeeded(for: item, targetID: targetID)
        }
        if next.hasSmartContent {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            updateContentPresentation(for: item)
            layoutCardLayers(for: item)
            CATransaction.commit()
        }
    }

    private func loadMarkdownPreviewIfNeeded(for item: ClipboardItem, targetID: String) {
        let isDark = isDarkAppearance
        let sourceText: String? = item.isMarkdownFile ? nil : String(item.listText.prefix(markdownCardPrefixLength))
        let mdPath: String? = item.isMarkdownFile ? item.firstMarkdownPath : nil
        let maxLen = item.isMarkdownFile ? 1_200 : markdownCardPrefixLength

        markdownTask?.cancel()
        markdownTask = Task(priority: .userInitiated) { [weak self] in
            guard let rendered = await MarkdownCardPreview.renderCardAttributed(
                sourceText: sourceText,
                markdownPath: mdPath,
                maxLength: maxLen,
                isDark: isDark
            ) else { return }
            guard !Task.isCancelled, let self, self.isSlotActive, self.currentItemID == targetID else { return }
            self.markdownAttributed = rendered
            self.markdownItemID = targetID
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            self.updateContentPresentation(for: item)
            self.layoutCardLayers(for: item)
            CATransaction.commit()
        }
    }

    // MARK: - Pointer, Drag & Context Menu

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let superview, !isHidden, alphaValue > 0.01 else { return nil }
        let local = convert(point, from: superview)
        guard cardRect.contains(local) else { return nil }
        if isEditingTitle, let field = titleField, let fieldHit = field.hitTest(local) {
            return fieldHit
        }
        return self
    }

    override func mouseDown(with event: NSEvent) {
        if isEditingTitle {
            super.mouseDown(with: event)
            return
        }
        guard isSlotActive, !isBlurred, !isFading, !isWidthCollapsing else { return }
        if event.modifierFlags.contains(.control) { return openMenu(at: event.locationInWindow) }
        let local = convert(event.locationInWindow, from: nil)
        guard cardRect.contains(local) else { return }
        mouseDownPoint = local
        didStartDrag = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = mouseDownPoint, !didStartDrag, let item, isSlotActive else { return }
        let current = convert(event.locationInWindow, from: nil)
        if hypot(current.x - start.x, current.y - start.y) < 4 { return }
        didStartDrag = true
        mouseDownPoint = nil
        beginCardDrag(for: item, with: event)
    }

    override func mouseUp(with event: NSEvent) {
        defer {
            mouseDownPoint = nil
            didStartDrag = false
        }
        guard !didStartDrag, mouseDownPoint != nil, let item, isSlotActive,
              !isBlurred, !isFading, !isWidthCollapsing else { return }
        let local = convert(event.locationInWindow, from: nil)
        guard cardRect.contains(local) else { return }
        onTap?(item)
    }

    override func rightMouseDown(with event: NSEvent) {
        openMenu(at: event.locationInWindow)
    }

    override func accessibilityPerformShowMenu() -> Bool {
        openMenu(at: convert(NSPoint(x: cardRect.midX, y: cardRect.midY), to: nil))
        return PanelMenu.shared.isOpen
    }

    private func openMenu(at point: NSPoint) {
        guard isSlotActive, let item, !isBlurred, !isFading, !isWidthCollapsing, !isEditingTitle else { return }
        guard let window, cardRect.contains(convert(point, from: nil)) else { return }
        let onDelete = self.onDelete
        let onTogglePreview = self.onTogglePreview
        PanelMenu.shared.open(
            ClipItemMenu.entries(
                for: .init(
                    item: item,
                    isMultiSelected: selectionNumber != nil,
                    onStartTitleEditing: { [weak self] in
                        self?.startTitleEditing()
                    },
                    onTogglePreview: {
                        onTogglePreview?(item.id)
                    },
                    onDelete: onDelete.map { handler in { handler(item) } }
                )
            ),
            at: point, in: window
        )
    }

    private func beginCardDrag(for item: ClipboardItem, with event: NSEvent) {
        let draggingItems = ClipItemNativeDragHelper.makeDraggingItems(for: item, frame: cardRect)
        guard !draggingItems.isEmpty else { return }
        MainWindowController.shared.beginClipItemDragWindowLevelRelaxation()
        if !DeckViewModel.shared.markedItemIDs.isEmpty {
            DeckViewModel.shared.markedItemIDs = []
        }
        beginDraggingSession(with: draggingItems, event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }

    // MARK: - Ephemeral Inline Title Editor

    func startTitleEditing() {
        guard isSlotActive, let item, titleField == nil else { return }
        isEditingTitle = true
        DeckViewModel.shared.isEditingItemTitle = true

        let field = NSTextField(frame: NSRect(
            x: cardRect.minX + Const.space12,
            y: cardRect.minY + 6,
            width: max(40, cardSize - Const.space12 * 2),
            height: Const.cardHeaderSize - 12
        ))
        field.stringValue = item.displayTitle ?? ""
        field.placeholderString = String(localized: "输入标题")
        field.font = NSFont.systemFont(ofSize: titleFontSize, weight: .semibold)
        field.isBezeled = true
        field.bezelStyle = .roundedBezel
        field.focusRingType = .none
        field.delegate = self
        addSubview(field)
        titleField = field
        window?.makeFirstResponder(field)
        field.selectText(nil)
    }

    private func endTitleEditingIfNeeded(commit: Bool) {
        guard let field = titleField else {
            if isEditingTitle {
                isEditingTitle = false
                DeckViewModel.shared.isEditingItemTitle = false
            }
            return
        }
        if commit, let item {
            let cleaned = field.stringValue
                .replacingOccurrences(of: "\r\n", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
                .replacingOccurrences(of: "\r", with: " ")
            let normalized = ClipboardItem.normalizedCustomTitle(cleaned)
            item.customTitle = normalized
            if let itemId = item.id {
                DeckDataStore.shared.updateItemCustomTitle(itemId: itemId, customTitle: normalized)
            }
        }
        field.delegate = nil
        field.removeFromSuperview()
        titleField = nil
        isEditingTitle = false
        DeckViewModel.shared.isEditingItemTitle = false
        if let item, isSlotActive {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            applyColorsAndTypography(for: item)
            layoutCardLayers(for: item)
            CATransaction.commit()
        }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            endTitleEditingIfNeeded(commit: true)
            return true
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            endTitleEditingIfNeeded(commit: false)
            return true
        }
        return false
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        endTitleEditingIfNeeded(commit: true)
    }

    // MARK: - Static Helpers

    static func makeLayer() -> CALayer {
        let l = CALayer()
        l.drawsAsynchronously = false
        l.contentsFormat = .RGBA8Uint
        l.actions = disabledActions
        return l
    }

    static func imagePixelBounds(cardSize: CGFloat, scale: CGFloat) -> CGSize {
        let previewWidth = cardSize - 2 * Const.space8
        let previewHeight = cardSize - Const.cardHeaderSize - 3 * Const.space4
        let pixelStep: CGFloat = 32
        func bucketed(_ points: CGFloat) -> CGFloat {
            max(1, (points * scale / pixelStep).rounded(.up)) * pixelStep
        }
        return CGSize(width: bucketed(previewWidth), height: bucketed(previewHeight))
    }

    static func formatPixelSize(_ size: CGSize?) -> String? {
        guard let size, size.width > 0, size.height > 0 else { return nil }
        return "\(Int(size.width.rounded())) × \(Int(size.height.rounded()))"
    }

    static func cachedFileSizeText(for item: ClipboardItem) -> String? {
        guard item.itemType == .image else { return nil }
        let cacheKey = ("img-size:" + item.uniqueId) as NSString
        if let cached = ClipItemCardCache.imageFileSizeCache.object(forKey: cacheKey) {
            let value = cached.intValue
            return value >= 0 ? ClipItemCardView.formatFileSize(value) : "—"
        }
        return nil
    }

    static func cachedSymbolCGImage(name: String, pointSize: CGFloat, weight: NSFont.Weight = .regular, color: NSColor, colorKey: Int) -> CGImage? {
        let key = SymbolKey(name: name, pointSize: Int((pointSize * 10).rounded()), weight: Int((weight.rawValue * 100).rounded()), colorKey: colorKey)
        if let cached = symbolCache[key] { return cached }
        guard let base = NSImage(systemSymbolName: name, accessibilityDescription: nil) else { return nil }
        let config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
            .applying(.init(paletteColors: [color]))
        guard let configured = base.withSymbolConfiguration(config) else { return nil }
        var rect = NSRect(origin: .zero, size: configured.size)
        guard let cg = configured.cgImage(forProposedRect: &rect, context: nil, hints: [.ctm: AffineTransform(scale: 2.0)]) else { return nil }
        if symbolCache.count > 96 { symbolCache.removeAll() }
        symbolCache[key] = cg
        return cg
    }

    static func checkerboardPatternColor(scale: CGFloat, isDark: Bool) -> CGColor? {
        let key = CheckerPatternKey(scale: Int((scale * 10).rounded()), isDark: isDark)
        if let cached = checkerPatternCache[key] { return cached }
        guard let tile = CheckerboardBackground.tileImage(scale: scale, isDark: isDark) else { return nil }
        let tilePointSize = CGFloat(tile.width) / max(1, scale)
        let nsImage = NSImage(cgImage: tile, size: NSSize(width: tilePointSize, height: tilePointSize))
        let patternColor = NSColor(patternImage: nsImage).cgColor
        if checkerPatternCache.count >= 4 { checkerPatternCache.removeAll() }
        checkerPatternCache[key] = patternColor
        return patternColor
    }
}
