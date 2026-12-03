// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

/// C-shaped ring layout; cards stack like a spiral staircase.
struct OrbitRingView: View {
    @ObservedObject var viewModel: OrbitViewModel
    let onDismiss: () -> Void

    var body: some View {
        GeometryReader { geometry in
            let center = CGPoint(x: geometry.size.width / 2, y: geometry.size.height / 2)
            let displayApps = Array(viewModel.apps.prefix(OrbitConfig.maxVisibleCards))
            let displayCount = displayApps.count
            let cardsLayer = Group {
                ForEach(Array(displayApps.enumerated()), id: \.element.id) { index, app in
                    let progress = viewModel.getCardAnimationProgress(index: index)

                    // Pass animation progress into ArcLayout to fan out
                    let layout = ArcLayout(
                        index: index,
                        totalCount: displayCount,
                        selectedIndex: viewModel.selectedIndex,
                        animationProgress: progress
                    )

                    // Animate along the arc by rotation:
                    // place the card straight above (offset), then rotate it around the center to its target angle
                    AppCardView(
                        app: app,
                        index: index,
                        isSelected: index == viewModel.selectedIndex,
                        animationProgress: progress,
                        rotation: layout.cardRotation,
                        orbitAngle: layout.orbitAngle
                    )
                    .offset(y: -layout.radius)
                    .rotationEffect(.degrees(layout.orbitAngle))
                    .zIndex(layout.zIndex)
                    .onTapGesture {
                        viewModel.selectByIndex(index)
                        viewModel.activateSelectedApp()
                        onDismiss()
                    }
                    .onHover { isHovering in
                        if isHovering && viewModel.isFullyExpanded {
                            viewModel.selectByIndex(index)
                        }
                    }
                }
            }

            ZStack {
                cardsLayer

                if viewModel.isFullyExpanded,
                   let selectedApp = viewModel.selectedApp
                {
                    Text(selectedApp.name)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(Color(white: 0.3))
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 100)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(
                            RoundedRectangle(cornerRadius: 8)
                                .fill(Color.white.opacity(0.9))
                                .shadow(color: .black.opacity(0.1), radius: 4, x: 0, y: 2)
                        )
                        .transition(.opacity)
                        .animation(.easeOut(duration: 0.1), value: viewModel.selectedIndex)
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .position(center)
        }
        .onAppear {
            viewModel.startExpandAnimation()
        }
    }
}
