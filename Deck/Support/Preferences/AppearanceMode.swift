// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

enum AppearanceMode: Int, CaseIterable, Identifiable {
    case system = 0
    case light = 1
    case dark = 2
    
    var id: Int { rawValue }
    
    var displayName: String {
        switch self {
        case .system: return NSLocalizedString("跟随系统", comment: "Follow System")
        case .light: return NSLocalizedString("浅色", comment: "Light")
        case .dark: return NSLocalizedString("深色", comment: "Dark")
        }
    }
}
