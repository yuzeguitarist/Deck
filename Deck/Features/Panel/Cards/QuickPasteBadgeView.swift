// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

/// How a card shows its number while the quick-paste key is held: the key and the digit to press.
enum QuickPasteBadge {
    /// To the right and to the bottom edge of the card.
    static let inset: CGFloat = Const.space6
    /// Shares the center of the card's corner.
    static let cornerRadius: CGFloat = Const.radius - inset
    static let size = CGSize(width: 32, height: 20)
    static let keyFont = NSFont.systemFont(ofSize: 11, weight: .medium)
    static let numberFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold)

    /// Opaque, because text and pictures of the card lie under it.
    static func fill(dark: Bool) -> NSColor {
        dark ? NSColor(srgbRed: 0.33, green: 0.33, blue: 0.35, alpha: 1) : NSColor(srgbRed: 0.92, green: 0.92, blue: 0.935, alpha: 1)
    }

    static func text(_ number: Int, primary: NSColor, secondary: NSColor) -> NSAttributedString {
        let text = NSMutableAttributedString(
            string: DeckUserDefaults.quickPasteNumberModifier.symbol,
            attributes: [.font: keyFont, .foregroundColor: secondary, .kern: 1]
        )
        text.append(NSAttributedString(string: "\(number)", attributes: [.font: numberFont, .foregroundColor: primary]))
        return text
    }
}

struct QuickPasteBadgeView: View {
    let number: Int
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Text(AttributedString(QuickPasteBadge.text(number, primary: .labelColor, secondary: .secondaryLabelColor)))
            .frame(width: QuickPasteBadge.size.width, height: QuickPasteBadge.size.height)
            .background(
                Color(nsColor: QuickPasteBadge.fill(dark: colorScheme == .dark)),
                in: RoundedRectangle(cornerRadius: QuickPasteBadge.cornerRadius, style: .continuous)
            )
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
