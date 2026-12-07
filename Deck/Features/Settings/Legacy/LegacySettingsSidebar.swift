// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

/// The pre-macOS 27 sidebar search placement.
struct LegacySettingsSidebar: View {
    var body: some View {
        GeometryReader { geometry in
            let contentTop = geometry.frame(in: .global).minY
            let sidebar = SettingsSidebar()
                .environment(\.legacySidebarBlurRange, (contentTop - 23)...(contentTop + 9))
                .scrollIndicators(.never)
                .background {
                    LegacySidebarSplitViewGuard()
                }

            if #available(macOS 26.0, *) {
                sidebar
            } else {
                sidebar
                    .safeAreaInset(edge: .top, spacing: 0) {
                        LegacySettingsSearchBar()
                    }
            }
        }
    }
}

struct LegacySettingsSearchBar: View {
    @EnvironmentObject private var navigation: SettingsNavigationState

    var body: some View {
        LegacySettingsSearchField(
            text: $navigation.searchQuery,
            blurRequest: navigation.searchBlurRequest
        )
        .frame(height: 28)
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
    }
}
