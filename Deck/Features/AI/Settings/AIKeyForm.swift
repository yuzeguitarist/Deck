// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

struct AIKeyForm: Equatable {
    let provider: AIProviderType
    /// For a local server: the app the person picked from the add menu.
    var localClient: LocalAIClient?
}

/// Adding or changing an API key or a local server, inline under the accounts.
struct AIKeyFormRows: View {
    let form: AIKeyForm
    let onFinish: (_ saved: Bool) -> Void
    @State private var key = ""
    @State private var baseURL = ""
    @State private var localClient = LocalAIClient.configured
    @State private var failed = false

    var body: some View {
        Group {
            SettingsItemRow(
                icon: SettingsItemIcon(source: form.provider == .ollama ? localClient.iconSource : form.provider.iconSource),
                title: form.provider == .ollama ? localClient.title : form.provider.settingsTitle
            )

            if form.provider == .ollama {
                SettingsRow(title: NSLocalizedString("本地客户端", comment: "AI settings: local client")) {
                    SettingsMenuPicker(
                        selection: $localClient,
                        options: LocalAIClient.allCases.map { ($0, $0.title) }
                    )
                }
                .onChange(of: localClient) { _, client in
                    baseURL = client.defaultBaseURL
                }
            }

            if form.provider == .ollama || form.provider == .openaiAPI || form.provider == .anthropic {
                SettingsRow(title: NSLocalizedString("API 接口地址", comment: "AI settings: API base URL")) {
                    SettingsTextField(placeholder: defaultBaseURL, text: $baseURL, monospaced: true)
                        .frame(width: SettingsMetrics.fieldWidth + 40)
                }
            }

            SettingsRow(
                title: form.provider == .ollama
                    ? NSLocalizedString("API Token（可选）", comment: "AI settings: optional token")
                    : NSLocalizedString("API Token", comment: "AI settings: API token"),
                subtitle: failed ? NSLocalizedString("无法保存到钥匙串，请稍后重试。", comment: "AI settings: key save failed") : nil
            ) {
                SettingsSecureField(
                    placeholder: placeholder,
                    text: $key,
                    onSubmit: save
                )
                .frame(width: SettingsMetrics.fieldWidth + 40)
            }

            HStack(spacing: 8) {
                Spacer(minLength: 0)
                Button(NSLocalizedString("取消", comment: "Cancel")) {
                    onFinish(false)
                }
                .buttonStyle(SettingsButtonStyle())
                Button(NSLocalizedString("保存", comment: "Save"), action: save)
                    .buttonStyle(SettingsButtonStyle(role: .primary))
                    .disabled(form.provider != .ollama && key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(.horizontal, SettingsMetrics.rowHorizontalPadding)
            .padding(.vertical, 10)

            SettingsDivider()
        }
        .onAppear(perform: load)
    }

    private var defaultBaseURL: String {
        switch form.provider {
        case .anthropic: return "https://api.anthropic.com/v1"
        case .ollama: return localClient.defaultBaseURL
        default: return "https://api.openai.com/v1"
        }
    }

    private var placeholder: String {
        form.provider == .ollama
            ? NSLocalizedString("仅在服务开启认证时填写", comment: "AI settings: local token hint")
            : NSLocalizedString("输入 API Token", comment: "AI settings: enter API token")
    }

    private func load() {
        let configuration = AIProviderConfiguration.fromUserDefaults()
        switch form.provider {
        case .openaiAPI: baseURL = configuration.openAIBaseURL
        case .anthropic: baseURL = configuration.anthropicBaseURL
        case .ollama:
            if let picked = form.localClient, picked != configuration.localAIClient {
                localClient = picked
                baseURL = picked.defaultBaseURL
            } else {
                localClient = configuration.localAIClient
                baseURL = configuration.ollamaBaseURL
            }
        default: baseURL = ""
        }
    }

    private func save() {
        if form.provider == .ollama {
            var configuration = AIProviderConfiguration.fromUserDefaults()
            configuration.localAIClient = localClient
            configuration.persistToUserDefaults()
        }
        let ok = AIAccountStore.shared.saveKey(key, baseURL: baseURL.isEmpty ? defaultBaseURL : baseURL, for: form.provider)
        failed = !ok
        if ok { onFinish(true) }
    }
}
