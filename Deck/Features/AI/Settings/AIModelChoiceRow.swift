// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

private struct AIModelOptionValue: Hashable {
    var provider: AIProviderType?
    var model: String
}

/// A default model: the model, grouped by account, and its effort when the model has one.
struct AIModelChoiceRow: View {
    let title: String
    let subtitle: String
    @Binding var choice: AIModelChoice?
    @ObservedObject var store: AIAccountStore
    /// When set, the first option leaves the choice empty and follows another default.
    let followTitle: String?
    var showDivider = true

    var body: some View {
        SettingsRow(title: title, subtitle: subtitle, showDivider: showDivider) {
            HStack(spacing: 8) {
                if let model = selectedModel, !model.efforts.isEmpty, let choice {
                    SettingsMenuPicker(
                        selection: Binding(
                            get: { choice.effort },
                            set: { effort in
                                var updated = choice
                                updated.effort = effort
                                self.choice = updated
                            }
                        ),
                        items: [SettingsMenuOption("", NSLocalizedString("自动", comment: "AI settings: automatic effort"))]
                            + model.efforts.map { SettingsMenuOption($0, AIModelEfforts.title($0)) },
                        style: .field(minimumWidth: 92)
                    )
                    .fixedSize()
                }
                SettingsMenuPicker(
                    selection: Binding(
                        get: { AIModelOptionValue(provider: choice?.provider, model: choice?.model ?? "") },
                        set: { value in
                            guard let provider = value.provider else {
                                choice = nil
                                return
                            }
                            let efforts = store.models(for: provider).first { $0.id == value.model }?.efforts ?? []
                            let keptEffort = choice?.effort ?? ""
                            choice = AIModelChoice(
                                provider: provider,
                                model: value.model,
                                effort: efforts.contains(keptEffort) ? keptEffort : ""
                            )
                        }
                    ),
                    items: options,
                    style: .field(minimumWidth: 200),
                    unlistedSelectionTitle: unlistedTitle
                )
                .frame(maxWidth: 240)
            }
        }
    }

    private var selectedModel: AIModelInfo? {
        guard let choice else { return nil }
        return store.models(for: choice.provider).first { $0.id == choice.model }
    }

    private var unlistedTitle: String? {
        guard let choice else { return followTitle }
        return choice.model.isEmpty ? choice.provider.settingsTitle : choice.model
    }

    private var options: [SettingsMenuOption<AIModelOptionValue>] {
        var result: [SettingsMenuOption<AIModelOptionValue>] = []
        if let followTitle {
            result.append(SettingsMenuOption(AIModelOptionValue(provider: nil, model: ""), followTitle))
        }
        for provider in store.providers {
            var models = store.models(for: provider)
            if models.isEmpty {
                let fallback = AIProviderConfiguration.fromUserDefaults().model(for: provider)
                guard !fallback.isEmpty else { continue }
                models = [AIModelInfo(id: fallback, name: fallback)]
            }
            for (index, model) in models.enumerated() {
                result.append(SettingsMenuOption(
                    AIModelOptionValue(provider: provider, model: model.id),
                    model.name,
                    icon: provider.menuIcon,
                    header: index == 0 ? provider.settingsTitle : nil,
                    isEnabled: store.isUsable(provider)
                ))
            }
        }
        return result
    }
}

enum AIModelEfforts {
    static func title(_ effort: String) -> String {
        switch effort {
        case "minimal": return NSLocalizedString("最低", comment: "AI effort: minimal")
        case "low": return NSLocalizedString("低", comment: "AI effort: low")
        case "medium": return NSLocalizedString("中", comment: "AI effort: medium")
        case "high": return NSLocalizedString("高", comment: "AI effort: high")
        case "xhigh": return NSLocalizedString("超高", comment: "AI effort: extra high")
        case "max": return NSLocalizedString("最高", comment: "AI effort: max")
        case "ultra": return NSLocalizedString("Ultra", comment: "AI effort: ultra")
        default: return effort
        }
    }
}
