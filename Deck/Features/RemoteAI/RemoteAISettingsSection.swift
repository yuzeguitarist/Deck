// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

/// Whether the person's iPhone may ask the AI of this Mac.
struct RemoteAISettingsSection: View {
    @State private var isOn = DeckUserDefaults.remoteAIEnabled
    @State private var worksWhenLocked = DeckUserDefaults.remoteAIWhenLocked

    private var asksAboutLock: Bool { isOn && DeckUserDefaults.securityModeEnabled }

    var body: some View {
        SettingsSection(
            footer: NSLocalizedString(
                "此 Mac 使用自己的 AI 账户回复，提问和回复通过你的 iCloud 加密传输。删除内容前，会在 iPhone 上请求确认。", comment: "AI on iPhone: how it works")
        ) {
            SettingsToggleRow(
                title: NSLocalizedString("在 iPhone 上使用 Deck AI", comment: "AI on iPhone: switch"),
                isOn: $isOn,
                showDivider: asksAboutLock
            )
            .onChange(of: isOn) { _, isOn in RemoteAIService.shared.isOn = isOn }

            if asksAboutLock {
                SettingsToggleRow(
                    title: NSLocalizedString("锁定时允许访问", comment: "AI on iPhone: switch, also while the clipboard history is locked"),
                    subtitle: NSLocalizedString("无需在 Mac 上解锁剪贴板历史", comment: "AI on iPhone: what the switch for a locked history does"),
                    isOn: $worksWhenLocked,
                    showDivider: false
                )
                .onChange(of: worksWhenLocked) { _, works in DeckUserDefaults.remoteAIWhenLocked = works }
            }
        }
    }
}
