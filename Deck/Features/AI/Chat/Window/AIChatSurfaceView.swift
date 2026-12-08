// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI

/// Holds everything in the window, with room around it for the shadow, and says what it is made of: a
/// sheet on glass, or only the sheet before macOS 26 and for those who turned transparency off.
final class AIChatSurfaceView: NSView {
    private let content: AIChatPanelView
    /// The sheet, with the content on it. Nothing is seen beyond its edge.
    private let sheet = NSView()
    private var backing: [NSView] = []
    private var observer: NSObjectProtocol?

    var isGlass = AIChatSurfaceView.canBeGlass {
        didSet { if isGlass != oldValue { build() } }
    }

    private static var canBeGlass: Bool {
        if #available(macOS 26.0, *) { !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency } else { false }
    }

    init(content: AIChatPanelView) {
        self.content = content
        super.init(frame: content.frame.insetBy(dx: -AIChatMetrics.shadowInset, dy: -AIChatMetrics.shadowInset))
        wantsLayer = true
        sheet.wantsLayer = true
        sheet.layer?.cornerRadius = AIChatMetrics.cornerRadius
        sheet.layer?.cornerCurve = .continuous
        sheet.layer?.masksToBounds = true
        content.autoresizingMask = [.width, .height]
        sheet.addSubview(content)
        place(sheet)
        content.frame = sheet.bounds
        build()
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.isGlass = Self.canBeGlass }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        return nil
    }

    private func place(_ view: NSView) {
        view.frame = bounds.insetBy(dx: AIChatMetrics.shadowInset, dy: AIChatMetrics.shadowInset)
        view.autoresizingMask = [.width, .height]
        addSubview(view)
    }

    private func build() {
        backing.forEach { $0.removeFromSuperview() }
        if #available(macOS 26.0, *), isGlass {
            let glass = NSGlassEffectView()
            glass.style = .regular
            glass.cornerRadius = AIChatMetrics.cornerRadius
            // Alone, glass as small as the bar would leave text behind it readable.
            backing = [BackdropBlurView(radius: 12, cornerRadius: AIChatMetrics.cornerRadius), glass]
        } else {
            backing = [AIChatShadowView()]
        }
        backing.forEach(place)
        addSubview(sheet)
        updateColors()
    }

    /// Lets the window grow the last bit to its size while it fades in.
    func comeCloser() {
        guard !AIChatMotion.isReduced, let layer else { return }
        let middle = CGPoint(x: bounds.width * (0.5 - layer.anchorPoint.x), y: bounds.height * (0.5 - layer.anchorPoint.y))
        var small = CATransform3DMakeTranslation(middle.x, middle.y, 0)
        small = CATransform3DScale(small, 0.965, 0.965, 1)
        small = CATransform3DTranslate(small, -middle.x, -middle.y, 0)
        let growth = CASpringAnimation(perceptualDuration: 0.3, bounce: 0.12)
        growth.keyPath = "transform"
        growth.fromValue = small
        growth.toValue = CATransform3DIdentity
        growth.duration = growth.settlingDuration
        layer.add(growth, forKey: "comeCloser")
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    private func updateColors() {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        sheet.layer?.backgroundColor = AIChatColors.sheet(isDark: isDark, isOpaque: !isGlass).cgColor
        // Around glass there is a dark line already.
        sheet.layer?.borderWidth = isGlass ? 1 : 0.5
        effectiveAppearance.performAsCurrentDrawingAppearance {
            sheet.layer?.borderColor = isGlass ? AIChatColors.rim(isDark: isDark).cgColor : NSColor(AIChatColors.hairline).cgColor
        }
    }
}

/// The shadow of the sheet where there is no glass, which has one of its own.
private final class AIChatShadowView: NSView {
    private let shade = CALayer()

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        shade.shadowOffset = CGSize(width: 0, height: -8)
        shade.shadowRadius = 16
        layer?.addSublayer(shade)
        updateStrength()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        return nil
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shade.frame = bounds
        shade.shadowPath = CGPath(roundedRect: bounds, cornerWidth: AIChatMetrics.cornerRadius, cornerHeight: AIChatMetrics.cornerRadius, transform: nil)
        CATransaction.commit()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateStrength()
    }

    private func updateStrength() {
        shade.shadowOpacity = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? 0.4 : 0.16
    }
}
