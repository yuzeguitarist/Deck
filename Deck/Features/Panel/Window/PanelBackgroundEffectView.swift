// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

final class PanelBackgroundEffectView: NSView {
    private var effectView: NSView?
    private var installedContentView: NSView?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)

        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        return nil
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateEffectAppearance()
    }

    private func ensureEffectView() -> NSView {
        if let effectView {
            return effectView
        }

        let created: NSView
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.translatesAutoresizingMaskIntoConstraints = false
            glass.wantsLayer = true
            glass.style = .regular
            glass.cornerRadius = Const.panelCornerRadius
            created = glass
        } else {
            let visual = NSVisualEffectView()
            visual.translatesAutoresizingMaskIntoConstraints = false
            visual.wantsLayer = true
            visual.material = .sidebar
            visual.blendingMode = .behindWindow
            visual.state = .active
            visual.isEmphasized = true
            created = visual
        }

        effectView = created
        addSubview(created)
        NSLayoutConstraint.activate([
            created.leadingAnchor.constraint(equalTo: leadingAnchor),
            created.trailingAnchor.constraint(equalTo: trailingAnchor),
            created.topAnchor.constraint(equalTo: topAnchor),
            created.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
        updateEffectAppearance()
        return created
    }

    func installContentView(_ contentView: NSView) {
        let effect = ensureEffectView()
        guard installedContentView !== contentView else { return }

        installedContentView?.removeFromSuperview()
        installedContentView = contentView

        if #available(macOS 26.0, *),
           let glassEffectView = effect as? NSGlassEffectView {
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
        if let installedContentView {
            if #available(macOS 26.0, *),
               let glassEffectView = effectView as? NSGlassEffectView {
                glassEffectView.contentView = nil
            }
            installedContentView.removeFromSuperview()
            self.installedContentView = nil
        }

        // Destroy the glass / visual-effect backing layer completely while closed so
        // WindowServer / CoreAnimation reclaims its backdrop surfaces in background idle.
        if let effectView {
            effectView.removeFromSuperview()
            self.effectView = nil
        }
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
