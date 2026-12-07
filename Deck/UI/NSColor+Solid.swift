// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

extension NSColor {
    /// A system colour as it is in a plain window. On glass the system makes its label colours lighter.
    var solid: NSColor {
        NSColor(name: nil) { [self] appearance in
            let plain = appearance.bestMatch(from: [.aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua]) ?? .aqua
            var color = self
            NSAppearance(named: plain)?.performAsCurrentDrawingAppearance { color = NSColor(cgColor: self.cgColor) ?? self }
            return color
        }
    }
}
