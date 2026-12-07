// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Combine
import Darwin
import ServiceManagement
import SwiftUI

enum AppLanguage: String, CaseIterable, Identifiable {
    case system = "system"
    case zhHans = "zh-Hans"
    case zhHant = "zh-Hant"
    case english = "en"
    case german = "de"
    case french = "fr"
    case japanese = "ja"
    case korean = "ko"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .system: return NSLocalizedString("跟随系统", comment: "Language: Follow System")
        case .zhHans: return NSLocalizedString("简体中文", comment: "Simplified Chinese")
        case .zhHant: return NSLocalizedString("繁体中文", comment: "Traditional Chinese")
        case .english: return NSLocalizedString("English", comment: "English")
        case .german: return NSLocalizedString("Deutsch", comment: "German")
        case .french: return NSLocalizedString("法语", comment: "French")
        case .japanese: return NSLocalizedString("日语", comment: "Japanese")
        case .korean: return NSLocalizedString("韩语", comment: "Korean")
        }
    }

    static var current: AppLanguage {
        guard let languages = UserDefaults.standard.array(forKey: "AppleLanguages") as? [String],
              let first = languages.first else {
            return .system
        }

        if first.hasPrefix("zh-Hans") { return .zhHans }
        if first.hasPrefix("zh-Hant") { return .zhHant }
        if first.hasPrefix("en") { return .english }
        if first.hasPrefix("de") { return .german }
        if first.hasPrefix("fr") { return .french }
        if first.hasPrefix("ja") { return .japanese }
        if first.hasPrefix("ko") { return .korean }
        return .system
    }

    func apply() {
        if self == .system {
            UserDefaults.standard.removeObject(forKey: "AppleLanguages")
        } else {
            UserDefaults.standard.set([rawValue], forKey: "AppleLanguages")
        }
        UserDefaults.standard.synchronize()
    }
}
