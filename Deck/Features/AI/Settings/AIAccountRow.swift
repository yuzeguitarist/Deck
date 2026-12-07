// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI

struct AIAccountRow: View {
    let provider: AIProviderType
    @ObservedObject var store: AIAccountStore
    let onEdit: () -> Void

    var body: some View {
        let account = store.account(provider)
        SettingsItemRow(
            icon: SettingsItemIcon(source: provider.iconSource),
            title: provider.settingsTitle,
            subtitle: subtitle(account),
            isDimmed: account.status != .ready && account.status != .checking
        ) {
            HStack(spacing: 6) {
                trailing(account)
                SettingsMoreButton(entries: menuEntries)
            }
        }
    }

    @ViewBuilder
    private func trailing(_ account: AIAccountStore.Account) -> some View {
        if store.signingIn == provider {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Button(NSLocalizedString("取消", comment: "Cancel")) {
                    store.cancelSignIn()
                }
                .buttonStyle(SettingsButtonStyle())
            }
        } else {
            switch account.status {
            case .checking:
                ProgressView()
                    .controlSize(.small)
            case .signedOut:
                if provider.isAPIKey {
                    Button(NSLocalizedString("添加 Key", comment: "AI settings: add API key"), action: onEdit)
                        .buttonStyle(SettingsButtonStyle())
                } else {
                    Button(NSLocalizedString("登录", comment: "AI settings: sign in"), action: { store.signIn(provider) })
                        .buttonStyle(SettingsButtonStyle())
                }
            case .missingTool:
                Button(NSLocalizedString("安装", comment: "AI settings: install tool"), action: install)
                    .buttonStyle(SettingsButtonStyle())
            case .unreachable:
                Button(NSLocalizedString("重试", comment: "Retry"), action: { store.refresh(provider, forceModels: true) })
                    .buttonStyle(SettingsButtonStyle())
            case .ready, .failed:
                if store.refreshingModels.contains(provider) {
                    ProgressView()
                        .controlSize(.small)
                }
                if account.status == .ready, let usage = store.usage[provider] {
                    AIUsageButton(provider: provider, usage: usage, account: account)
                }
            }
        }
    }

    private func subtitle(_ account: AIAccountStore.Account) -> String? {
        if store.signingIn == provider {
            return provider == .chatgpt
                ? NSLocalizedString("正在等待浏览器授权...", comment: "AI settings: waiting browser auth")
                : NSLocalizedString("在终端里完成登录", comment: "AI settings: finish sign-in in Terminal")
        }
        switch account.status {
        case .checking:
            return account.email ?? account.detail
        case .ready:
            let identity = [account.email, account.plan].compactMap { $0 }.joined(separator: " · ")
            return identity.isEmpty ? (account.detail ?? provider.toolName) : identity
        case .signedOut:
            return provider.isAPIKey
                ? NSLocalizedString("未添加 API Key", comment: "AI settings: no API key saved")
                : NSLocalizedString("未登录", comment: "AI settings: not signed in")
        case .missingTool:
            return String(format: NSLocalizedString("未安装 %@", comment: "AI settings: tool not installed"), provider.toolName ?? provider.settingsTitle)
        case .unreachable:
            return String(format: NSLocalizedString("无法连接 %@", comment: "AI settings: server unreachable"), account.detail ?? "")
        case .failed(let message):
            return message
        }
    }

    private func menuEntries() -> [SettingsMenuEntry] {
        var entries: [SettingsMenuEntry] = [
            .item(NSLocalizedString("刷新", comment: "Reload"), icon: .symbol("arrow.clockwise")) {
                store.refresh(provider, forceModels: true)
            }
        ]
        if provider.isAPIKey || provider == .ollama {
            entries.append(.item(NSLocalizedString("编辑", comment: "Edit"), icon: .symbol("pencil"), action: onEdit))
        }
        if provider.isCommandLine {
            entries.append(.item(NSLocalizedString("在终端中登录", comment: "AI settings: sign in in Terminal"), icon: .symbol("terminal")) {
                store.signIn(provider)
            })
        }
        entries.append(.separator)
        entries.append(.destructive(
            provider == .chatgpt ? NSLocalizedString("退出登录", comment: "AI settings: sign out") : NSLocalizedString("移除", comment: "Settings: remove from list"),
            icon: .symbol(provider == .chatgpt ? "rectangle.portrait.and.arrow.right" : "trash")
        ) {
            store.remove(provider)
        })
        return entries
    }

    private func install() {
        guard let tool = AgentCLITool(provider: provider) else { return }
        do {
            try AgentCLI.openInTerminal(URL(fileURLWithPath: "/bin/zsh"), ["-l", "-c", tool.installCommand])
        } catch {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(tool.installCommand, forType: .string)
        }
        store.refresh(provider)
    }
}
