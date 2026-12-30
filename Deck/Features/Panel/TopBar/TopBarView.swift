// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

struct TopBarView: View {
    @State private var vm = DeckViewModel.shared
    @State private var updateService = UpdateService.shared
    @State private var monitorStorage = SearchBarMonitorStorage()

    private var isVerticalSearch: Bool {
        guard vm.layoutMode == .vertical else { return false }
        let hasQuery = !vm.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return vm.focusArea == .search || hasQuery || vm.isRulePickerPresented
    }

    var body: some View {
        HStack(spacing: Const.space12) {
            SearchFieldView(monitorStorage: monitorStorage)
                .offset(x: vm.layoutMode == .vertical ? 3 : 0)
                .layoutPriority(1)

            if isVerticalSearch {
                SearchCloseButton()
                    .offset(x: 3)
                    .transition(.opacity)
            } else {
                TagChipsView(monitorStorage: monitorStorage, endsAtPanelEdge: vm.layoutMode == .vertical)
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
        .animation(.easeOut(duration: 0.16), value: isVerticalSearch)
    }
}

#Preview {
    TopBarView()
        .frame(width: 800)
        .padding()
        .background(Color.black.opacity(0.3))
}
