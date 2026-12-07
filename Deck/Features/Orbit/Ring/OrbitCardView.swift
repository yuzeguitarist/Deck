// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

struct OrbitCardView<Content: View>: View {
    let isSelected: Bool
    let animationProgress: Double
    let rotation: Double
    let usesLiquidGlass: Bool
    let content: Content

    @Environment(\.colorScheme) private var colorScheme

    private var cardSize: CardSize { OrbitConfig.cardSize }
    private var cardWidth: CGFloat { cardSize.cardWidth }
    private var cardHeight: CGFloat { cardSize.cardHeight }
    private let slantAngle: Double = 10

    private var isDarkCard: Bool {
        switch OrbitConfig.cardMaterial {
        case .white:
            return false
        case .black:
            return true
        case .system, .liquidGlass:
            return colorScheme == .dark
        }
    }

    private var cardBackgroundColor: Color {
        if isDarkCard {
            return Color(white: 0.22)
        }
        return .white
    }

    private var cardBorderColor: Color {
        if isDarkCard {
            return isSelected ? Color(white: 0.9) : Color(white: 0.35)
        }
        return Color(white: isSelected ? 0.45 : 0.85)
    }

    private var isUsingLiquidGlass: Bool {
        if usesLiquidGlass {
            if #available(macOS 26.0, *) {
                return true
            }
        }
        return false
    }

    // Keep unselected cards hidden early in the expansion to avoid stacking flicker
    private var visibilityOpacity: Double {
        let epsilon = 0.0001
        if animationProgress <= epsilon {
            return isSelected ? 1 : 0
        }

        if isSelected { return 1 }

        let fadeStart = 0.02
        let fadeDuration = 0.12
        if animationProgress <= fadeStart { return 0 }

        let t = (animationProgress - fadeStart) / fadeDuration
        return min(1, max(0, t))
    }

    init(
        isSelected: Bool,
        animationProgress: Double,
        rotation: Double,
        usesLiquidGlass: Bool = false,
        @ViewBuilder content: () -> Content
    ) {
        self.isSelected = isSelected
        self.animationProgress = animationProgress
        self.rotation = rotation
        self.usesLiquidGlass = usesLiquidGlass
        self.content = content()
    }

    init(
        isSelected: Bool,
        animationProgress: Double,
        rotation: Double,
        dragState: Binding<CardDragState>,
        dissolveProgress: Double,
        originalPosition: CGPoint,
        windowCenter: CGPoint,
        windowBounds: CGRect,
        dragCoordinateSpaceName: String,
        dropActivationRadius: CGFloat = OrbitConfig.blackHoleActivationRadius,
        usesLiquidGlass: Bool = false,
        @ViewBuilder content: () -> Content
    ) {
        _ = dragState
        _ = dissolveProgress
        _ = originalPosition
        _ = windowCenter
        _ = windowBounds
        _ = dragCoordinateSpaceName
        _ = dropActivationRadius
        self.init(
            isSelected: isSelected,
            animationProgress: animationProgress,
            rotation: rotation,
            usesLiquidGlass: usesLiquidGlass,
            content: content
        )
    }

    var body: some View {
        let cardShape = ArcTrapezoidShape(slantAngle: slantAngle)

        ZStack {
            cardShape
                .fill(Color.black.opacity(isDarkCard ? 0.5 : 0.18))
                .offset(x: 3, y: 5)
                .blur(radius: 8)

            if !isUsingLiquidGlass {
                cardShape
                    .fill(isDarkCard ? Color(white: 0.12) : Color(white: 0.82))
                    .offset(x: 0, y: 3)
            }

            cardSurface(cardShape: cardShape)

            cardShape
                .stroke(cardBorderColor, lineWidth: isSelected ? 2.0 : 0.8)
                .shadow(color: (isSelected && isDarkCard) ? Color.white.opacity(0.25) : .clear, radius: 10, x: 0, y: 0)

            content
                .frame(width: cardWidth, height: cardHeight)
                .clipShape(cardShape)
        }
        .frame(width: cardWidth, height: cardHeight)
        .rotationEffect(.degrees(rotation))
        .scaleEffect(isSelected ? 1.1 : 1.0)
        .opacity(visibilityOpacity)
        .allowsHitTesting(visibilityOpacity > 0.01)
        .animation(.spring(response: 0.15, dampingFraction: 0.8), value: isSelected)
    }

    @ViewBuilder
    private func cardSurface(cardShape: ArcTrapezoidShape) -> some View {
        if usesLiquidGlass {
            if #available(macOS 26.0, *) {
                liquidGlassSurface(cardShape: cardShape)
            } else {
                cardShape
                    .fill(cardBackgroundColor)
            }
        } else {
            cardShape
                .fill(cardBackgroundColor)
        }
    }

    @available(macOS 26.0, *)
    private func liquidGlassSurface(cardShape: ArcTrapezoidShape) -> some View {
        Color.clear
            .glassEffect(Glass.regular, in: cardShape)
            .clipShape(cardShape)
    }
}
