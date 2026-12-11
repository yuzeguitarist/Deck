// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import QuartzCore

/// Pure AppKit / CALayer / CATextLayer recycled row for vertical history mode.
///
/// Uses zero SwiftUI views, zero `NSView.draw(_:)`, and zero permanent `NSTextField` subviews,
/// keeping vertical heavy-scrolling completely immune to `AttributeGraph` retention and
/// CoreAnimation's `CA::CG::AccelRenderer` Whippet promotion.
final class VerticalHistoryRowView: NSView, NSDraggingSource, NSTextFieldDelegate {
    private static var symbolCache: [String: CGImage] = [:]

    static func clearSymbolCache() {
        symbolCache.removeAll()
    }

    private let backgroundLayer = CALayer()
    private let selectionBorderLayer = CALayer()
    private let iconContainerLayer = CALayer()
    private let iconContentLayer = CALayer()
    private let titleLayer = CATextLayer()
    private let subtitleLayer = CATextLayer()
    private let dateLayer = CATextLayer()
    private let trailingCountLayer = CATextLayer()
    private let typeSymbolLayer = CALayer()
    private let badgeBackgroundLayer = CALayer()
    private let badgeTextLayer = CATextLayer()

    private var trackingArea: NSTrackingArea?
    private var isHovered = false
    private var isSelected = false
    private var isCompact = false
    private var currentItem: ClipboardItem?
    private var currentItemID: String?
    private var currentQuickPasteNumber: Int?
    private var currentSelectionNumber: Int?
    private var currentQueuePosition: Int?
    private var loadedThumbItemID: String?
    private var loadedThumbMaxPixel: Int = 0
    private var loadedDimItemID: String?
    private var loadedDimText: String?
    private var assetTask: Task<Void, Never>?
    private var mouseDownPoint: NSPoint?
    private var didStartDrag = false
    private var inlineEditor: NSTextField?

    var onTap: ((ClipboardItem) -> Void)?
    var onTogglePreview: ((ClipboardItem.ID?) -> Void)?
    var onDelete: ((ClipboardItem) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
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

        for textLayer in [titleLayer, subtitleLayer, dateLayer, trailingCountLayer, badgeTextLayer] {
            textLayer.contentsFormat = .RGBA8Uint
            textLayer.drawsAsynchronously = false
            textLayer.truncationMode = .end
            textLayer.isWrapped = false
            textLayer.contentsScale = NSScreen.main?.backingScaleFactor ?? 2.0
        }
        dateLayer.alignmentMode = .right
        trailingCountLayer.alignmentMode = .right
        badgeTextLayer.alignmentMode = .center

        root.addSublayer(titleLayer)
        root.addSublayer(subtitleLayer)
        root.addSublayer(dateLayer)
        root.addSublayer(trailingCountLayer)

        typeSymbolLayer.contentsFormat = .RGBA8Uint
        typeSymbolLayer.drawsAsynchronously = false
        typeSymbolLayer.contentsGravity = .resizeAspect
        root.addSublayer(typeSymbolLayer)

        badgeBackgroundLayer.contentsFormat = .RGBA8Uint
        badgeBackgroundLayer.drawsAsynchronously = false
        badgeBackgroundLayer.isHidden = true
        badgeBackgroundLayer.addSublayer(badgeTextLayer)
        root.addSublayer(badgeBackgroundLayer)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        guard !isHovered else { return }
        isHovered = true
        updateAppearanceColors()
    }

    override func mouseExited(with event: NSEvent) {
        guard isHovered else { return }
        isHovered = false
        updateAppearanceColors()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearanceColors()
        if let item = currentItem {
            refreshTextLayers(for: item)
            refreshTypeSymbol(for: item)
        }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        for textLayer in [titleLayer, subtitleLayer, dateLayer, trailingCountLayer, badgeTextLayer] {
            textLayer.contentsScale = scale
        }
    }

