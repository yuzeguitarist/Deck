// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI
import Combine
import AppKit

struct TopBarView: View {
    @State private var vm = DeckViewModel.shared
    @State private var updateService = UpdateService.shared
    @State private var monitorStorage = SearchBarMonitorStorage()

    private var shouldHideTrailingAreaInVerticalSearch: Bool {
        guard vm.layoutMode == .vertical else { return false }
        let hasQuery = !vm.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return vm.focusArea == .search || hasQuery || vm.isRulePickerPresented
    }

    var body: some View {
        HStack(spacing: Const.space12) {
            SearchFieldView(monitorStorage: monitorStorage)
                .offset(x: vm.layoutMode == .vertical ? 3 : 0)
                .layoutPriority(1)

            if !shouldHideTrailingAreaInVerticalSearch {
                TagChipsView(monitorStorage: monitorStorage)
                    .frame(minWidth: vm.layoutMode == .horizontal ? TagChipMetrics.minimumScrollWidth : nil)

                if vm.layoutMode == .horizontal {
                    HStack(spacing: Const.space8) {
                        PanelActionStripView()
                        if let update = updateService.availableUpdate {
                            UpdateAvailableButton(update: update)
                        }
                    }
                    .layoutPriority(2)
                }
            }
        }
        .frame(height: vm.layoutMode == .vertical ? Const.verticalFloatingTopBarHeight : Const.horizontalToolbarHeight)
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(.easeOut(duration: 0.16), value: shouldHideTrailingAreaInVerticalSearch)
    }
}

#Preview {
    TopBarView()
        .frame(width: 800)
        .padding()
        .background(Color.black.opacity(0.3))
}
