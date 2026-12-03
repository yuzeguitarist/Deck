// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

/// Arc-topped trapezoid: strictly concentric sector so the curves stay smooth.
nonisolated struct ArcTrapezoidShape: Shape {
    /// Slant of the left/right edges (half the sector's opening angle).
    let slantAngle: Double
    let cornerRadius: CGFloat = 12

    func path(in rect: CGRect) -> Path {
        var path = Path()

        let width = rect.width
        let height = rect.height
        
        // The side edges are radial lines meeting at a virtual center below the card, so the shape is an annular sector with rounded corners.
        let theta = slantAngle * .pi / 180
        
        let radiusToTopLine = (width / 2) / tan(theta)
        
        let center = CGPoint(x: width / 2, y: radiusToTopLine)
        
        let outerRadius = sqrt(pow(width / 2, 2) + pow(radiusToTopLine, 2))
        
        let innerRadius = radiusToTopLine - height
        
        if innerRadius < cornerRadius {
            return Path(roundedRect: rect, cornerRadius: cornerRadius)
        }
        
        
        
        let startAngleDeg = 270 - slantAngle
        let endAngleDeg = 270 + slantAngle
        
        
        func point(angleDeg: Double, radius: CGFloat) -> CGPoint {
            let angleRad = angleDeg * .pi / 180
            return CGPoint(
                x: center.x + radius * CGFloat(cos(angleRad)),
                y: center.y + radius * CGFloat(sin(angleRad))
            )
        }
        
        
        
        let r = cornerRadius
        let R_oc = outerRadius - r
        let R_ic = innerRadius + r
        
        let beta_outer = asin(r / R_oc) * 180 / .pi
        let beta_inner = asin(r / R_ic) * 180 / .pi
        
        path.addArc(
            center: center,
            radius: outerRadius,
            startAngle: .degrees(startAngleDeg + beta_outer),
            endAngle: .degrees(endAngleDeg - beta_outer),
            clockwise: false // increasing angle
        )
        
        let trCenter = point(angleDeg: endAngleDeg - beta_outer, radius: R_oc)
        path.addArc(
            center: trCenter,
            radius: r,
            startAngle: .degrees(endAngleDeg - beta_outer),
            endAngle: .degrees(endAngleDeg + 90),
            clockwise: false // increasing angle
        )
        
        let brCenter = point(angleDeg: endAngleDeg - beta_inner, radius: R_ic)
        
        path.addArc(
            center: brCenter,
            radius: r,
            startAngle: .degrees(endAngleDeg + 90),
            endAngle: .degrees(endAngleDeg - beta_inner + 180),
            clockwise: false
        )
        
        path.addArc(
            center: center,
            radius: innerRadius,
            startAngle: .degrees(endAngleDeg - beta_inner),
            endAngle: .degrees(startAngleDeg + beta_inner),
            clockwise: true // decreasing angle (right to left)
        )
        
        let blCenter = point(angleDeg: startAngleDeg + beta_inner, radius: R_ic)
        path.addArc(
            center: blCenter,
            radius: r,
            startAngle: .degrees(startAngleDeg + beta_inner + 180),
            endAngle: .degrees(startAngleDeg - 90),
            clockwise: false
        )
        
        let tlCenter = point(angleDeg: startAngleDeg + beta_outer, radius: R_oc)
        path.addArc(
            center: tlCenter,
            radius: r,
            startAngle: .degrees(startAngleDeg - 90),
            endAngle: .degrees(startAngleDeg + beta_outer),
            clockwise: false
        )
        
        path.closeSubpath()
        return path
    }
}

/// Single app card (arc-topped trapezoid).
struct AppCardView: View {
    let app: AppInfo
    let index: Int
    let isSelected: Bool
    let animationProgress: Double
    let rotation: Double
    let orbitAngle: Double

