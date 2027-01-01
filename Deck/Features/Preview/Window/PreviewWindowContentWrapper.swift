// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

struct PreviewWindowContentWrapper: View {
    @Bindable var viewModel: PreviewContentViewModel
    unowned let owner: any PreviewOwner

    var body: some View {
        ZStack(alignment: .bottom) {
            if let item = viewModel.item {
                PreviewWindowContent(
                    item: item,
                    size: viewModel.size,
                    owner: owner
                )
            } else {
                Color.clear
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
    }
}
