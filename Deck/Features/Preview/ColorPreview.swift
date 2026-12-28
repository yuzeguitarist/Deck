// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI

/// A copied color at full size, with what a designer needs of it: how text reads on it, its lighter and darker
/// tones, and every notation. A click on any of them copies it.
struct ColorPreview: View {
    let color: ColorNotation
    let copy: (String) -> Void

    private static let toneCount = 9

    private var notations: [(name: String, value: String)] {
        [
            ("HEX", color.hex), ("RGB", color.rgb), ("HSL", color.hsl), ("HSB", color.hsb), ("OKLCH", color.oklch), ("0x", "0x" + color.hex.dropFirst()),
        ]
    }

    /// The color that reads better on it.
    private var ink: Color {
        color.contrast(with: .white) >= color.contrast(with: .black) ? .white : .black
    }

    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .bottomLeading) {
                TransparencyCheckerboardBackground()
                    .opacity(color.alpha < 1 ? 1 : 0)
                Color(color)
                HStack(alignment: .lastTextBaseline) {
                    Text(color.hex)
                        .font(.system(size: 34, weight: .semibold, design: .rounded))
                        .textSelection(.enabled)
                    Spacer()
                    contrast(of: .white)
                    contrast(of: .black)
                }
                .foregroundStyle(ink)
                .padding(Const.space16)
            }
            .frame(maxHeight: .infinity)

            HStack(spacing: 0) {
                ForEach(color.tones(count: Self.toneCount), id: \.self) { tone in
                    PreviewCopyButton(text: tone.hex, copy: copy) { isCopied in
                        Color(tone)
                            .overlay {
                                if isCopied {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundStyle(tone.luminance > 0.18 ? .black : .white)
                                }
                            }
                    }
                    .deckPanelTooltip(tone.hex, placement: .top)
                }
            }
            .frame(height: 28)

            LazyVGrid(columns: [GridItem(.flexible(), spacing: 0), GridItem(.flexible(), spacing: 0)], spacing: 0) {
                ForEach(notations, id: \.name) { notation in
                    ColorNotationRow(name: notation.name, value: notation.value, copy: copy)
                }
            }
            .padding(.horizontal, Const.space6)
            .padding(.top, Const.space6)
            ColorNotationRow(name: "SwiftUI", value: color.swiftUI, copy: copy)
                .padding(.horizontal, Const.space6)
                .padding(.bottom, Const.space6)
        }
    }

    /// How text in white or black reads on the color, by the levels of WCAG 2.
    private func contrast(of text: ColorNotation) -> some View {
        let ratio = color.contrast(with: text)
        return HStack(spacing: Const.space4) {
            Text(verbatim: "Aa")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Color(text))
            Text(verbatim: String(format: "%.1f", ratio) + (ratio >= 7 ? " AAA" : ratio >= 4.5 ? " AA" : ""))
                .font(.system(size: 11, weight: .medium))
                .monospacedDigit()
                .opacity(0.8)
        }
        .padding(.leading, Const.space12)
    }
}

private struct ColorNotationRow: View {
    let name: String
    let value: String
    let copy: (String) -> Void
    @State private var isHovered = false

    var body: some View {
        PreviewCopyButton(text: value, copy: copy) { isCopied in
            HStack(spacing: Const.space8) {
                Text(verbatim: name)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 44, alignment: .leading)
                Text(verbatim: value)
                    .font(.system(size: 11, design: .monospaced))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Spacer(minLength: 0)
                Image(systemName: isCopied ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .opacity(isHovered || isCopied ? 1 : 0)
            }
            .padding(.horizontal, Const.space8)
            .frame(height: 28)
            .background(PreviewChromeMetrics.actionHoverFill.opacity(isHovered ? 1 : 0), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .onHover { isHovered = $0 }
        .animation(.easeOut(duration: 0.12), value: isHovered)
    }
}

extension Color {
    init(_ color: ColorNotation) {
        self.init(.sRGB, red: color.red, green: color.green, blue: color.blue, opacity: color.alpha)
    }
}

extension ColorNotation {
    init?(_ color: NSColor) {
        guard let color = color.usingColorSpace(.sRGB) else { return nil }
        self.init(red: color.redComponent, green: color.greenComponent, blue: color.blueComponent, alpha: color.alphaComponent)
    }
}
