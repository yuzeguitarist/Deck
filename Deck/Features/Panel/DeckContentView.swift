// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

struct DeckContentView: View {
    @State private var vm = DeckViewModel.shared

    private var verticalTopToolbarBottomLocation: CGFloat {
        Const.verticalFloatingTopBarReservedHeight / Const.verticalFloatingTopBarOverlayHeight
    }

    private var verticalTopOverlay: some View {
        ZStack(alignment: .top) {
            verticalTopOverlayBackground
                .allowsHitTesting(false)

            TopBarView()
                .padding(.horizontal, Const.space8)
                .padding(.top, Const.verticalFloatingTopBarTopPadding)
        }
        .frame(maxWidth: .infinity)
        .frame(height: Const.verticalFloatingTopBarOverlayHeight, alignment: .top)
    }

    private var verticalTopOverlayBackground: some View {
        let toolbarBottom = verticalTopToolbarBottomLocation

        return ZStack {
            Rectangle()
                .fill(.thickMaterial)
                .mask {
                    LinearGradient(
                        stops: [
                            .init(color: .black.opacity(0.92), location: 0.0),
                            .init(color: .black.opacity(0.72), location: toolbarBottom * 0.34),
                            .init(color: .black.opacity(0.34), location: toolbarBottom),
                            .init(color: .black.opacity(0.1), location: min(0.84, toolbarBottom + 0.22)),
                            .init(color: .clear, location: 1.0)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                }

            Rectangle()
                .fill(.ultraThickMaterial)
                .mask {
                    LinearGradient(
                        stops: [
                            .init(color: .black, location: 0.0),
                            .init(color: .black.opacity(0.8), location: toolbarBottom * 0.24),
                            .init(color: .black.opacity(0.4), location: toolbarBottom * 0.94),
                            .init(color: .black.opacity(0.12), location: min(0.86, toolbarBottom + 0.2)),
                            .init(color: .clear, location: 1.0)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                }

            Rectangle()
                .fill(.ultraThickMaterial)
                .mask {
                    LinearGradient(
                        stops: [
                            .init(color: .black, location: 0.0),
                            .init(color: .black.opacity(0.88), location: toolbarBottom * 0.18),
                            .init(color: .black.opacity(0.44), location: toolbarBottom * 0.88),
                            .init(color: .black.opacity(0.14), location: min(0.84, toolbarBottom + 0.18)),
                            .init(color: .black.opacity(0.03), location: 0.94),
                            .init(color: .clear, location: 1.0)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                }

            Rectangle()
                .fill(.ultraThickMaterial)
                .mask {
                    LinearGradient(
                        stops: [
                            .init(color: .black.opacity(0.94), location: 0.0),
                            .init(color: .black.opacity(0.66), location: toolbarBottom * 0.42),
                            .init(color: .black.opacity(0.22), location: min(0.82, toolbarBottom + 0.08)),
                            .init(color: .black.opacity(0.04), location: 0.92),
                            .init(color: .clear, location: 1.0)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                }

            Rectangle()
                .fill(Const.panelOverlay.opacity(0.96))
                .mask {
                    LinearGradient(
                        stops: [
                            .init(color: .black, location: 0.0),
                            .init(color: .black.opacity(0.74), location: toolbarBottom * 0.28),
                            .init(color: .black.opacity(0.34), location: toolbarBottom),
                            .init(color: .black.opacity(0.1), location: min(0.86, toolbarBottom + 0.2)),
                            .init(color: .clear, location: 1.0)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                }
        }
        .frame(maxWidth: .infinity)
        .frame(height: Const.verticalFloatingTopBarOverlayHeight)
    }
    
    var body: some View {
        ZStack {
            Color.clear
            if #available(macOS 26.0, *) {
                EmptyView()
            } else {
                Rectangle().fill(Const.panelOverlay)
            }

            if vm.layoutMode == .vertical {
                HistoryListView()
                    .overlay(alignment: .top) {
                        verticalTopOverlay
                    }
            } else {
                VStack(spacing: 0) {
                    PanelResizeHandleView()

                    TopBarView()
                        .padding(.horizontal, Const.horizontalToolbarInset)
                        .padding(.top, Const.horizontalToolbarInset - Const.resizeHandleHeight)

                    HistoryListView()
                        .padding(.top, Const.horizontalToolbarListSpacing)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

#Preview {
    DeckContentView()
        .frame(width: 800, height: 300)
}
