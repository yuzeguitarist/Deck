// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

final class PanelBackgroundEffectView: NSView {
    private let effectView: NSView
    private var installedContentView: NSView?

    override init(frame frameRect: NSRect) {
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.translatesAutoresizingMaskIntoConstraints = false
            glass.wantsLayer = true
            glass.style = .regular
            glass.cornerRadius = Const.panelCornerRadius
            self.effectView = glass
        } else {
            let visual = NSVisualEffectView()
            visual.translatesAutoresizingMaskIntoConstraints = false
            visual.wantsLayer = true
            visual.material = .sidebar
            visual.blendingMode = .behindWindow
            visual.state = .active
            visual.isEmphasized = true
            self.effectView = visual
        }

        super.init(frame: frameRect)

        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor

        addSubview(effectView)
        NSLayoutConstraint.activate([
            effectView.leadingAnchor.constraint(equalTo: leadingAnchor),
            effectView.trailingAnchor.constraint(equalTo: trailingAnchor),
            effectView.topAnchor.constraint(equalTo: topAnchor),
            effectView.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])

        updateEffectAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        return nil
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateEffectAppearance()
    }

    func installContentView(_ contentView: NSView) {
        guard installedContentView !== contentView else { return }

        installedContentView?.removeFromSuperview()
        installedContentView = contentView

        if #available(macOS 26.0, *),
           let glassEffectView = effectView as? NSGlassEffectView {
            contentView.translatesAutoresizingMaskIntoConstraints = true
            contentView.autoresizingMask = [.width, .height]
            contentView.frame = glassEffectView.bounds
            glassEffectView.contentView = contentView
        } else {
            contentView.translatesAutoresizingMaskIntoConstraints = false
            addSubview(contentView)
            NSLayoutConstraint.activate([
                contentView.leadingAnchor.constraint(equalTo: leadingAnchor),
                contentView.trailingAnchor.constraint(equalTo: trailingAnchor),
                contentView.topAnchor.constraint(equalTo: topAnchor),
                contentView.bottomAnchor.constraint(equalTo: bottomAnchor)
            ])
        }
    }

    func uninstallContentView() {
        guard let installedContentView else { return }

        if #available(macOS 26.0, *),
           let glassEffectView = effectView as? NSGlassEffectView {
            let emptyContentView = NSView(frame: glassEffectView.bounds)
            emptyContentView.autoresizingMask = [.width, .height]
            glassEffectView.contentView = emptyContentView
        }

        installedContentView.removeFromSuperview()
        self.installedContentView = nil
    }

    private func updateEffectAppearance() {
        guard #available(macOS 26.0, *),
              let glassEffectView = effectView as? NSGlassEffectView else {
            return
        }

        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        // Deep mode exposes a much harsher specular edge on the stock glass than
        // light mode. A slight dark tint keeps the material but softens the white rim.
        glassEffectView.tintColor = isDark
            ? NSColor.black.withAlphaComponent(0.08)
            : nil
    }
}
