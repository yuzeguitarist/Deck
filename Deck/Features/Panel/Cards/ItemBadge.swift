// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

/// The number of an item in the list. Both kinds are the same quiet capsule in the same place, so that one turns
/// into the other without a jump. That an item is selected is for its outline or its fill to say.
enum ItemBadge: Hashable {
    /// The digit that pastes the item while the quick-paste key is held.
    case key(Int)
    /// The place in a selection of several, which is the order in which they are pasted.
    case selected(Int)

    init?(selectionNumber: Int?, quickPasteNumber: Int?) {
        if let selectionNumber {
            self = .selected(selectionNumber)
        } else if let quickPasteNumber {
            self = .key(quickPasteNumber)
        } else {
            return nil
        }
    }

    /// To the right and to the bottom edge of a card.
    static let inset: CGFloat = Const.space6
    static let height: CGFloat = 20
    /// Fits one digit. More digits make the capsule wider.
    private static let minimumWidth: CGFloat = 32
    private static let padding: CGFloat = 7
    private static let symbolFont = NSFont.systemFont(ofSize: 11, weight: .medium)
    private static let numberFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
    private static let dark = NSColor(srgbRed: 0.11, green: 0.11, blue: 0.118, alpha: 1)
    private static let light = NSColor(srgbRed: 0.95, green: 0.95, blue: 0.97, alpha: 1)

    private var symbol: String {
        switch self {
        case .key: DeckUserDefaults.quickPasteNumberModifier.symbol
        case .selected: "✓"
        }
    }

    private var number: Int {
        switch self {
        case .key(let number), .selected(let number): number
        }
    }

    /// What the capsule stands on.
    enum Ground {
        /// Text and pictures of the item lie under it, so it is opaque.
        case card
        /// The glass of the panel shows through it.
        case glass
    }

    private static func cornerRadius(on ground: Ground) -> CGFloat {
        switch ground {
        // Shares the center of the card's corner.
        case .card: Const.radius - inset
        case .glass: height / 2
        }
    }

    private static func fill(on ground: Ground, isDark: Bool) -> NSColor {
        switch ground {
        case .card: isDark ? NSColor(srgbRed: 0.33, green: 0.33, blue: 0.35, alpha: 1) : NSColor(srgbRed: 0.92, green: 0.92, blue: 0.935, alpha: 1)
        case .glass: isDark ? .white.withAlphaComponent(0.15) : .black.withAlphaComponent(0.08)
        }
    }

    private func text(isDark: Bool) -> NSAttributedString {
        let ink = isDark ? Self.light : Self.dark
        let text = NSMutableAttributedString(
            string: symbol, attributes: [.font: Self.symbolFont, .foregroundColor: ink.withAlphaComponent(0.6), .kern: 1]
        )
        text.append(NSAttributedString(string: "\(number)", attributes: [.font: Self.numberFont, .foregroundColor: ink]))
        return text
    }

    var size: CGSize {
        CGSize(width: max(Self.minimumWidth, ceil(text(isDark: false).size().width) + Self.padding * 2), height: Self.height)
    }

    /// Names what `draw` draws.
    func cacheKey(isDark: Bool) -> String {
        "\(symbol)\(number)|\(isDark ? 1 : 0)"
    }

    /// Draws into the surface that the pool renders.
    func draw(in context: CGContext, at origin: CGPoint, on ground: Ground, isDark: Bool) {
        let box = CGRect(origin: origin, size: size)
        context.setFillColor(Self.fill(on: ground, isDark: isDark).cgColor)
        context.addPath(RoundedRectangle(cornerRadius: Self.cornerRadius(on: ground), style: .continuous).path(in: box).cgPath)
        context.fillPath()

        let text = text(isDark: isDark)
        let height = ceil(text.size().height)
        CardTextSurfacePool.drawSingleLineAttributed(
            text, in: CGRect(x: box.minX, y: box.midY - height / 2, width: box.width, height: height), alignment: .center
        )
    }

    fileprivate func view(isDark: Bool) -> some View {
        Text(AttributedString(text(isDark: isDark)))
            .frame(width: size.width, height: size.height)
            .background(Color(nsColor: Self.fill(on: .card, isDark: isDark)), in: RoundedRectangle(cornerRadius: Self.cornerRadius(on: .card), style: .continuous))
    }
}

struct ItemBadgeView: View {
    let badge: ItemBadge
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        badge.view(isDark: colorScheme == .dark)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
