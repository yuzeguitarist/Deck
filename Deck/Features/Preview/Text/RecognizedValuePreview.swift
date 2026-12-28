// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI

/// A text that is nothing but one recognized value: the value once, large, and what can be done with it.
struct RecognizedValuePreview: View {
    let value: RecognizedValue
    /// The text that it was recognized in.
    let source: String
    let copy: (String) -> Void

    var body: some View {
        Group {
            if value.kind == .result { calculation } else { address }
        }
        .padding(.horizontal, Const.space32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// The answer stands right below what was asked.
    private var calculation: some View {
        VStack(spacing: Const.space12) {
            large(source.trimmingCharacters(in: CharacterSet(charactersIn: "= \n\t")), size: 20, weight: .regular)
                .foregroundStyle(.secondary)
            PreviewCopyButton(text: value.text, copy: copy) { isCopied in
                HStack(spacing: Const.space12) {
                    Text(verbatim: "= " + value.text)
                        .font(.system(size: 30, weight: .semibold))
                        .monospacedDigit()
                        .minimumScaleFactor(0.5)
                        .lineLimit(1)
                    Image(systemName: isCopied ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.secondary)
                        .contentTransition(.symbolEffect(.replace))
                }
                .padding(.horizontal, Const.space24)
                .frame(height: 56)
            }
            .modifier(PreviewGlassCapsule(isInteractive: true, tint: .green.opacity(0.28)))
            .accessibilityLabel(value.kindName + " " + value.text)
            .accessibilityHint(String(localized: "拷贝"))
        }
    }

    private var address: some View {
        VStack(spacing: Const.space16) {
            Image(systemName: value.symbol)
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 48, height: 48)
                .background(Const.adaptiveGray(0.06, darkOpacity: 0.1), in: Circle())
                .accessibilityLabel(value.kindName)
            large(value.text, size: 22, weight: .semibold)
            HStack(spacing: Const.space8) {
                PreviewCopyButton(text: value.text, copy: copy) { isCopied in
                    Label(isCopied ? String(localized: "已拷贝") : String(localized: "拷贝"), systemImage: isCopied ? "checkmark" : "doc.on.doc")
                        .contentTransition(.symbolEffect(.replace))
                        .padding(.horizontal, Const.space12)
                        .frame(height: 28)
                }
                .modifier(PreviewGlassCapsule(isInteractive: true))
                if let url = value.url {
                    Button { NSWorkspace.shared.open(url) } label: {
                        Label(value.openLabel, systemImage: "arrow.up.forward")
                            .padding(.horizontal, Const.space12)
                            .frame(height: 28)
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .modifier(PreviewGlassCapsule(isInteractive: true))
                }
            }
            .font(.system(size: 12, weight: .medium))
        }
    }

    private func large(_ text: String, size: CGFloat, weight: Font.Weight) -> some View {
        Text(text)
            .font(.system(size: size, weight: weight))
            .minimumScaleFactor(0.6)
            .lineLimit(3)
            .multilineTextAlignment(.center)
            .textSelection(.enabled)
    }
}
