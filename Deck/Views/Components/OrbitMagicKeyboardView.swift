// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

struct OrbitMagicKeyboardSnippetView: View {
    let keySize: CGFloat
    let spacing: CGFloat
    let isOptionActive: Bool

    private let rows = 5
    private let cols = 5
    private let idleTint = SettingsColors.textSecondary

    var body: some View {
        let windowSide = 4 * (keySize + spacing)

        ZStack {
            VStack(spacing: spacing) {
                ForEach(0..<rows, id: \.self) { row in
                    HStack(spacing: spacing) {
                        ForEach(0..<cols, id: \.self) { col in
                            cell(row: row, col: col)
                                .frame(width: keySize, height: keySize)
                        }
                    }
                }
            }
        }
        .frame(width: windowSide, height: windowSide)
        .clipped()
        .padding(8)
    }

    @ViewBuilder
    private func cell(row: Int, col: Int) -> some View {
        switch (row, col) {
        case (2, 2):
            OptionKeycap(isActive: isOptionActive, idleTint: idleTint)
        case (3, 1):
            ModifierKeycap(
                symbol: "⌃",
                title: "control",
                tint: idleTint,
                symbolTrailingPadding: 6,
                titleLeadingPadding: 0,
                titleAlignment: .bottom,
                titleOffsetX: 7
            )
        case (3, 3):
            ModifierKeycap(
                symbol: "⌘",
                title: "command",
                tint: idleTint,
                titleLeadingPadding: 0,
                titleAlignment: .bottom,
                titleOffsetX: 2
            )
        case (1, 2):
            LetterKeycap(letter: "Z")
        case (1, 3):
            LetterKeycap(letter: "X")
        default:
            EmptyKeycap()
        }
    }
}

struct KeycapBackground: View {
    var cornerRadius: CGFloat = 12

    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(Color(light: "FFFFFF", dark: "1E1E1E"))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(SettingsColors.divider, lineWidth: 1)
            )
    }
}

struct EmptyKeycap: View {
    var body: some View {
        KeycapBackground()
    }
}

struct LetterKeycap: View {
    let letter: String

    var body: some View {
        KeycapBackground()
            .overlay(
                Text(letter)
                    .font(.system(size: 22, weight: .regular))
                    .foregroundColor(SettingsColors.textPrimary)
            )
    }
}

struct ModifierKeycap: View {
    let symbol: String
    let title: String
    let tint: Color
    let symbolTrailingPadding: CGFloat
    let titleLeadingPadding: CGFloat
    let titleAlignment: Alignment
    let titleOffsetX: CGFloat

    init(
        symbol: String,
        title: String,
        tint: Color,
        symbolTrailingPadding: CGFloat = 10,
        titleLeadingPadding: CGFloat = 10,
        titleAlignment: Alignment = .bottomLeading,
        titleOffsetX: CGFloat = 0
    ) {
        self.symbol = symbol
        self.title = title
        self.tint = tint
        self.symbolTrailingPadding = symbolTrailingPadding
        self.titleLeadingPadding = titleLeadingPadding
        self.titleAlignment = titleAlignment
        self.titleOffsetX = titleOffsetX
    }

    var body: some View {
        KeycapBackground()
            .overlay(
                ZStack {
                    Text(symbol)
                        .font(.system(size: 16, weight: .regular))
                        .foregroundColor(tint)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                        .padding(.top, 8)
                        .padding(.trailing, symbolTrailingPadding)

                    Text(title)
                        .font(.system(size: 10, weight: .regular))
                        .foregroundColor(tint)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: titleAlignment)
                        .padding(.bottom, 8)
                        .padding(.leading, titleLeadingPadding)
                        .offset(x: titleOffsetX)
                }
            )
    }
}

struct OptionKeycap: View {
    let isActive: Bool
    let idleTint: Color

    var body: some View {
        let tint = isActive ? SettingsColors.textPrimary : idleTint
        return KeycapBackground()
            .overlay(
                ZStack {
                    Text("⌥")
                        .font(.system(size: 18, weight: .regular))
                        .foregroundColor(tint)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                        .padding(.top, 8)
                        .padding(.trailing, 10)

                    Text("option")
                        .font(.system(size: 11, weight: .regular))
                        .foregroundColor(tint)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                        .padding(.bottom, 8)
                        .offset(x: 7)
                }
            )
            .scaleEffect(isActive ? 0.98 : 1.0)
            .animation(.easeOut(duration: 0.08), value: isActive)
    }
}
