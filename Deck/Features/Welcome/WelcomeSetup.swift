// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

/// What to choose before using Deck.
struct WelcomeSetup: View {
    @Bindable var model: WelcomeModel
    @State private var retention = DeckUserDefaults.historyRetentionDays

    var body: some View {
        SettingsCard {
            SettingsToggleRow(
                title: NSLocalizedString("登录时打开", comment: "Launch at login"),
                subtitle: NSLocalizedString("Mac 重新启动后继续保存复制的内容", comment: "Welcome: launch at login"),
                isOn: $model.opensAtLogin
            )
            SettingsToggleRow(
                title: NSLocalizedString("在后台保持活跃", comment: "Setting that keeps macOS from slowing Deck down in the background"),
                subtitle: NSLocalizedString("避免 macOS 在后台减慢 Deck", comment: "Welcome: stay active in the background"),
                isOn: $model.staysActive
            )
            SettingsRow(
                title: NSLocalizedString("键盘快捷键", comment: "Welcome: shortcut that shows Deck"),
                subtitle: NSLocalizedString("在任何 App 中显示 Deck", comment: "Welcome: shortcut that shows Deck")
            ) {
                ShortcutRecorderView("app_launch")
            }
            SettingsPickerRow(
                title: NSLocalizedString("保留时间", comment: "Retention period"),
                subtitle: NSLocalizedString("自动删除更早的记录", comment: "Welcome: retention period"),
                selection: $retention,
                options: HistoryRetention.allCases.map { ($0.rawValue, $0.displayName) },
                showDivider: false
            )
            .onChange(of: retention) { _, newValue in
                DeckUserDefaults.historyRetentionDays = newValue
            }
        }
        .multilineTextAlignment(.leading)
    }
}
