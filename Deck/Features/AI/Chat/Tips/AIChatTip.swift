// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI

/// What a button says about itself when the pointer rests on it. The system's own tips are behind a
/// window that floats over other apps.
struct AIChatTip: Equatable {
    var title: String
    /// The keys that do the same.
    var keys: String?
    /// What comes of it, where the name does not say so.
    var detail: String?

    init(_ title: String, keys: String? = nil, detail: String? = nil) {
        self.title = title
        self.keys = keys
        self.detail = detail
    }
}

extension View {
    /// - Parameter isBelow: For what stands at the top of the window, whose tip would otherwise be outside of it.
    func tip(_ tip: AIChatTip?, isBelow: Bool = false) -> some View {
        modifier(AIChatTipModifier(tip: tip, isBelow: isBelow))
    }
}

private struct AIChatTipModifier: ViewModifier {
    let tip: AIChatTip?
    let isBelow: Bool
    @State private var place = AIChatTipPlace()

    func body(content: Content) -> some View {
        content
            .background(AIChatTipPlaceView(place: place, tip: tip, isBelow: isBelow))
            .onHover { if $0 { AIChatTips.shared.rest(at: place) } else { AIChatTips.shared.leave(place) } }
            .onDisappear { AIChatTips.shared.leave(place) }
            .accessibilityHint(tip?.detail ?? "")
    }
}

/// Where a tip belongs, and what it says now: what a button does can change under the pointer.
final class AIChatTipPlace: NSView {
    fileprivate(set) var tip: AIChatTip? {
        didSet { if tip != oldValue { AIChatTips.shared.changed(place: self) } }
    }
    fileprivate(set) var isBelow = false

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private struct AIChatTipPlaceView: NSViewRepresentable {
    let place: AIChatTipPlace
    let tip: AIChatTip?
    let isBelow: Bool

    func makeNSView(context: Context) -> AIChatTipPlace { place }

    func updateNSView(_ view: AIChatTipPlace, context: Context) {
        view.isBelow = isBelow
        view.tip = tip
    }
}

/// The tip as it is seen: its name and keys on one line, and below them what comes of it.
struct AIChatTipView: View {
    let tip: AIChatTip

    static let cornerRadius: CGFloat = 11
    private static let widthLimit: CGFloat = 230

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
        AIChatLimitedWidth(limit: Self.widthLimit) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 10) {
                    Text(tip.title)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(AIChatColors.text)
                    if let keys = tip.keys {
                        Text(keys)
                            .font(.system(size: 12))
                            .foregroundStyle(AIChatColors.tertiary)
                            .fixedSize()
                    }
                }
                .lineLimit(1)
                if let detail = tip.detail {
                    Text(detail)
                        .font(.system(size: 11.5))
                        .foregroundStyle(AIChatColors.secondary)
                }
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 7)
        .modifier(AIChatFloatingSurface(shape: shape))
        .accessibilityHidden(true)
    }
}