    private var cardSize: CardSize { OrbitConfig.cardSize }
    private var contentRotation: Double {
        guard OrbitConfig.lockRingItemsUpright else { return 0 }
        return -(orbitAngle + rotation)
    }
    private var letterYOffset: CGFloat {
        guard OrbitConfig.lockRingItemsUpright else { return 0 }
        switch cardSize {
        case .small:
            return 4
        case .medium:
            return 6
        case .large:
            return 8
        case .extraLarge:
            return 9
        }
    }
    private var usesLiquidGlass: Bool {
        guard OrbitConfig.cardMaterial == .liquidGlass else { return false }
        if #available(macOS 26.0, *) {
            return true
        }
        return false
    }

    var body: some View {
        OrbitCardView(
            isSelected: isSelected,
            animationProgress: animationProgress,
            rotation: rotation,
            usesLiquidGlass: usesLiquidGlass
        ) {
            VStack(spacing: 4) {
                Image(nsImage: app.icon)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: cardSize.iconSize, height: cardSize.iconSize)
                    .rotationEffect(.degrees(contentRotation))

                if let letter = app.firstLetter {
                    Text(String(letter))
                        .font(.system(size: cardSize.letterFontSize, weight: .semibold))
                        .foregroundColor(Color(white: 0.5))
                        .rotationEffect(.degrees(contentRotation))
                        .offset(y: letterYOffset)
                }
            }
            .offset(x: cardSize.iconOffsetX, y: cardSize.iconOffsetY)
        }
    }
}

/// C-shaped ring layout: first card straight up, with a fan-out animation along the arc.
struct ArcLayout {
    let index: Int
    let totalCount: Int
    let selectedIndex: Int
    /// Animation progress 0-1, drives the fan-out.
    let animationProgress: Double

    private var anglePerCard: Double {
        if totalCount <= 6 {
            return 30
        } else if totalCount <= 8 {
            return 28
        } else {
            return 26
        }
    }
    private var totalArc: Double {
        Double(totalCount - 1) * anglePerCard
    }

    private var baseRadius: CGFloat { OrbitConfig.cardSize.orbitRadius }

    /// Radius, scaled with arc length so the first and last cards do not overlap.
    var radius: CGFloat {
        // Start growing the radius once the arc exceeds 270 degrees
        let thresholdArc: Double = 270
        if totalArc <= thresholdArc {
            return baseRadius
        }
        let scale = totalArc / thresholdArc
        return baseRadius * CGFloat(scale)
    }

    /// Final orbit angle once fully expanded, measured from straight up (0 degrees, clockwise positive).
    private var finalOrbitAngle: Double {
        guard totalCount > 1 else { return 0 }
        let step = totalArc / Double(totalCount - 1)
        return step * Double(index)
    }

    /// Current orbit angle (the card's rotation around the center, used by rotationEffect), eased from 0 (top) to the final position.
    var orbitAngle: Double {
        finalOrbitAngle * animationProgress
    }

    /// The card's own rotation; cancels the outer rotationEffect to keep the original fan orientation.
    var cardRotation: Double {
        // The outer rotationEffect(orbitAngle) rotates by orbitAngle, but the intended facing is orbitAngle * 0.96, so the correction is -orbitAngle * 0.04.
        return -orbitAngle * 0.04
    }

    /// Z order: stair-stepped, earlier cards on top.
    var zIndex: Double {
        if index == selectedIndex {
            return 1000
        }
        return Double(totalCount - index)
    }

    /// Card center position in the window, relative to the window center.
    func cardPosition(relativeTo center: CGPoint) -> CGPoint {
        // The card starts straight above (offset y: -radius), then rotates around the center by orbitAngle:
        // x = center.x + radius * sin(orbitAngle)
        // y = center.y - radius * cos(orbitAngle)
        let angleInRadians = orbitAngle * .pi / 180
        let x = center.x + radius * CGFloat(sin(angleInRadians))
        let y = center.y - radius * CGFloat(cos(angleInRadians))
        return CGPoint(x: x, y: y)
    }

    static func windowSize(forAppCount count: Int) -> CGFloat {
        let anglePerCard: Double = count <= 6 ? 30 : (count <= 8 ? 28 : 26)
        let totalArc = Double(max(count - 1, 0)) * anglePerCard
        let baseRadius = OrbitConfig.cardSize.orbitRadius
        let cardHeight = OrbitConfig.cardSize.cardHeight

        let thresholdArc: Double = 270
        let radius: CGFloat
        if totalArc <= thresholdArc {
            radius = baseRadius
        } else {
            let scale = totalArc / thresholdArc
            radius = baseRadius * CGFloat(scale)
        }

        // Window size = 2 * (radius + card height) + 50 margin
        return (radius + cardHeight) * 2 + 50
    }
}
