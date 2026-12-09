// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

enum SettingsTab: String, CaseIterable, Identifiable {
    // General
    case general
    case keyboard
    case privacy
    case storage
    case about
    // Features
    case aiAssistant
    case smartRules
    case templateLibrary
    case cursorAssistant
    case contextAware
    case scriptPlugins
    case cliBridge
    case orbit
    // Connections
    case cloudSync
    case lanSharing

    var id: String { rawValue }

    enum Group: CaseIterable {
        case basics
        case features
        case connections
    }

    var group: Group {
        switch self {
        case .general, .keyboard, .privacy, .storage, .about:
            return .basics
        case .aiAssistant, .smartRules, .templateLibrary, .cursorAssistant, .contextAware, .scriptPlugins, .cliBridge, .orbit:
            return .features
        case .cloudSync, .lanSharing:
            return .connections
        }
    }

    /// The pages of this build.
    static let available = allCases.filter { $0 != .cloudSync || CloudSyncService.isAvailable }

    static func tabs(in group: Group) -> [SettingsTab] {
        available.filter { $0.group == group }
    }

    var displayName: String {
        switch self {
        case .general: return NSLocalizedString("通用", comment: "Settings tab: General")
        case .keyboard: return NSLocalizedString("快捷键", comment: "Settings tab: Keyboard")
        case .privacy: return NSLocalizedString("隐私与安全", comment: "Settings tab: Privacy & Security")
        case .storage: return NSLocalizedString("存储", comment: "Settings tab: Storage")
        case .about: return NSLocalizedString("关于", comment: "Settings tab: About")
        case .aiAssistant: return NSLocalizedString("AI 助手", comment: "Settings tab: AI Assistant")
        case .smartRules: return NSLocalizedString("智能规则", comment: "Settings tab: Smart Rules")
        case .templateLibrary: return NSLocalizedString("模版库", comment: "Settings tab: Template Library")
        case .cursorAssistant: return NSLocalizedString("光标助手", comment: "Settings tab: Cursor Assistant")
        case .contextAware: return NSLocalizedString("上下文感知", comment: "Settings tab: Context Aware")
        case .scriptPlugins: return NSLocalizedString("脚本插件", comment: "Settings tab: Script Plugins")
        case .cliBridge: return NSLocalizedString("Deck CLI", comment: "Settings tab: Deck CLI")
        case .orbit: return NSLocalizedString("Orbit", comment: "Settings tab: Orbit")
        case .cloudSync: return NSLocalizedString("iCloud 同步", comment: "iCloud sync")
        case .lanSharing: return NSLocalizedString("局域网", comment: "Settings tab: LAN Sharing")
        }
    }

    var icon: String {
        switch self {
        case .general: return "gearshape.fill"
        case .keyboard: return "command"
        case .privacy: return "hand.raised.fill"
        case .storage: return "internaldrive.fill"
        case .about: return "info"
        case .aiAssistant: return "sparkles"
        case .smartRules: return "wand.and.stars"
        case .templateLibrary: return "square.on.square.fill"
        case .cursorAssistant: return "cursorarrow.rays"
        case .contextAware: return "square.stack.3d.up.fill"
        case .scriptPlugins: return "curlybraces"
        case .cliBridge: return "terminal.fill"
        case .orbit: return "circle.dashed"
        case .cloudSync: return "icloud.fill"
        case .lanSharing: return "wifi"
        }
    }

    /// Sidebar icon tile: neutral gray/white for General, colored gradient for Features/Connections.
    var tile: SettingsTabTile {
        switch self {
        case .general, .keyboard, .privacy, .storage:
            return .neutral
        case .about:
            return .appIcon
        case .aiAssistant: return .gradient(top: "FF7A6B", bottom: "E8384F")
        case .smartRules: return .gradient(top: "B98BFF", bottom: "8B4CF0")
        case .templateLibrary: return .gradient(top: "FFB84D", bottom: "FF8A00")
        case .cursorAssistant: return .gradient(top: "FF80BF", bottom: "E8489A")
        case .contextAware: return .gradient(top: "8A93FF", bottom: "5A5FE6")
        case .scriptPlugins: return .gradient(top: "FFD45C", bottom: "F2A900")
        case .cliBridge: return .gradient(top: "62626A", bottom: "2E2E33")
        case .orbit: return .orbitIcon
        case .cloudSync: return .gradient(top: "5EDB7E", bottom: "26B04A")
        case .lanSharing: return .gradient(top: "56B8FF", bottom: "0A7AF0")
        }
    }
}

enum SettingsTabTile {
    case neutral
    case appIcon
    /// Orbit's own app icon.
    case orbitIcon
    case gradient(top: String, bottom: String)
}
