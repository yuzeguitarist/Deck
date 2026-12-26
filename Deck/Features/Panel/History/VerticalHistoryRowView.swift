// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import QuartzCore

/// Pure AppKit / CALayer / pooled `IOSurface` recycled row for vertical history mode.
///
/// Uses zero SwiftUI views, zero `CATextLayer`s (zero `CABackingStoreSynchronize` stalls),
/// zero `NSView.draw(_:)`, and zero permanent `NSTextField` subviews, keeping vertical
/// heavy-scrolling completely immune to `AttributeGraph` retention and CoreAnimation's
/// `CA::CG::AccelRenderer` Whippet promotion.
final class VerticalHistoryRowView: NSView, NSDraggingSource, NSTextFieldDelegate, DeferredTextSurfaceClient {
    private static var symbolCache: [String: CGImage] = [:]
    static let imageFallbackLabel = NSLocalizedString("图片", comment: "Clipboard item description: image")

    // Pre-allocated static fonts (keeps CoreText TASCIIDataCache warm permanently; zero InitASCIIDataCache churn).
    static let titleFont13Medium = NSFont.systemFont(ofSize: 13, weight: .medium)
    static let titleFont13Semibold = NSFont.systemFont(ofSize: 13, weight: .semibold)
    static let subtitleFont11 = NSFont.systemFont(ofSize: 11, weight: .regular)
    static let subtitleDotFont9 = NSFont.systemFont(ofSize: 9, weight: .regular)
    static let subtitleBoldFont11 = NSFont.systemFont(ofSize: 11, weight: .bold)
    static let dateFont10 = NSFont.systemFont(ofSize: 10, weight: .regular)
    static let countFont9Medium = NSFont.systemFont(ofSize: 9, weight: .medium)
    static let badgeFont11Semibold = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold)

    // Pre-allocated static colors (eliminates per-recycle NSColor/CGColor allocations).
    static let primaryDarkColor = NSColor.white.withAlphaComponent(0.92)
    static let primaryLightColor = NSColor.black.withAlphaComponent(0.88)
    static let secondaryDarkColor = NSColor.white.withAlphaComponent(0.55)
    static let secondaryLightColor = NSColor.black.withAlphaComponent(0.50)
    static let quickPasteDarkColor = NSColor.white.withAlphaComponent(0.72)
    static let quickPasteLightColor = NSColor.black.withAlphaComponent(0.52)
    static let badgeDarkTextColor = NSColor(red: 0.11, green: 0.11, blue: 0.12, alpha: 1)
    private static let selectedBgCG = NSColor.white.withAlphaComponent(0.20).cgColor
    private static let hoveredBgCG = NSColor.white.withAlphaComponent(0.10).cgColor
    private static let clearBgCG = NSColor.clear.cgColor
    private static let darkBorderCG = NSColor.white.withAlphaComponent(0.50).cgColor
    private static let lightBorderCG = NSColor.black.withAlphaComponent(0.40).cgColor
    private static let darkElemBgCG = NSColor(red: 0.28, green: 0.28, blue: 0.30, alpha: 0.90).cgColor
    private static let lightElemBgCG = NSColor(red: 0.0, green: 0.0, blue: 0.0, alpha: 0.06).cgColor
    static let whiteCG = NSColor.white.cgColor
    static let blackCG = NSColor.black.cgColor

    private static let disabledActions: [String: CAAction] = [
        "bounds": NSNull(),
        "position": NSNull(),
        "frame": NSNull(),
        "contents": NSNull(),
        "hidden": NSNull(),
        "backgroundColor": NSNull(),
        "borderColor": NSNull(),
        "cornerRadius": NSNull(),
    ]

    static func clearSymbolCache() {
        symbolCache.removeAll()
    }

    private let backgroundLayer = CALayer()
    private let selectionBorderLayer = CALayer()
    private let iconContainerLayer = CALayer()
    private let iconContentLayer = CALayer()
    let textSurfaceLayer = CALayer()
    private let typeSymbolLayer = CALayer()

    var textSurfaceOwnerID: ObjectIdentifier { ObjectIdentifier(textSurfaceLayer) }
    private var lastTextSurfaceWidth: CGFloat = 0
    private var lastTextSurfaceHeight: CGFloat = 0
    var lastTextCacheKey: String = ""
    var needsTextSurfaceRender = false
    private var lastBgState: UInt8 = 255
    private var lastAppearanceDarkForColors: Bool?

    private var isHovered = false
    private var isSelected = false
    var isCompact = false
    var currentItem: ClipboardItem?
    private var currentItemID: String?
    var currentQuickPasteNumber: Int?
    var currentSelectionNumber: Int?
    var currentQueuePosition: Int?
    private var loadedThumbItemID: String?
    private var loadedThumbMaxPixel: Int = 0
    var loadedDimItemID: String?
    var loadedDimText: String?
    private var assetTask: Task<Void, Never>?
    private var mouseDownPoint: NSPoint?
    private var didStartDrag = false
    private var inlineEditor: NSTextField?

    var onTap: ((ClipboardItem) -> Void)?
    var onTogglePreview: ((ClipboardItem.ID?) -> Void)?
    var onDelete: ((ClipboardItem) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        autoresizesSubviews = false
        wantsLayer = true
        setupLayers()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        return nil
    }

    deinit {
        MainActor.assumeIsolated {
            assetTask?.cancel()
            assetTask = nil
            CardTextSurfacePool.shared.cancelDeferredRender(for: self)
            CardTextSurfacePool.shared.unbind(ownerID: ObjectIdentifier(textSurfaceLayer))
        }
    }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    override var wantsUpdateLayer: Bool { true }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func setupLayers() {
        guard let root = layer else { return }
        root.contentsFormat = .RGBA8Uint
        root.drawsAsynchronously = false
        root.masksToBounds = false

        backgroundLayer.contentsFormat = .RGBA8Uint
        backgroundLayer.drawsAsynchronously = false
        if #available(macOS 26.0, *) { backgroundLayer.cornerCurve = .continuous }
        root.addSublayer(backgroundLayer)

        selectionBorderLayer.contentsFormat = .RGBA8Uint
        selectionBorderLayer.drawsAsynchronously = false
        selectionBorderLayer.borderWidth = 2
        selectionBorderLayer.backgroundColor = NSColor.clear.cgColor
        selectionBorderLayer.isHidden = true
        if #available(macOS 26.0, *) { selectionBorderLayer.cornerCurve = .continuous }
        root.addSublayer(selectionBorderLayer)

        iconContainerLayer.contentsFormat = .RGBA8Uint
        iconContainerLayer.drawsAsynchronously = false
        iconContainerLayer.masksToBounds = true
        if #available(macOS 26.0, *) { iconContainerLayer.cornerCurve = .continuous }
        root.addSublayer(iconContainerLayer)

        iconContentLayer.contentsFormat = .RGBA8Uint
        iconContentLayer.drawsAsynchronously = false
        iconContentLayer.contentsGravity = .resizeAspect
        iconContainerLayer.addSublayer(iconContentLayer)

        textSurfaceLayer.contentsFormat = .RGBA8Uint
        textSurfaceLayer.drawsAsynchronously = false
        textSurfaceLayer.actions = Self.disabledActions
        textSurfaceLayer.contentsScale = NSScreen.main?.backingScaleFactor ?? 2.0
        root.addSublayer(textSurfaceLayer)

        typeSymbolLayer.contentsFormat = .RGBA8Uint
        typeSymbolLayer.drawsAsynchronously = false
        typeSymbolLayer.actions = Self.disabledActions
        typeSymbolLayer.contentsGravity = .resizeAspect
        root.addSublayer(typeSymbolLayer)
    }

    /// Hover state is driven by a single shared tracking area on `VerticalHistoryStripView`
    /// so recycling/repositioning rows never invalidates AppKit cursor rects or tracking areas.
    func setHovered(_ hovered: Bool) {
        guard isHovered != hovered else { return }
        isHovered = hovered
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        updateAppearanceColors()
        CATransaction.commit()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil, !isHidden, currentItem != nil else { return }
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        if abs(textSurfaceLayer.contentsScale - scale) > 0.01 {
            textSurfaceLayer.contentsScale = scale
            lastTextCacheKey = ""
            needsTextSurfaceRender = true
        }
        if textSurfaceLayer.contents == nil {
            needsTextSurfaceRender = true
        }
        if needsTextSurfaceRender {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            flushDeferredTextSurfaces()
            CATransaction.commit()
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        updateAppearanceColors()
        if let item = currentItem {
            renderOrScheduleTextSurface(for: item, allowDeferred: false)
            refreshTypeSymbol(for: item)
        }
        CATransaction.commit()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        textSurfaceLayer.contentsScale = scale
        if let item = currentItem {
            lastTextCacheKey = ""
            refreshTextLayers(for: item)
        }
    }

    override func layout() {
        super.layout()
        let sizeChanged = abs(bounds.width - lastTextSurfaceWidth) > 0.5 || abs(bounds.height - lastTextSurfaceHeight) > 0.5
        guard sizeChanged || inlineEditor != nil else { return }
        layoutSublayers(disableActions: true)
        if sizeChanged, let item = currentItem {
            refreshTextLayers(for: item)
        }
    }

    // MARK: - Configuration & Recycling

    func configure(
        item: ClipboardItem,
        isCompact: Bool,
        isSelected: Bool,
        quickPasteNumber: Int?,
        selectionNumber: Int?,
        queuePosition: Int?,
        allowAsyncLoad: Bool
    ) {
        let itemChanged = currentItem !== item || currentItemID != item.uniqueId
        let layoutChanged = self.isCompact != isCompact
        let selectionChanged = self.isSelected != isSelected ||
            self.currentSelectionNumber != selectionNumber ||
            self.currentQuickPasteNumber != quickPasteNumber ||
            self.currentQueuePosition != queuePosition

        if itemChanged {
            finishInlineTitleEditing(commit: false)
            assetTask?.cancel()
            assetTask = nil
            currentItem = item
            currentItemID = item.uniqueId
            loadedThumbItemID = nil
            loadedThumbMaxPixel = 0
            loadedDimItemID = nil
            loadedDimText = nil
        }

        self.isCompact = isCompact
        self.isSelected = isSelected
        self.currentQuickPasteNumber = quickPasteNumber
        self.currentSelectionNumber = selectionNumber
        self.currentQueuePosition = queuePosition

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        if itemChanged || layoutChanged || selectionChanged {
            updateAppearanceColors()
            refreshTypeSymbol(for: item)
            layoutSublayers(disableActions: false)
            refreshTextLayers(for: item)
        }

        if itemChanged || layoutChanged {
            applyImmediateIcon(for: item)
        }

        CATransaction.commit()

        if allowAsyncLoad {
            triggerAsyncAssetsIfNeeded(for: item)
        }
    }

    func refreshTimestamp() {
        guard let item = currentItem, !isHidden else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        refreshTextLayers(for: item)
        CATransaction.commit()
    }

    func triggerDwellLoadIfNeeded() {
        guard let item = currentItem, !isHidden else { return }
        triggerAsyncAssetsIfNeeded(for: item)
    }

    func retireToPool() {
        assetTask?.cancel()
        assetTask = nil
        finishInlineTitleEditing(commit: false)
        mouseDownPoint = nil
        didStartDrag = false
        isHovered = false
        currentItem = nil
        currentItemID = nil
        loadedThumbItemID = nil
        loadedThumbMaxPixel = 0
        loadedDimItemID = nil
        loadedDimText = nil
        CardTextSurfacePool.shared.cancelDeferredRender(for: self)
        needsTextSurfaceRender = false
        CardTextSurfacePool.shared.unbind(ownerID: textSurfaceOwnerID)
        lastTextCacheKey = ""
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        iconContentLayer.contents = nil
        textSurfaceLayer.contents = nil
        CATransaction.commit()
    }

    // MARK: - Layout & Rendering

    private func layoutSublayers(disableActions: Bool) {
        if disableActions {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
        }
        defer {
            if disableActions { CATransaction.commit() }
        }

        let w = bounds.width
        let h = bounds.height
        let cornerRadius: CGFloat = isCompact ? 9 : 16
        let hPad: CGFloat = isCompact ? Const.space8 : Const.space12
        let iconSize: CGFloat = isCompact ? Const.verticalCompactRowIconSize : Const.verticalRowIconSize
        let iconRadius: CGFloat = isCompact ? 4 : 6

        backgroundLayer.frame = bounds
        backgroundLayer.cornerRadius = cornerRadius

        selectionBorderLayer.frame = bounds.insetBy(dx: -1, dy: -1)
        selectionBorderLayer.cornerRadius = cornerRadius + 1
        selectionBorderLayer.isHidden = !isSelected

        let iconY = ((h - iconSize) * 0.5).rounded()
        iconContainerLayer.frame = CGRect(x: hPad, y: iconY, width: iconSize, height: iconSize)
        iconContainerLayer.cornerRadius = iconRadius
        iconContentLayer.frame = CGRect(x: 0, y: 0, width: iconSize, height: iconSize)

        let trailingWidth: CGFloat = isCompact ? 56 : Const.verticalRowTrailingWidth
        let trailingX = max(hPad + iconSize + Const.space8, w - hPad - trailingWidth)
        let textX = hPad + iconSize + Const.space8
        let textWidth = max(20, trailingX - textX - Const.space8)
        let surfaceW = max(1, w - hPad - textX)
        let hasMulti = !isCompact && (currentItem.map(Self.hasMultipleImages) ?? false)
        let (surfaceTopY, surfaceH) = textSurfaceVerticalBand(rowHeight: h, hasMulti: hasMulti)

        textSurfaceLayer.frame = CGRect(x: textX, y: surfaceTopY, width: surfaceW, height: max(1, surfaceH))
        lastTextSurfaceWidth = w
        lastTextSurfaceHeight = h

        if isCompact {
            typeSymbolLayer.isHidden = true
        } else {
            let dateY: CGFloat = hasMulti ? 12 : 18
            if currentSelectionNumber != nil {
                typeSymbolLayer.isHidden = true
            } else {
                typeSymbolLayer.isHidden = false
                let symSize: CGFloat = 14
                typeSymbolLayer.frame = CGRect(
                    x: trailingX + trailingWidth - symSize,
                    y: hasMulti ? h - 24 : dateY + 18,
                    width: symSize,
                    height: symSize
                )
            }
        }

        if let editor = inlineEditor {
            editor.frame = CGRect(x: textX, y: ((h - 24) * 0.5).rounded(), width: textWidth, height: 24)
        }
    }

    var isDarkAppearance: Bool {
        effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    private func updateAppearanceColors() {
        let dark = isDarkAppearance
        let bgState: UInt8 = isSelected ? 2 : (isHovered ? 1 : 0)
        if bgState != lastBgState {
            lastBgState = bgState
            backgroundLayer.backgroundColor = bgState == 2 ? Self.selectedBgCG : (bgState == 1 ? Self.hoveredBgCG : Self.clearBgCG)
        }

        if lastAppearanceDarkForColors != dark {
            lastAppearanceDarkForColors = dark
            selectionBorderLayer.borderColor = dark ? Self.darkBorderCG : Self.lightBorderCG
        }

        if currentItem?.itemType == .color, let color = currentItem?.colorValue {
            iconContainerLayer.backgroundColor = color.cgColor
        } else {
            let elemBg = dark ? Self.darkElemBgCG : Self.lightElemBgCG
            if iconContainerLayer.backgroundColor !== elemBg {
                iconContainerLayer.backgroundColor = elemBg
            }
        }
    }

    private func refreshTypeSymbol(for item: ClipboardItem) {
        let dark = isDarkAppearance
        let color = dark ? NSColor.white.withAlphaComponent(0.35) : NSColor.black.withAlphaComponent(0.30)
        typeSymbolLayer.contents = Self.cachedSymbolCGImage(name: item.itemType.icon, pointSize: 11, color: color, isDark: dark)
    }

    // MARK: - Icons & Async Thumbnails

    private func applyImmediateIcon(for item: ClipboardItem) {
        let dark = isDarkAppearance
        let iconSize: CGFloat = isCompact ? Const.verticalCompactRowIconSize : Const.verticalRowIconSize
        let symSize: CGFloat = isCompact ? 11 : 16
        let symColor = dark ? NSColor.white.withAlphaComponent(0.55) : NSColor.black.withAlphaComponent(0.50)

        switch item.itemType {
        case .color:
            iconContentLayer.contents = nil
            if let color = item.colorValue {
                iconContainerLayer.backgroundColor = color.cgColor
            } else {
                iconContentLayer.contentsGravity = .center
                iconContentLayer.contents = Self.cachedSymbolCGImage(name: "paintpalette", pointSize: symSize, color: symColor, isDark: dark)
            }
        case .code:
            iconContentLayer.contentsGravity = .center
            iconContentLayer.contents = Self.cachedSymbolCGImage(name: "chevron.left.forwardslash.chevron.right", pointSize: symSize, color: symColor, isDark: dark)
        case .image:
            let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
            let maxPx = Int((iconSize * scale * 2).rounded(.up))
            if item.hasStoredPreviewData, let gen = item.plaintextPreviewStorageGeneration,
               ClipItemCardCache.canReusePlaintextPreview(storageGeneration: gen) {
                let key = ClipItemCardCache.SavedPreviewKey(
                    uniqueId: item.uniqueId, storageGeneration: gen, maxPixelSize: maxPx
                )
                if let cached = ClipItemCardCache.thumbnail(forKey: key) {
                    applyThumbnailCGImage(cached)
                    loadedThumbItemID = item.uniqueId
                    loadedThumbMaxPixel = maxPx
                    return
                }
            }
            iconContentLayer.contentsGravity = .center
            iconContentLayer.contents = Self.cachedSymbolCGImage(name: "photo", pointSize: symSize, color: symColor, isDark: dark)
        case .file:
            if let first = item.filePaths?.first, let cg = IconCache.shared.cachedCGImage(forFile: first) {
                iconContentLayer.contentsGravity = .resizeAspect
                iconContentLayer.contents = cg
            } else {
                iconContentLayer.contentsGravity = .center
                iconContentLayer.contents = Self.cachedSymbolCGImage(name: "doc", pointSize: symSize, color: symColor, isDark: dark)
            }
        case .url:
            if let path = item.sourceIconFilePath, let cg = IconCache.shared.cachedCGImage(forFile: path) {
                iconContentLayer.contentsGravity = .resizeAspect
                iconContentLayer.contents = cg
            } else {
                iconContentLayer.contentsGravity = .center
                iconContentLayer.contents = Self.cachedSymbolCGImage(name: "link", pointSize: symSize, color: symColor, isDark: dark)
            }
        default:
            if let path = item.sourceIconFilePath, let cg = IconCache.shared.cachedCGImage(forFile: path) {
                iconContentLayer.contentsGravity = .resizeAspect
                iconContentLayer.contents = cg
            } else {
                iconContentLayer.contentsGravity = .center
                iconContentLayer.contents = Self.cachedSymbolCGImage(name: "doc.plaintext", pointSize: symSize, color: symColor, isDark: dark)
            }
        }
    }

    private func applyThumbnailCGImage(_ thumb: CGImage) {
        let aspect = CGFloat(thumb.width) / CGFloat(max(1, thumb.height))
        iconContentLayer.contentsGravity = abs(aspect - 1.0) <= 0.18 ? .resizeAspect : .resizeAspectFill
        iconContentLayer.contents = thumb
    }

    private func triggerAsyncAssetsIfNeeded(for item: ClipboardItem) {
        let targetID = item.uniqueId
        switch item.itemType {
        case .image:
            let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
            let iconSize: CGFloat = isCompact ? Const.verticalCompactRowIconSize : Const.verticalRowIconSize
            let maxPx = Int((iconSize * scale * 2).rounded(.up))
            guard loadedThumbItemID != targetID || loadedThumbMaxPixel < maxPx else { return }
            guard !ClipItemThumbnailDecodeGate.shared.isScrollingFast,
                  !ClipItemThumbnailDecodeGate.shared.isPanelClosing else { return }
            assetTask?.cancel()
            assetTask = Task(priority: .utility) { [weak self] in
                guard let self else { return }
                let cacheKey: ClipItemCardCache.SavedPreviewKey?
                if item.hasStoredPreviewData, let gen = item.plaintextPreviewStorageGeneration,
                   ClipItemCardCache.canReusePlaintextPreview(storageGeneration: gen) {
                    let key = ClipItemCardCache.SavedPreviewKey(
                        uniqueId: targetID, storageGeneration: gen, maxPixelSize: maxPx
                    )
                    if let cached = ClipItemCardCache.thumbnail(forKey: key) {
                        guard !Task.isCancelled, self.currentItemID == targetID else { return }
                        self.loadedThumbItemID = targetID
                        self.loadedThumbMaxPixel = maxPx
                        CATransaction.begin()
                        CATransaction.setDisableActions(true)
                        self.applyThumbnailCGImage(cached)
                        CATransaction.commit()
                        return
                    }
                    cacheKey = key
                } else {
                    cacheKey = nil
                }

                let gate = ClipItemThumbnailDecodeGate.shared
                guard await gate.acquire() else { return }
                defer { gate.release() }
                guard !Task.isCancelled, self.currentItemID == targetID else { return }

                let thumbnail = await item.loadHistoryImageThumbnail(maxPixelSize: maxPx)
                guard !Task.isCancelled, self.currentItemID == targetID, let thumbnail else { return }
                if let cacheKey, thumbnail.isPreferredSavedPreview,
                   ClipItemCardCache.canReusePlaintextPreview(storageGeneration: cacheKey.storageGeneration) {
                    ClipItemCardCache.setThumbnail(thumbnail.image, forKey: cacheKey)
                }
                self.loadedThumbItemID = targetID
                self.loadedThumbMaxPixel = maxPx
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                self.applyThumbnailCGImage(thumbnail.image)
                if let size = thumbnail.sourceSize ?? item.cachedHistoryImageDimensions {
                    self.loadedDimItemID = targetID
                    self.loadedDimText = "\(Int(size.width)) × \(Int(size.height))"
                    self.refreshTextLayers(for: item)
                }
                CATransaction.commit()
            }

        case .file:
            guard let first = item.filePaths?.first, IconCache.shared.cachedCGImage(forFile: first) == nil else { return }
            assetTask?.cancel()
            assetTask = Task(priority: .utility) { [weak self] in
                guard let cg = await IconCache.shared.loadCGImage(forFile: first),
                      !Task.isCancelled, let self, self.currentItemID == targetID else { return }
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                self.iconContentLayer.contentsGravity = .resizeAspect
                self.iconContentLayer.contents = cg
                CATransaction.commit()
            }

        case .url, .text, .richText:
            guard let path = item.sourceIconFilePath, IconCache.shared.cachedCGImage(forFile: path) == nil else { return }
            assetTask?.cancel()
            assetTask = Task(priority: .utility) { [weak self] in
                guard let cg = await IconCache.shared.loadCGImage(forFile: path),
                      !Task.isCancelled, let self, self.currentItemID == targetID else { return }
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                self.iconContentLayer.contentsGravity = .resizeAspect
                self.iconContentLayer.contents = cg
                CATransaction.commit()
            }

        default:
            break
        }
    }

    private static func cachedSymbolCGImage(name: String, pointSize: CGFloat, color: NSColor, isDark: Bool) -> CGImage? {
        let key = "\(name):\(Int(pointSize)):\(isDark ? 1 : 0)"
        if let cached = symbolCache[key] { return cached }
        let config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .regular)
            .applying(NSImage.SymbolConfiguration(paletteColors: [color]))
        guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(config) else { return nil }
        let dim = max(16, Int((pointSize * 2.4).rounded(.up)))
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        // Rasterize once to a compact RGBA8 CGImage at 2x so CALayer never retains multi-rep NSImage.
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                  data: nil, width: dim, height: dim, bitsPerComponent: 8, bytesPerRow: 0,
                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
              ) else { return cg }
        let srcW = CGFloat(max(1, cg.width))
        let srcH = CGFloat(max(1, cg.height))
        let scale = min(CGFloat(dim) / srcW, CGFloat(dim) / srcH)
        let drawW = srcW * scale
        let drawH = srcH * scale
        ctx.draw(cg, in: CGRect(x: (CGFloat(dim) - drawW) * 0.5, y: (CGFloat(dim) - drawH) * 0.5, width: drawW, height: drawH))
        guard let compact = ctx.makeImage() else { return cg }
        if symbolCache.count >= 64 { symbolCache.removeAll() }
        symbolCache[key] = compact
        return compact
    }

    // MARK: - Accessibility

    override func isAccessibilityElement() -> Bool { currentItem != nil && inlineEditor == nil }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func isAccessibilitySelected() -> Bool { isAccessibilityElement() && isSelected }

    override func accessibilityLabel() -> String? {
        guard isAccessibilityElement(), let item = currentItem else { return nil }
        return item.displayTitle ?? primaryText(for: item)
    }

    override func accessibilityValue() -> Any? {
        guard isAccessibilityElement(), let number = currentSelectionNumber else { return nil }
        return String(format: NSLocalizedString("已选第 %lld 项", comment: "VoiceOver: the place of an item among the selected ones"), Int64(number))
    }

    override func accessibilityPerformPress() -> Bool {
        guard isAccessibilityElement(), let item = currentItem, let onTap else { return false }
        onTap(item)
        return true
    }

    // MARK: - Pointer, Drag & Context Menu

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) { return openMenu(at: event.locationInWindow) }
        mouseDownPoint = convert(event.locationInWindow, from: nil)
        didStartDrag = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard !didStartDrag, let start = mouseDownPoint, let item = currentItem else { return }
        let current = convert(event.locationInWindow, from: nil)
        if hypot(current.x - start.x, current.y - start.y) < 5 { return }
        didStartDrag = true

        let draggingItems = ClipItemNativeDragHelper.makeDraggingItems(for: item, frame: bounds)
        guard !draggingItems.isEmpty else { return }
        MainWindowController.shared.beginClipItemDragWindowLevelRelaxation()
        if !DeckViewModel.shared.markedItemIDs.isEmpty { DeckViewModel.shared.markedItemIDs = [] }
        beginDraggingSession(with: draggingItems, event: event, source: self)
    }

    override func mouseUp(with event: NSEvent) {
        defer {
            mouseDownPoint = nil
            didStartDrag = false
        }
        guard !didStartDrag, mouseDownPoint != nil, let item = currentItem else { return }
        let pt = convert(event.locationInWindow, from: nil)
        guard bounds.contains(pt) else { return }
        onTap?(item)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }

    override func rightMouseDown(with event: NSEvent) {
        openMenu(at: event.locationInWindow)
    }

    override func accessibilityPerformShowMenu() -> Bool {
        openMenu(at: convert(NSPoint(x: bounds.midX, y: bounds.midY), to: nil))
        return PanelMenu.shared.isOpen
    }

    private func openMenu(at point: NSPoint) {
        guard let window, let item = currentItem else { return }
        let onDelete = self.onDelete
        let onTogglePreview = self.onTogglePreview
        PanelMenu.shared.open(
            ClipItemMenu.entries(
                for: .init(
                    item: item,
                    isMultiSelected: currentSelectionNumber != nil,
                    onStartTitleEditing: { [weak self] in
                        self?.startInlineTitleEditing()
                    },
                    onTogglePreview: {
                        onTogglePreview?(item.id)
                    },
                    onDelete: {
                        onDelete?(item)
                    }
                )
            ),
            at: point, in: window
        )
    }

    // MARK: - Ephemeral Inline Title Editor

    private func startInlineTitleEditing() {
        guard let item = currentItem else { return }
        finishInlineTitleEditing(commit: false)
        let field = NSTextField(string: item.displayTitle ?? "")
        field.font = .systemFont(ofSize: 13)
        field.placeholderString = String(localized: "输入标题")
        field.isBordered = true
        field.isBezeled = true
        field.bezelStyle = .roundedBezel
        field.focusRingType = .none
        field.delegate = self
        inlineEditor = field
        textSurfaceLayer.isHidden = true
        addSubview(field)
        layoutSublayers(disableActions: true)
        DeckViewModel.shared.isEditingItemTitle = true
        window?.makeFirstResponder(field)
    }

    private func finishInlineTitleEditing(commit: Bool) {
        guard let field = inlineEditor else { return }
        inlineEditor = nil
        if commit, let item = currentItem {
            let cleaned = field.stringValue
                .replacingOccurrences(of: "\r\n", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
                .replacingOccurrences(of: "\r", with: " ")
            let normalized = ClipboardItem.normalizedCustomTitle(cleaned)
            item.customTitle = normalized
            if let itemId = item.id {
                DeckDataStore.shared.updateItemCustomTitle(itemId: itemId, customTitle: normalized)
            }
            lastTextCacheKey = ""
            refreshTextLayers(for: item)
        }
        field.removeFromSuperview()
        textSurfaceLayer.isHidden = false
        DeckViewModel.shared.isEditingItemTitle = false
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            finishInlineTitleEditing(commit: true)
            return true
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            finishInlineTitleEditing(commit: false)
            return true
        }
        return false
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        finishInlineTitleEditing(commit: true)
    }
}