    override func layout() {
        super.layout()
        layoutSublayers(disableActions: true)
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
            refreshTextLayers(for: item)
            refreshTrailingBadge()
            refreshTypeSymbol(for: item)
            layoutSublayers(disableActions: false)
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
        applyDateText(for: item)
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
        isHovered = false
        currentItem = nil
        currentItemID = nil
        loadedThumbItemID = nil
        loadedThumbMaxPixel = 0
        loadedDimItemID = nil
        loadedDimText = nil
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        iconContentLayer.contents = nil
        titleLayer.string = nil
        subtitleLayer.string = nil
        dateLayer.string = nil
        trailingCountLayer.string = nil
        badgeTextLayer.string = nil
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

        if isCompact {
            let titleH: CGFloat = 17
            titleLayer.frame = CGRect(x: textX, y: ((h - titleH) * 0.5).rounded(), width: textWidth, height: titleH)
            subtitleLayer.isHidden = true
            typeSymbolLayer.isHidden = true

            if currentSelectionNumber != nil {
                dateLayer.isHidden = true
                trailingCountLayer.isHidden = true
                layoutSelectionBadge(trailingX: trailingX, trailingWidth: trailingWidth, centerY: h * 0.5)
            } else if hasMarks {
                badgeBackgroundLayer.isHidden = true
                dateLayer.isHidden = true
                trailingCountLayer.isHidden = false
                trailingCountLayer.frame = CGRect(x: trailingX, y: ((h - 15) * 0.5).rounded(), width: trailingWidth, height: 15)
            } else {
                badgeBackgroundLayer.isHidden = true
                trailingCountLayer.isHidden = true
                dateLayer.isHidden = false
                dateLayer.frame = CGRect(x: trailingX, y: ((h - 14) * 0.5).rounded(), width: trailingWidth, height: 14)
            }
        } else {
            let titleH: CGFloat = 17
            let subH: CGFloat = 15
            let stackH = titleH + 2 + subH
            let topY = ((h - stackH) * 0.5).rounded()
            titleLayer.frame = CGRect(x: textX, y: topY, width: textWidth, height: titleH)
            subtitleLayer.isHidden = false
            subtitleLayer.frame = CGRect(x: textX, y: topY + titleH + 2, width: textWidth, height: subH)

            dateLayer.isHidden = false
            let hasMulti = currentItem.map(Self.hasMultipleImages) ?? false
            let dateY: CGFloat = hasMulti ? 12 : 18
            dateLayer.frame = CGRect(x: trailingX, y: dateY, width: trailingWidth, height: 14)

            if hasMulti {
                trailingCountLayer.isHidden = false
                trailingCountLayer.frame = CGRect(x: trailingX, y: dateY + 15, width: trailingWidth, height: 12)
            } else {
                trailingCountLayer.isHidden = true
            }

            if currentSelectionNumber != nil {
                typeSymbolLayer.isHidden = true
                layoutSelectionBadge(trailingX: trailingX, trailingWidth: trailingWidth, centerY: h - 22)
            } else {
                badgeBackgroundLayer.isHidden = true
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

    private func layoutSelectionBadge(trailingX: CGFloat, trailingWidth: CGFloat, centerY: CGFloat) {
        guard let number = currentSelectionNumber else {
            badgeBackgroundLayer.isHidden = true
            return
        }
        badgeBackgroundLayer.isHidden = false
        let digits = number >= 10 ? 2 : 1
        let badgeW: CGFloat = digits > 1 ? 24 : 20
        let badgeH: CGFloat = 20
        badgeBackgroundLayer.frame = CGRect(
            x: trailingX + trailingWidth - badgeW,
            y: (centerY - badgeH * 0.5).rounded(),
            width: badgeW,
            height: badgeH
        )
        badgeBackgroundLayer.cornerRadius = badgeH * 0.5
        badgeTextLayer.frame = CGRect(x: 0, y: 3, width: badgeW, height: 14)
    }

    private var isDarkAppearance: Bool {
        effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    private func updateAppearanceColors() {
        let dark = isDarkAppearance
        if isSelected {
            backgroundLayer.backgroundColor = NSColor.white.withAlphaComponent(0.20).cgColor
        } else if isHovered {
            backgroundLayer.backgroundColor = NSColor.white.withAlphaComponent(0.10).cgColor
        } else {
            backgroundLayer.backgroundColor = NSColor.clear.cgColor
        }

        let borderColor = dark
            ? NSColor.white.withAlphaComponent(0.50)
            : NSColor.black.withAlphaComponent(0.40)
        selectionBorderLayer.borderColor = borderColor.cgColor

        if currentItem?.itemType == .color, let color = currentItem?.colorValue {
            iconContainerLayer.backgroundColor = color.cgColor
        } else {
            let elemBg = dark
                ? NSColor(red: 0.28, green: 0.28, blue: 0.30, alpha: 0.90)
                : NSColor(red: 0.0, green: 0.0, blue: 0.0, alpha: 0.06)
            iconContainerLayer.backgroundColor = elemBg.cgColor
        }
    }

    private var hasMarks: Bool {
        currentQueuePosition != nil || currentQuickPasteNumber != nil || (currentItem?.isTemporary ?? false)
    }

    private func refreshTextLayers(for item: ClipboardItem) {
        let dark = isDarkAppearance
        let primaryColor: NSColor = dark ? NSColor.white.withAlphaComponent(0.92) : NSColor.black.withAlphaComponent(0.88)
        let secondaryColor: NSColor = dark ? NSColor.white.withAlphaComponent(0.55) : NSColor.black.withAlphaComponent(0.50)

        let titleFont: NSFont = item.displayTitle != nil
            ? .systemFont(ofSize: 13, weight: .semibold)
            : .systemFont(ofSize: 13, weight: .medium)
        let titleText = item.displayTitle ?? primaryText(for: item)
        titleLayer.string = NSAttributedString(
            string: titleText,
            attributes: [.font: titleFont, .foregroundColor: primaryColor]
        )

        if !isCompact {
            let sub = NSMutableAttributedString()
            let baseAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 11),
                .foregroundColor: secondaryColor
            ]
            if !item.appName.isEmpty {
                sub.append(NSAttributedString(string: item.appName, attributes: baseAttrs))
            }
            if let q = currentQueuePosition {
                if sub.length > 0 {
                    sub.append(NSAttributedString(string: " • ", attributes: [.font: NSFont.systemFont(ofSize: 9), .foregroundColor: secondaryColor]))
                }
                sub.append(NSAttributedString(
                    string: "#\(q + 1)",
                    attributes: [.font: NSFont.systemFont(ofSize: 11, weight: .bold), .foregroundColor: NSColor.systemOrange]
                ))
            }
            if let qp = currentQuickPasteNumber {
                if sub.length > 0 {
                    sub.append(NSAttributedString(string: " • ", attributes: [.font: NSFont.systemFont(ofSize: 9), .foregroundColor: secondaryColor]))
                }
                let qpColor = dark ? NSColor.white.withAlphaComponent(0.72) : NSColor.black.withAlphaComponent(0.52)
                sub.append(NSAttributedString(
                    string: "#\(qp)",
                    attributes: [.font: NSFont.systemFont(ofSize: 11, weight: .bold), .foregroundColor: qpColor]
                ))
            }
            if item.isTemporary {
                sub.append(NSAttributedString(
                    string: " ⏱",
                    attributes: [.font: NSFont.systemFont(ofSize: 10), .foregroundColor: NSColor.systemOrange]
                ))
            }
            subtitleLayer.string = sub
        } else if hasMarks {
            let mark = NSMutableAttributedString()
            if let q = currentQueuePosition {
                mark.append(NSAttributedString(
                    string: "#\(q + 1)",
                    attributes: [.font: NSFont.systemFont(ofSize: 11, weight: .bold), .foregroundColor: NSColor.systemOrange]
                ))
            }
            if let qp = currentQuickPasteNumber {
                if mark.length > 0 { mark.append(NSAttributedString(string: " ")) }
                let qpColor = dark ? NSColor.white.withAlphaComponent(0.72) : NSColor.black.withAlphaComponent(0.52)
                mark.append(NSAttributedString(
                    string: "#\(qp)",
                    attributes: [.font: NSFont.systemFont(ofSize: 11, weight: .bold), .foregroundColor: qpColor]
                ))
            }
            trailingCountLayer.string = mark
        }

        if !isCompact, Self.hasMultipleImages(item) {
            let count = item.normalizedFilePaths.count
            let countStr = String.localizedStringWithFormat(String(localized: "共 %lld 张"), Int64(count))
            trailingCountLayer.string = NSAttributedString(
                string: countStr,
                attributes: [.font: NSFont.systemFont(ofSize: 9, weight: .medium), .foregroundColor: secondaryColor]
            )
        } else if !isCompact || !hasMarks {
            trailingCountLayer.string = nil
        }

        applyDateText(for: item)
    }

    private func applyDateText(for item: ClipboardItem) {
        let dark = isDarkAppearance
        let secondaryColor: NSColor = dark ? NSColor.white.withAlphaComponent(0.55) : NSColor.black.withAlphaComponent(0.50)
        dateLayer.string = NSAttributedString(
            string: item.timestamp.relativeDate(),
            attributes: [.font: NSFont.systemFont(ofSize: 10), .foregroundColor: secondaryColor]
        )
    }

    private func refreshTrailingBadge() {
        guard let number = currentSelectionNumber else {
            badgeBackgroundLayer.isHidden = true
            return
        }
        let dark = isDarkAppearance
        badgeBackgroundLayer.backgroundColor = (dark ? NSColor.white : NSColor.black).cgColor
        let fg: NSColor = dark ? NSColor(red: 0.11, green: 0.11, blue: 0.12, alpha: 1) : .white
        badgeTextLayer.string = NSAttributedString(
            string: "\(number)",
            attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold), .foregroundColor: fg]
        )
    }

