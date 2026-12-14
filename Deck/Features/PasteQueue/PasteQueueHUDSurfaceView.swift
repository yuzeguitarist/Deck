// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import QuartzCore

private final class ClippedContainerView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? {
        let localPoint = convert(point, from: superview)
        guard bounds.contains(localPoint) else { return nil }
        return super.hitTest(point)
    }
}

/// Native AppKit Liquid Glass surface container for the Paste Stack / Queue Mode HUD.
///
/// Mirrors `AIChatSurfaceView`: places `BackdropBlurView` and `NSGlassEffectView` behind an
/// unclipped container so macOS 26+ renders native GPU Liquid Glass shadows during 120Hz
/// layer-composited transitions without per-frame `NSWindow.setFrame` or shadow invalidation.
///
/// Hosts fixed-size band/header/list/footer views inside a GPU-clipped `listClipView` so
/// 120Hz height animations never resize any `NSHostingView` and therefore trigger ZERO
/// `NSHostingView.layout()` / SwiftUI `ViewGraph` passes per frame.
@MainActor
final class PasteQueueHUDSurfaceView: NSView {
    static let transitionShadowInset: CGFloat = 28

    private let contentContainer = NSView()
    private let sheetTintLayer = CALayer()
    private let borderLayer = CALayer()
    private let fallbackShadowLayer = CALayer()
    private var backingViews: [NSView] = []

    private let bandView: NSView
    private let headerView: NSView
    private let listClipView = ClippedContainerView()
    private let listView: NSView
    private let footerView: NSView

    private var activeDisplayState: PasteQueueHUDDisplayState = .emptyReady
    private var targetListHeight: CGFloat = PasteQueueHUDMetrics.rowHeight
    private var listPinAlignment: PasteQueueListPinAlignment = .top

    private nonisolated(unsafe) var accessibilityObserver: NSObjectProtocol?
    private var showsFallbackLayerShadow = false
    private var isGlass = PasteQueueHUDSurfaceView.canUseGlass
    private var isHighContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast

