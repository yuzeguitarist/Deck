// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

/// Makes a picture or a page larger and smaller, on glass. A click on the number brings back the whole.
struct PreviewZoomControl: View {
    let scale: CGFloat
    let range: ClosedRange<CGFloat>
    var height: CGFloat = 28
    let onChange: (CGFloat) -> Void

    private static let step: CGFloat = 0.25

    var body: some View {
        HStack(spacing: 0) {
            PreviewGlassButton(symbol: "minus", label: String(localized: "缩小"), height: height, isEnabled: scale > range.lowerBound) {
                onChange(max(range.lowerBound, scale - Self.step))
            }
            Button {
                onChange(1)
            } label: {
                Text(verbatim: "\(Int((scale * 100).rounded()))%")
                    .font(.system(size: 11, weight: .medium))
                    .monospacedDigit()
                    .contentTransition(.numericText(value: Double(scale)))
                    .animation(.snappy(duration: 0.18, extraBounce: 0), value: scale)
                    .frame(width: 40, height: height)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(String(localized: "缩放至窗口大小"))
            .accessibilityValue(Text(verbatim: "\(Int((scale * 100).rounded()))%"))
            PreviewGlassButton(symbol: "plus", label: String(localized: "放大"), height: height, isEnabled: scale < range.upperBound) {
                onChange(min(range.upperBound, scale + Self.step))
            }
        }
        .foregroundStyle(.primary)
        .modifier(PreviewGlassCapsule())
        .fixedSize()
    }
}

/// A round button on the glass of a preview.
struct PreviewGlassButton: View {
    let symbol: String
    let label: String
    let height: CGFloat
    let isEnabled: Bool
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .frame(width: height, height: height)
                .background {
                    Circle()
                        .fill(PreviewChromeMetrics.actionHoverFill)
                        .padding(3)
                        .opacity(isHovered && isEnabled ? 1 : 0)
                }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .opacity(isEnabled ? 1 : 0.35)
        .disabled(!isEnabled)
        .onHover { isHovered = $0 }
        .animation(.easeOut(duration: 0.12), value: isHovered)
        .accessibilityLabel(label)
    }
}

/// The glass under the controls of a preview.
struct PreviewGlassCapsule: ViewModifier {
    var isInteractive = false
    var tint: Color?

    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content
                .glassEffect(.regular.tint(tint).interactive(isInteractive), in: .capsule)
                // Glass this small hardly blurs, so the content could be read through it.
                .background(BackdropBlur(radius: 10, cornerRadius: .infinity))
        } else {
            content
                .background(tint ?? .clear, in: Capsule())
                .background(.regularMaterial, in: Capsule())
                .overlay { Capsule().strokeBorder(.primary.opacity(0.1), lineWidth: 0.5) }
        }
    }
}