    private func refreshTypeSymbol(for item: ClipboardItem) {
        let dark = isDarkAppearance
        let color = dark ? NSColor.white.withAlphaComponent(0.35) : NSColor.black.withAlphaComponent(0.30)
        typeSymbolLayer.contents = Self.cachedSymbolCGImage(name: item.itemType.icon, pointSize: 11, color: color, isDark: dark)
    }

    private func primaryText(for item: ClipboardItem) -> String {
        switch item.itemType {
        case .image where isCompact && Self.hasMultipleImages(item):
            return String.localizedStringWithFormat(String(localized: "共 %lld 张"), Int64(item.normalizedFilePaths.count))
        case .image:
            if loadedDimItemID == item.uniqueId, let dim = loadedDimText {
                return dim
            }
            if let size = item.cachedHistoryImageDimensions {
                return "\(Int(size.width)) × \(Int(size.height))"
            }
            return NSLocalizedString("图片", comment: "Clipboard item description: image")
        case .file:
            if let paths = item.filePaths, let first = paths.first {
                return URL(fileURLWithPath: first).lastPathComponent
            }
            return item.displayDescription()
        case .color:
            return item.colorValue?.hexString ?? item.searchText
        case .url:
            return item.searchText
        default:
            return String(item.listText.prefix(200)).replacingOccurrences(of: "\n", with: " ")
        }
    }

