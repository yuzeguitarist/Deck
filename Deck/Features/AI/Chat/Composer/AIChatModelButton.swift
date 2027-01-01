// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI

/// Who answers, how hard it thinks and what it may do without asking, behind one button.
struct AIChatModelButton: View {
    let model: AIChatModel
    @ObservedObject var accounts: AIAccountStore
    let width: CGFloat
    @State private var menu = AIChatMenu()

    private static let nameFont = NSFont.systemFont(ofSize: 12.5, weight: .medium)
    private static let effortFont = NSFont.systemFont(ofSize: 12.5)
    private static let spacing: CGFloat = 5
    private static let chevronWidth: CGFloat = 9
    private static let inset: CGFloat = 11

    var body: some View {
        let title = Self.title(accounts)
        Button(action: open) {
            HStack(spacing: Self.spacing) {
                Text(title.name)
                    .font(Font(Self.nameFont))
                    .foregroundStyle(AIChatColors.text)
                    .truncationMode(.middle)
                if let effort = title.effort {
                    Text(effort)
                        .font(Font(Self.effortFont))
                        .foregroundStyle(AIChatColors.secondary)
                        .fixedSize()
                }
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(AIChatColors.tertiary)
                    .frame(width: Self.chevronWidth)
            }
            .lineLimit(1)
            .padding(.horizontal, Self.inset)
            .frame(width: width, height: AIChatMetrics.buttonSize, alignment: .trailing)
        }
        .buttonStyle(AIChatCapsuleButtonStyle(isOn: menu.isOpen))
        .background(AIChatMenuAnchor(menu: menu, open: open))
        .tip(AIChatTip(
            NSLocalizedString("模型与权限", comment: "AI chat: button for the model, its effort and its permissions"),
            detail: NSLocalizedString("选择模型、思考强度和操作权限", comment: "AI chat tip: what the model button is for")
        ))
        .accessibilityLabel(NSLocalizedString("模型与权限", comment: "AI chat: button for the model, its effort and its permissions"))
        .accessibilityValue([title.name, title.effort].compactMap { $0 }.joined(separator: " "))
    }

    private func open() {
        if accounts.providers.isEmpty {
            model.openAccountSettings()
        } else {
            menu.toggle(entries, isTrailing: true)
        }
    }

    /// The model's name, and the effort when one is set.
    static func title(_ accounts: AIAccountStore) -> (name: String, effort: String?) {
        guard !accounts.providers.isEmpty else { return (NSLocalizedString("添加账户", comment: "AI chat: there is no account yet"), nil) }
        let choice = accounts.selection
        let listed = accounts.models(for: choice.provider).first { $0.id == choice.model }
        let name = listed?.name ?? (choice.model.isEmpty ? choice.provider.settingsTitle : choice.model)
        return (name, choice.effort.isEmpty ? nil : AIModelEfforts.title(choice.effort))
    }

    static func width(_ accounts: AIAccountStore, limit: CGFloat) -> CGFloat {
        func width(_ text: String, _ font: NSFont) -> CGFloat { ceil((text as NSString).size(withAttributes: [.font: font]).width) + 1 }
        let title = title(accounts)
        let effort = title.effort.map { width($0, effortFont) + spacing } ?? 0
        return min(limit, width(title.name, nameFont) + effort + spacing + chevronWidth + inset * 2)
    }

    // MARK: - Menu

    /// More models than this are behind an entry of their own.
    private static let modelLimit = 6

    /// The models of the account in use, the other accounts, and what else is set for an answer.
    private var entries: [SettingsMenuEntry] {
        let provider = accounts.selection.provider
        var entries = models(of: provider)
        if entries.count > Self.modelLimit {
            let first = entries.prefix(Self.modelLimit - 1)
            let chosen = first.contains { $0.isChecked } ? nil : entries.first { $0.isChecked }
            entries = [chosen].compactMap { $0 } + first.prefix(Self.modelLimit - (chosen == nil ? 1 : 2))
            entries.append(.submenu(
                NSLocalizedString("更多模型", comment: "AI chat menu: all models of an account"), searchName: provider.settingsTitle, .entries { models(of: provider) }
            ))
        }
        let others = accounts.providers.filter { $0 != provider }.map(entry(for:))
        let account = SettingsMenuEntry.item(NSLocalizedString("管理账户…", comment: "AI chat menu: open the AI accounts in settings"), action: model.openAccountSettings)
        guard !others.isEmpty else { return entries + [.separator] + settings + [account] }
        return entries + [.separator] + others + [account, .separator] + settings
    }

    private func models(of provider: AIProviderType) -> [SettingsMenuEntry] {
        let choice = accounts.selection
        var models = accounts.models(for: provider)
        if models.isEmpty { models = [AIModelInfo(id: "", name: provider.settingsTitle)] }
        return models.map { listed in
            .item(listed.name, isChecked: choice.provider == provider && choice.model == listed.id, isEnabled: accounts.isUsable(provider)) {
                accounts.select(AIModelChoice(provider: provider, model: listed.id, effort: listed.efforts.contains(choice.effort) ? choice.effort : ""))
            }
        }
    }

    private func entry(for provider: AIProviderType) -> SettingsMenuEntry {
        guard accounts.isUsable(provider) else { return .item(provider.settingsTitle, action: model.openAccountSettings) }
        let models = models(of: provider)
        guard models.count > 1 else { return models[0] }
        return .submenu(provider.settingsTitle, .entries { models })
    }

    private var settings: [SettingsMenuEntry] {
        let choice = accounts.selection
        var settings: [SettingsMenuEntry] = []
        let efforts = accounts.models(for: choice.provider).first { $0.id == choice.model }?.efforts ?? []
        if !efforts.isEmpty {
            let name = { (effort: String) in effort.isEmpty ? NSLocalizedString("自动", comment: "AI settings: automatic effort") : AIModelEfforts.title(effort) }
            settings.append(.submenu(NSLocalizedString("思考强度", comment: "AI chat menu: reasoning effort"), value: name(choice.effort), .entries {
                [.note(NSLocalizedString("强度越高，回复越详尽，耗时和用量也越多。", comment: "AI chat menu: what the reasoning effort does"))] + ([""] + efforts).map { effort in
                    .item(name(effort), isChecked: effort == choice.effort) {
                        accounts.select(AIModelChoice(provider: choice.provider, model: choice.model, effort: effort))
                    }
                }
            }))
        }
        let permissions = DeckUserDefaults.aiPermissionMode
        settings.append(.submenu(NSLocalizedString("操作权限", comment: "AI settings: what the AI may do without asking"), value: permissions.title, .entries {
            AIPermissionMode.allCases.map { mode in
                .item(mode.title, subtitle: mode.explanation, isChecked: mode == permissions) { DeckUserDefaults.aiPermissionMode = mode }
            }
        }))
        if let usage { settings.append(usage) }
        return settings
    }

    /// How much of the plan and of the model's context is used.
    private var usage: SettingsMenuEntry? {
        let provider = accounts.selection.provider
        let plan = accounts.usage[provider]
        let context = model.thread.isEmpty ? nil : model.thread.contextUsage?.usageRatio
        guard let shown = plan?.fullest(at: Date())?.used ?? context else { return nil }
        return .submenu(NSLocalizedString("用量", comment: "AI chat menu: how much of the plan and the context is used"), value: "\(Int((shown * 100).rounded()))%", .card {
            AnyView(AIUsageCard(title: AIUsageCard.title(provider, usage: plan, account: accounts.account(provider)), context: context, usage: plan))
        })
    }
}
