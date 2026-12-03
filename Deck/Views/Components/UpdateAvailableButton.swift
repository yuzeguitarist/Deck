// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Combine
import SwiftUI

struct UpdateAvailableButton: View {
    @State private var isHovering = false
    let update: UpdateInfo

    var body: some View {
        Button {
            MainWindowController.shared.setPresented(false, animated: true) {
                UpdatePromptWindowController.shared.show(update: update)
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.system(size: 12, weight: .medium))
                Text("Deck \(update.tag) 发布啦！点此处安装更新")
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, Const.space8)
            .frame(height: Const.horizontalToolbarHeight)
            .background {
                Capsule(style: .continuous)
                    .fill(isHovering ? Const.adaptiveGray(0.08, darkOpacity: 0.15) : Color.clear)
            }
        }
        .buttonStyle(.plain)
        .contentShape(Capsule(style: .continuous))
        .onHover { hovering in
            isHovering = hovering
        }
        .deckPanelTooltip(String(localized: "有新版本可更新"), placement: .top)
        .transition(.opacity.combined(with: .move(edge: .trailing)))
    }
}
