// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI

/// A page of the user guide that explains a settings page.
struct SettingsGuide: Identifiable {
    let title: String
    let url: URL

    var id: URL { url }

    init(_ path: String, section: (en: String, zh: String)? = nil, title: String = SettingsGuide.defaultTitle) {
        self.title = title
        self.url = DeckSupportLinks.docs(path, section: section)
    }

    static var defaultTitle: String {
        NSLocalizedString("使用指南", comment: "Settings: link to the guide of this page")
    }
}

extension SettingsTab {
    /// The guides linked at the end of this tab's page.
    var guides: [SettingsGuide] {
        switch self {
        case .keyboard: [SettingsGuide("reference/keyboard-shortcuts")]
        case .privacy: [SettingsGuide("guides/privacy")]
        case .storage: [SettingsGuide("guides/history")]
        case .aiAssistant: [SettingsGuide("automation/ai-assistant")]
        case .smartRules: [SettingsGuide("automation/smart-rules")]
        case .templateLibrary: [SettingsGuide("guides/paste", section: (en: "template-library", zh: "模版库"))]
        case .cursorAssistant: [SettingsGuide("guides/paste", section: (en: "cursor-assistant", zh: "光标助手"))]
        case .cliBridge: [
            SettingsGuide("automation/cli", title: NSLocalizedString("命令行使用指南", comment: "Deck CLI: CLI docs")),
            SettingsGuide("automation/mcp", title: NSLocalizedString("MCP 使用指南", comment: "Deck CLI: MCP docs"))
        ]
        case .lanSharing: [SettingsGuide("guides/lan-sharing")]
        case .general, .about, .contextAware, .scriptPlugins, .orbit, .cloudSync: []
        }
    }
}

/// The card of guide links that ends a page. A page without a guide has no card.
struct SettingsGuideSection: View {
    @Environment(\.settingsPageGuides) private var guides

    var body: some View {
        if !guides.isEmpty {
            SettingsSection {
                ForEach(guides) { guide in
                    SettingsLinkRow(title: guide.title, opensExternally: true, showDivider: guide.id != guides.last?.id) {
                        NSWorkspace.shared.open(guide.url)
                    }
                }
            }
        }
    }
}

private struct SettingsPageGuidesKey: EnvironmentKey {
    static let defaultValue: [SettingsGuide] = []
}

extension EnvironmentValues {
    /// Guides of the current page. Pages further in have none.
    var settingsPageGuides: [SettingsGuide] {
        get { self[SettingsPageGuidesKey.self] }
        set { self[SettingsPageGuidesKey.self] = newValue }
    }
}