    private static func hasMultipleImages(_ item: ClipboardItem) -> Bool {
        item.itemType == .image && item.pasteboardType == .fileURL && item.normalizedFilePaths.count > 1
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
            if let bytes = item.previewData, let gen = item.plaintextPreviewStorageGeneration,
               ClipItemCardCache.canReusePlaintextPreview(storageGeneration: gen) {
                let key = ClipItemCardCache.SavedPreviewKey(
                    uniqueId: item.uniqueId, storageGeneration: gen, maxPixelSize: maxPx, bytes: bytes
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
                if let bytes = item.previewData, let gen = item.plaintextPreviewStorageGeneration,
                   ClipItemCardCache.canReusePlaintextPreview(storageGeneration: gen) {
                    let key = ClipItemCardCache.SavedPreviewKey(
                        uniqueId: targetID, storageGeneration: gen, maxPixelSize: maxPx, bytes: bytes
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
                    ClipItemCardCache.setThumbnail(thumbnail.image, forKey: cacheKey, extraCost: cacheKey.bytes.count)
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

    // MARK: - Pointer, Drag & Context Menu

    override func mouseDown(with event: NSEvent) {
        mouseDownPoint = convert(event.locationInWindow, from: nil)
        didStartDrag = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard !didStartDrag, let start = mouseDownPoint, let item = currentItem else { return }
        let current = convert(event.locationInWindow, from: nil)
        if hypot(current.x - start.x, current.y - start.y) < 5 { return }
        didStartDrag = true

        MainWindowController.shared.beginClipItemDragWindowLevelRelaxation()
        if !DeckViewModel.shared.markedItemIDs.isEmpty { DeckViewModel.shared.markedItemIDs = [] }
        let pasteboardItem = NSPasteboardItem()
        if item.pasteboardType == .fileURL, let path = item.normalizedFilePaths.first {
            pasteboardItem.setString(URL(fileURLWithPath: path).absoluteString, forType: .fileURL)
        } else if !item.searchText.isEmpty {
            pasteboardItem.setString(item.searchText, forType: .string)
        } else {
            return
        }
        let draggingItem = NSDraggingItem(pasteboardWriter: pasteboardItem)
        draggingItem.setDraggingFrame(bounds, contents: nil)
        beginDraggingSession(with: [draggingItem], event: event, source: self)
    }

    override func mouseUp(with event: NSEvent) {
        defer {
            mouseDownPoint = nil
            didStartDrag = false
        }
        guard !didStartDrag, let item = currentItem else { return }
        let pt = convert(event.locationInWindow, from: nil)
        guard bounds.contains(pt) else { return }
        onTap?(item)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let item = currentItem else { return nil }
        let onDelete = self.onDelete
        let onTogglePreview = self.onTogglePreview
        return ClipItemNativeContextMenu.makeMenu(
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
        titleLayer.isHidden = true
        subtitleLayer.isHidden = true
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
            refreshTextLayers(for: item)
        }
        field.removeFromSuperview()
        titleLayer.isHidden = false
        subtitleLayer.isHidden = isCompact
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
