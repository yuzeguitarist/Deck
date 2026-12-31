// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

struct SettingsDetailView: View {
    @EnvironmentObject private var navigation: SettingsNavigationState

    var body: some View {
        ZStack {
            SettingsPageRouter(location: navigation.location)
                .environment(\.settingsCurrentPageTab, navigation.selectedTab)
                .environment(\.settingsPageGuides, navigation.location.subpage == nil ? navigation.selectedTab.guides : [])
                .id(navigation.location)
                .transition(.identity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .settingsMenuHost()
    }
}

private struct SettingsPageRouter: View {
    let location: SettingsLocation

    var body: some View {
        switch location.subpage {
        case .smartRule(let id):
            SmartRuleEditorPage(ruleID: id)
        case .templateLibrary(let id):
            TemplateLibraryDetailPage(libraryID: id)
        case .pluginGuide:
            ScriptPluginGuidePage()
        case .statistics:
            UsageStatisticsPage()
        case .clipboardMigration:
            ClipboardMigrationPage()
        case nil:
            page(for: location.tab)
        }
    }

    @ViewBuilder
    private func page(for tab: SettingsTab) -> some View {
        switch tab {
        case .general:
            GeneralSettingsView()
        case .keyboard:
            KeyboardSettingsView()
        case .privacy:
            PrivacySettingsView()
        case .storage:
            StorageSettingsView()
        case .about:
            AboutSettingsView()
        case .aiAssistant:
            AISettingsView()
        case .smartRules:
            SmartRulesView()
        case .templateLibrary:
            TemplateLibrarySettingsView()
        case .cursorAssistant:
            CursorAssistantSettingsView()
        case .contextAware:
            ContextAwareSettingsView()
        case .scriptPlugins:
            ScriptPluginsSettingsView()
        case .cliBridge:
            CLIBridgeSettingsView()
        case .orbit:
            OrbitSettingsView()
        case .cloudSync:
            CloudSyncSettingsView()
        case .lanSharing:
            LANSharingSettingsView()
        }
    }
}
