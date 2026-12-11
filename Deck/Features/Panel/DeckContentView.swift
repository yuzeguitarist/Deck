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

        // Single material pass + matching scrim gradient replaces 4 stacked live blur layers.
        return ZStack {
            Rectangle()
                .fill(.ultraThickMaterial)
                .mask {
                    LinearGradient(
                        stops: [
                            .init(color: .black, location: 0.0),
                            .init(color: .black.opacity(0.92), location: toolbarBottom * 0.25),
                            .init(color: .black.opacity(0.55), location: toolbarBottom),
                            .init(color: .black.opacity(0.16), location: min(0.86, toolbarBottom + 0.2)),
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
                            .init(color: .black.opacity(0.76), location: toolbarBottom * 0.30),
                            .init(color: .black.opacity(0.38), location: toolbarBottom),
                            .init(color: .black.opacity(0.10), location: min(0.86, toolbarBottom + 0.2)),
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
