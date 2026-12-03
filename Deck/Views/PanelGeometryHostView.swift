// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

final class PanelGeometryHostView: NSView {
    private let backgroundEffectView = PanelBackgroundEffectView()
    private weak var installedContentView: NSView?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)

        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        layer?.masksToBounds = true
        layer?.cornerRadius = Const.panelCornerRadius
        if #available(macOS 26.0, *) {
            layer?.cornerCurve = .continuous
        }

        addSubview(backgroundEffectView)
        NSLayoutConstraint.activate([
            backgroundEffectView.leadingAnchor.constraint(equalTo: leadingAnchor),
            backgroundEffectView.trailingAnchor.constraint(equalTo: trailingAnchor),
            backgroundEffectView.topAnchor.constraint(equalTo: topAnchor),
            backgroundEffectView.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        return nil
    }

    func installContentView(_ contentView: NSView) {
        guard installedContentView !== contentView else { return }
        backgroundEffectView.installContentView(contentView)
        installedContentView = contentView
    }

    func uninstallContentView() {
        backgroundEffectView.uninstallContentView()
        installedContentView = nil
    }
}
