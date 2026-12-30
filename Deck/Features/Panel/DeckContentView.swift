// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

struct DeckContentView: View {
    @State private var vm = DeckViewModel.shared

    var body: some View {
        ZStack {
            Color.clear
            if #available(macOS 26.0, *) {
                EmptyView()
            } else {
                Rectangle().fill(Const.panelOverlay)
            }

            if vm.layoutMode == .vertical {
                // Side by side: as an overlay the bar would be made anew, with its scroll position and its search
                // field, whenever the list gives way to the empty page.
                ZStack(alignment: .top) {
                    HistoryListView()

                    TopBarView()
                        // The tags go on to the other edge of the panel, which cuts them off.
                        .padding(.leading, Const.space8)
                        .padding(.top, Const.verticalFloatingTopBarTopPadding)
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
