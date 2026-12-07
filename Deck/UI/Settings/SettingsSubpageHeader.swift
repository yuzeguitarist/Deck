// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

/// The title of a page further in, with its actions on the right.
struct SettingsSubpageHeader<Actions: View>: View {
    let title: String
    let actions: Actions

    init(title: String, @ViewBuilder actions: () -> Actions) {
        self.title = title
        self.actions = actions()
    }

    var body: some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.system(size: 20, weight: .bold))
                .foregroundStyle(SettingsColors.textPrimary)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 12)
            actions
        }
        .padding(.horizontal, SettingsMetrics.rowHorizontalPadding)
        .padding(.top, 10)
    }
}

extension SettingsSubpageHeader where Actions == EmptyView {
    init(title: String) {
        self.init(title: title) { EmptyView() }
    }
}
