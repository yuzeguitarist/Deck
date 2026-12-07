// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

/// A symbol to click, with a round plate under the pointer and a tip that says what it is for.
struct AIChatIconButton: View {
    let symbol: String
    let tip: AIChatTip
    var isTipBelow = false
    var size: CGFloat = 28
    var symbolSize: CGFloat = 13
    var isDestructive = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: symbolSize, weight: .medium))
        }
        .buttonStyle(AIChatRoundButtonStyle(size: size, isDestructive: isDestructive))
        .tip(tip, isBelow: isTipBelow)
        .accessibilityLabel(tip.title)
    }
}

/// Copies and says so.
struct AIChatCopyButton: View {
    let tip: AIChatTip
    let text: () -> String
    let copy: @MainActor (String) -> Void
    @State private var copiedAt: Date?

    init(tip: AIChatTip, copy: @escaping @MainActor (String) -> Void = AIChatPasteboard.copy, text: @escaping () -> String) {
        self.tip = tip
        self.copy = copy
        self.text = text
    }

    var body: some View {
        AIChatIconButton(symbol: copiedAt == nil ? "square.on.square" : "checkmark", tip: tip, symbolSize: 12) {
            copy(text())
            copiedAt = Date()
        }
        .contentTransition(.symbolEffect(.replace))
        .animation(.easeOut(duration: 0.15), value: copiedAt == nil)
        .task(id: copiedAt) {
            guard copiedAt != nil else { return }
            try? await Task.sleep(for: .seconds(1.4))
            if !Task.isCancelled { copiedAt = nil }
        }
    }
}

struct AIChatRoundButtonStyle: ButtonStyle {
    var size: CGFloat = 28
    var isOn = false
    var isDestructive = false

    func makeBody(configuration: Configuration) -> some View {
        AIChatButtonFace(isPressed: configuration.isPressed || isOn, shape: Circle(), isDestructive: isDestructive) {
            configuration.label.frame(width: size, height: size)
        }
    }
}

/// A label to click, with a plate under the pointer and while what it opens is open.
struct AIChatCapsuleButtonStyle: ButtonStyle {
    var isOn = false

    func makeBody(configuration: Configuration) -> some View {
        AIChatButtonFace(isPressed: configuration.isPressed || isOn, shape: Capsule()) { configuration.label }
    }
}

/// A word to click, in a quiet capsule or in the primary colour.
struct AIChatTextButtonStyle: ButtonStyle {
    enum Kind {
        case quiet, primary, danger
    }

    var kind = Kind.quiet

    func makeBody(configuration: Configuration) -> some View {
        let label = configuration.label
            .font(.system(size: 12.5, weight: .medium))
            .lineLimit(1)
            .padding(.horizontal, 12)
            .frame(height: 28)
        switch kind {
        case .quiet:
            AIChatButtonFace(isPressed: configuration.isPressed, shape: Capsule(), rest: AIChatColors.block, text: AIChatColors.text) { label }
        case .primary, .danger:
            label
                .foregroundStyle(kind == .primary ? AIChatColors.primaryText : .white)
                .background(kind == .primary ? AIChatColors.primaryFill : AIChatColors.danger, in: Capsule())
                .opacity(configuration.isPressed ? 0.75 : 1)
                .contentShape(Capsule())
                .modifier(AIChatFocusRing(shape: Capsule()))
        }
    }
}

/// What a button looks like at rest, under the pointer, pressed and with the keyboard on it.
struct AIChatButtonFace<Label: View, Outline: InsettableShape>: View {
    let isPressed: Bool
    let shape: Outline
    var rest = Color.clear
    var text = AIChatColors.secondary
    var isDestructive = false
    @ViewBuilder let label: Label
    @State private var isHovered = false

    var body: some View {
        let (hover, pressed) = isDestructive ? (AIChatColors.danger.opacity(0.12), AIChatColors.danger.opacity(0.2)) : (AIChatColors.hover, AIChatColors.pressed)
        label
            .foregroundStyle(isDestructive ? AIChatColors.danger : isHovered || isPressed ? AIChatColors.text : text)
            .background(isPressed ? pressed : isHovered ? hover : rest, in: shape)
            .contentShape(shape)
            .onHover { isHovered = $0 }
            .modifier(AIChatFocusRing(shape: shape))
    }
}

/// Keyboard focus in the colour of the text instead of the system's accent.
struct AIChatFocusRing<Outline: InsettableShape>: ViewModifier {
    let shape: Outline
    @Environment(\.isFocused) private var isFocused

    func body(content: Content) -> some View {
        content
            .overlay { if isFocused { shape.strokeBorder(AIChatColors.secondary, lineWidth: 1.5) } }
            .focusEffectDisabled()
    }
}