    private static var canUseGlass: Bool {
        if #available(macOS 26.0, *) {
            return !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        }
        return false
    }

    init(bandView: NSView, headerView: NSView, listView: NSView, footerView: NSView) {
        self.bandView = bandView
        self.headerView = headerView
        self.listView = listView
        self.footerView = footerView
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = false

        fallbackShadowLayer.masksToBounds = false
        fallbackShadowLayer.shadowOffset = CGSize(width: 0, height: -6)
        fallbackShadowLayer.shadowRadius = 14
        fallbackShadowLayer.isHidden = true
        layer?.addSublayer(fallbackShadowLayer)

        contentContainer.wantsLayer = true
        contentContainer.layer?.cornerRadius = PasteQueueHUDMetrics.outerCornerRadius
        contentContainer.layer?.cornerCurve = .continuous
        contentContainer.layer?.masksToBounds = true
        contentContainer.layer?.addSublayer(sheetTintLayer)

        listClipView.wantsLayer = true
        listClipView.layer?.masksToBounds = true
        listClipView.addSubview(listView)

        bandView.wantsLayer = true
        headerView.wantsLayer = true
        footerView.wantsLayer = true

        contentContainer.addSubview(bandView)
        contentContainer.addSubview(listClipView)
        contentContainer.addSubview(headerView)
        contentContainer.addSubview(footerView)

        borderLayer.cornerRadius = PasteQueueHUDMetrics.outerCornerRadius
        borderLayer.cornerCurve = .continuous
        borderLayer.backgroundColor = nil
        borderLayer.zPosition = 100
        contentContainer.layer?.addSublayer(borderLayer)

        addSubview(contentContainer)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        rebuildBacking()
        configureContentMode(state: .emptyReady, isCollectingCopies: false, listPinAlignment: .top)

        accessibilityObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refreshAccessibilitySurfaceStyle()
            }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        return nil
    }

    deinit {
        if let accessibilityObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(accessibilityObserver)
        }
    }

    /// Updates which fixed-size SwiftUI regions are mounted/visible and refreshes container accessibility
    /// metadata ONCE per state mutation (never on 120Hz animation frames).
    func configureContentMode(
        state: PasteQueueHUDDisplayState,
        isCollectingCopies: Bool,
        listPinAlignment: PasteQueueListPinAlignment
    ) {
        self.activeDisplayState = state
        self.listPinAlignment = listPinAlignment

        let accessibilityTitle = isCollectingCopies
            ? NSLocalizedString("粘贴栈", comment: "Paste Stack")
            : NSLocalizedString("队列模式", comment: "Queue mode")
        let accessibilityValue: String
        let isPopulated: Bool
        switch state {
        case .emptyReady:
            isPopulated = false
            accessibilityValue = NSLocalizedString("按 ⌘C 复制", comment: "Copy with Cmd+C hint")
        case .completedDone:
            isPopulated = false
            accessibilityValue = NSLocalizedString("完成", comment: "Done")
        case .items(let count):
            isPopulated = true
            self.targetListHeight = max(PasteQueueHUDMetrics.rowHeight, PasteQueueHUDMetrics.listHeight(for: count))
            accessibilityValue = String.localizedStringWithFormat(
                NSLocalizedString("%lld 项", comment: "Stack item count"),
                Int64(count)
            )
        }
        setAccessibilityLabel(accessibilityTitle)
        setAccessibilityValue(accessibilityValue)

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        bandView.isHidden = isPopulated
        headerView.isHidden = !isPopulated
        listClipView.isHidden = !isPopulated
        footerView.isHidden = !isPopulated

        let width = PasteQueueHUDMetrics.width
        let bandSize = CGSize(width: width, height: PasteQueueHUDMetrics.emptyReadyHeight)
        if bandView.frame.size != bandSize {
            bandView.frame.size = bandSize
        }
        let headerSize = CGSize(width: width, height: PasteQueueHUDMetrics.headerHeight)
        if headerView.frame.size != headerSize {
            headerView.frame.size = headerSize
        }
        let footerFrame = CGRect(x: 0, y: 0, width: width, height: PasteQueueHUDMetrics.footerHeight)
        if footerView.frame != footerFrame {
            footerView.frame = footerFrame
        }
        let desiredListSize = CGSize(width: width, height: PasteQueueHUDMetrics.maxListHeight)
        if listView.frame.size != desiredListSize {
            listView.frame.size = desiredListSize
        }

        positionContentRegions(for: bounds)
        CATransaction.commit()
    }

    /// Enables the GPU fallback shadow layer while the window's own shadow is suspended during
    /// padded-stage animations on macOS < 26 or when Reduce Transparency disables `NSGlassEffectView`.
    func setTransitionShadowActive(_ active: Bool) {
        let shouldShowFallback = active && !isGlass
        guard showsFallbackLayerShadow != shouldShowFallback else { return }
        showsFallbackLayerShadow = shouldShowFallback
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fallbackShadowLayer.isHidden = !shouldShowFallback
        if shouldShowFallback {
            updateShadowGeometry()
        }
        CATransaction.commit()
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)

        let targetBounds = bounds
        for backing in backingViews {
            backing.frame = targetBounds
        }
        contentContainer.frame = targetBounds
        sheetTintLayer.frame = contentContainer.bounds
        borderLayer.frame = contentContainer.bounds

        let radius = min(PasteQueueHUDMetrics.outerCornerRadius, min(targetBounds.width, targetBounds.height) / 2)
        contentContainer.layer?.cornerRadius = radius
        borderLayer.cornerRadius = radius

        positionContentRegions(for: targetBounds)

        if showsFallbackLayerShadow {
            updateShadowGeometry()
        }

        CATransaction.commit()
    }

    /// Pure geometry positioning of fixed-size child hosting views (NEVER changes child `NSHostingView.frame.size`).
    private func positionContentRegions(for targetBounds: CGRect) {
        let width = targetBounds.width
        let height = targetBounds.height

        // Band (Ready / Done): fixed 40pt height centered vertically (at rest height == 40pt so y == 0).
        let bandY = max(0, (height - PasteQueueHUDMetrics.emptyReadyHeight) * 0.5)
        let bandOrigin = CGPoint(x: 0, y: bandY)
        if bandView.frame.origin != bandOrigin {
            bandView.setFrameOrigin(bandOrigin)
        }

        // Header: fixed 36pt height pinned to the top edge of the capsule.
        let headerOrigin = CGPoint(x: 0, y: max(0, height - PasteQueueHUDMetrics.headerHeight))
        if headerView.frame.origin != headerOrigin {
            headerView.setFrameOrigin(headerOrigin)
        }

        // Footer: fixed 34pt height pinned to y = 0 once chrome fits, or tucked directly below
        // header while height < header + footer so Ready -> 1-item growth never overlaps text.
        let minChromeHeight = PasteQueueHUDMetrics.headerHeight + PasteQueueHUDMetrics.footerHeight
        let footerY = min(0, height - minChromeHeight)
        let footerOrigin = CGPoint(x: 0, y: footerY)
        if footerView.frame.origin != footerOrigin {
            footerView.setFrameOrigin(footerOrigin)
        }

        // List clip window spans strictly between Footer and Header; listView stays fixed at targetListHeight.
        let clipHeight = max(0, height - minChromeHeight)
        let clipFrame = CGRect(x: 0, y: max(0, footerY + PasteQueueHUDMetrics.footerHeight), width: width, height: clipHeight)
        if listClipView.frame != clipFrame {
            listClipView.frame = clipFrame
        }

        // listView stays permanently fixed at maxListHeight with SwiftUI rows top-aligned inside it:
        // rows occupy [maxListHeight - targetListHeight, maxListHeight] in listView's AppKit coordinates.
        let listHeight = listView.frame.height
        let listY: CGFloat = (listPinAlignment == .top)
            ? (clipHeight - listHeight)
            : (targetListHeight - listHeight)
        let listOrigin = CGPoint(x: 0, y: listY)
        if listView.frame.origin != listOrigin {
            listView.setFrameOrigin(listOrigin)
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    private func refreshAccessibilitySurfaceStyle() {
        let newGlass = Self.canUseGlass
        let newContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        let glassChanged = newGlass != isGlass
        isGlass = newGlass
        isHighContrast = newContrast
        if glassChanged {
            rebuildBacking()
        } else {
            updateColors()
        }
    }

    private func rebuildBacking() {
        for view in backingViews {
            view.removeFromSuperview()
        }
        backingViews.removeAll()

        if #available(macOS 26.0, *), isGlass {
            let blur = BackdropBlurView(radius: 10, cornerRadius: PasteQueueHUDMetrics.outerCornerRadius)
            let glass = NSGlassEffectView()
            glass.style = .regular
            glass.cornerRadius = PasteQueueHUDMetrics.outerCornerRadius
            backingViews = [blur, glass]
        } else if !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
            let material = NSVisualEffectView()
            material.material = .popover
            material.blendingMode = .behindWindow
            material.state = .active
            material.wantsLayer = true
            material.layer?.cornerRadius = PasteQueueHUDMetrics.outerCornerRadius
            material.layer?.cornerCurve = .continuous
            material.layer?.masksToBounds = true
            backingViews = [material]
        }

        for view in backingViews {
            view.frame = bounds
            addSubview(view, positioned: .below, relativeTo: contentContainer)
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fallbackShadowLayer.isHidden = !(showsFallbackLayerShadow && !isGlass)
        updateColors()
        if showsFallbackLayerShadow && !isGlass {
            updateShadowGeometry()
        }
        CATransaction.commit()
    }

    private func updateColors() {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            if isGlass {
                sheetTintLayer.backgroundColor = (isDark
                    ? NSColor(white: 0.16, alpha: 0.88)
                    : NSColor(white: 1.0, alpha: 0.88)).cgColor
            } else if NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
                sheetTintLayer.backgroundColor = NSColor.windowBackgroundColor.cgColor
            } else {
                sheetTintLayer.backgroundColor = nil
            }

            if isHighContrast {
                borderLayer.borderWidth = 1.0
                let stroke = isDark
                    ? NSColor.white.withAlphaComponent(0.50)
                    : NSColor.black.withAlphaComponent(0.45)
                borderLayer.borderColor = stroke.cgColor
            } else if !isGlass {
                borderLayer.borderWidth = 0.5
                let hairline = isDark
                    ? NSColor.white.withAlphaComponent(0.16)
                    : NSColor.black.withAlphaComponent(0.12)
                borderLayer.borderColor = hairline.cgColor
            } else {
                borderLayer.borderWidth = 0
                borderLayer.borderColor = nil
            }

            fallbackShadowLayer.shadowColor = NSColor.black.cgColor
            fallbackShadowLayer.shadowOpacity = isDark ? 0.52 : 0.24
        }
        CATransaction.commit()
    }

    private func updateShadowGeometry() {
        let targetBounds = bounds
        fallbackShadowLayer.frame = targetBounds
        guard targetBounds.width > 0, targetBounds.height > 0 else {
            fallbackShadowLayer.shadowPath = nil
            return
        }
        let radius = min(PasteQueueHUDMetrics.outerCornerRadius, min(targetBounds.width, targetBounds.height) / 2)
        fallbackShadowLayer.shadowPath = CGPath(
            roundedRect: targetBounds,
            cornerWidth: radius,
            cornerHeight: radius,
            transform: nil
        )
    }
}
