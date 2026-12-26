// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Foundation

// MARK: - Rule token characters

/// Characters used to persist rule tokens in `DeckViewModel.query`.
/// Notes:
/// - Uses the Unicode Private Use Area; normal input methods do not produce it.
/// - The UI renders it as an NSTextAttachment (colored pill).
enum SearchRuleToken {
    static let app: Character = "\u{E000}"
    static let date: Character = "\u{E001}"
    static let type: Character = "\u{E002}"
    static let lang: Character = "\u{E003}"
    static let size: Character = "\u{E004}"
    /// Rule prefix marker: only prefixes inserted via the "/" trigger are parsed.
    /// Uses zero-width characters so visible input is unaffected.
    static let marker: Character = "\u{2063}"
}

// MARK: - Rule kinds / values

enum SearchRuleKind: Identifiable, Equatable, CaseIterable {
    case date
    case dateExclude
    case app
    case appExclude
    case type
    case typeExclude
    case lang
    case langExclude
    case size
    case sizeExclude

    // Order: first half without "-", second half with "-".
    static var allCases: [SearchRuleKind] { [.date, .app, .type, .lang, .size, .dateExclude, .appExclude, .typeExclude, .langExclude, .sizeExclude] }

    var id: String {
        switch self {
        case .date: return "date"
        case .dateExclude: return "date_exclude"
        case .app: return "app"
        case .appExclude: return "app_exclude"
        case .type: return "type"
        case .typeExclude: return "type_exclude"
        case .lang: return "lang"
        case .langExclude: return "lang_exclude"
        case .size: return "size"
        case .sizeExclude: return "size_exclude"
        }
    }

    init?(token: Character) {
        switch token {
        case SearchRuleToken.date: self = .date
        case SearchRuleToken.app: self = .app
        case SearchRuleToken.type: self = .type
        case SearchRuleToken.lang: self = .lang
        case SearchRuleToken.size: self = .size
        default: return nil
        }
    }

    var token: Character {
        switch self {
        case .date, .dateExclude:
            return SearchRuleToken.date
        case .app, .appExclude:
            return SearchRuleToken.app
        case .type, .typeExclude:
            return SearchRuleToken.type
        case .lang, .langExclude:
            return SearchRuleToken.lang
        case .size, .sizeExclude:
            return SearchRuleToken.size
        }
    }

    var tokenText: String {
        switch self {
        case .date: return "date:"
        case .dateExclude: return "-date:"
        case .app: return "app:"
        case .appExclude: return "-app:"
        case .type: return "type:"
        case .typeExclude: return "-type:"
        case .lang: return "lang:"
        case .langExclude: return "-lang:"
        case .size: return "len:"
        case .sizeExclude: return "-len:"
        }
    }

    var matchingTokenTexts: [String] {
        switch self {
        case .size:
            return ["len:", "size:"]
        case .sizeExclude:
            return ["-len:", "-size:"]
        default:
            return [tokenText]
        }
    }

    var shortDescription: String {
        switch self {
        case .date:
            return String(localized: "search_rule.short.date", comment: "Rule list short description for date")
        case .dateExclude:
            return String(localized: "search_rule.short.not_date", comment: "Rule list short description for exclude date")
        case .app:
            return String(localized: "search_rule.short.app", comment: "Rule list short description for app")
        case .appExclude:
            return String(localized: "search_rule.short.not_app", comment: "Rule list short description for exclude app")
        case .type:
            return String(localized: "search_rule.short.type", comment: "Rule list short description for type")
        case .typeExclude:
            return String(localized: "search_rule.short.not_type", comment: "Rule list short description for exclude type")
        case .lang:
            return String(localized: "search_rule.short.lang", comment: "Rule list short description for lang")
        case .langExclude:
            return String(localized: "search_rule.short.not_lang", comment: "Rule list short description for exclude lang")
        case .size:
            return String(localized: "search_rule.short.size", comment: "Rule list short description for size")
        case .sizeExclude:
            return String(localized: "search_rule.short.not_size", comment: "Rule list short description for exclude size")
        }
    }

    /// One-line hint shown after a rule is selected (explains implicit rules in a single line).
    var hintLine: String {
        switch self {
        case .date:
            return String(
                localized: "search_rule.hint.date",
                defaultValue: "例如：today / yesterday / last week / 2026-02-24",
                comment: "Hint line for date rule"
            )
        case .dateExclude:
            return String(
                localized: "search_rule.hint.not_date",
                defaultValue: "例如：-date:today / -date:yesterday / -date:last week / -date:2026-02-24",
                comment: "Hint line for exclude date rule"
            )
        case .app:
            return String(localized: "search_rule.hint.app", comment: "Hint line for app rule")
        case .appExclude:
            return String(localized: "search_rule.hint.not_app", comment: "Hint line for exclude app rule")
        case .type:
            return String(localized: "search_rule.hint.type", comment: "Hint line for type rule")
        case .typeExclude:
            return String(localized: "search_rule.hint.not_type", comment: "Hint line for exclude type rule")
        case .lang:
            return String(localized: "search_rule.hint.lang", comment: "Hint line for lang rule")
        case .langExclude:
            return String(localized: "search_rule.hint.not_lang", comment: "Hint line for exclude lang rule")
        case .size:
            return String(localized: "search_rule.hint.size", comment: "Hint line for size rule")
        case .sizeExclude:
            return String(localized: "search_rule.hint.not_size", comment: "Hint line for exclude size rule")
        }
    }

    var helpText: String {
        switch self {
        case .date:
            return String(
                localized: "search_rule.help.date",
                defaultValue: """
支持：
• 指定日期：YYYY-MM-DD / YY-MM-DD（也支持 YYYY/MM/DD、YYYY.MM.DD）
• 相对日期：today、yesterday、this week、last week、this month、last month
• 最近 N 天/周：last 7 days、last 2 weeks

可用「+」组合多个条件，例如：date:today+last week
""",
                comment: "Help text for date rule"
            )
        case .dateExclude:
            return String(
                localized: "search_rule.help.not_date",
                defaultValue: """
支持：
• 指定日期：-date:YYYY-MM-DD / -date:YY-MM-DD（也支持 YYYY/MM/DD、YYYY.MM.DD）
• 相对日期：-date:today、-date:yesterday、-date:this week、-date:last week
• 最近 N 天/周：-date:last 7 days、-date:last 2 weeks

可用「+」组合多个条件，例如：-date:today+-date:last week
""",
                comment: "Help text for exclude date rule"
            )
        case .app:
            return String(localized: "search_rule.help.app", comment: "Help text for app rule")
        case .appExclude:
            return String(localized: "search_rule.help.not_app", comment: "Help text for exclude app rule")
        case .type:
            return String(localized: "search_rule.help.type", comment: "Help text for type rule")
        case .typeExclude:
            return String(localized: "search_rule.help.not_type", comment: "Help text for exclude type rule")
        case .lang:
            return String(localized: "search_rule.help.lang", comment: "Help text for lang rule")
        case .langExclude:
            return String(localized: "search_rule.help.not_lang", comment: "Help text for exclude lang rule")
        case .size:
            return String(localized: "search_rule.help.size", comment: "Help text for size rule")
        case .sizeExclude:
            return String(localized: "search_rule.help.not_size", comment: "Help text for exclude size rule")
        }
    }

    var pillColor: NSColor {
        switch baseKind {
        case .date: return .systemOrange
        case .app: return .systemGreen
        case .type: return .systemPurple
        case .lang: return .systemTeal
        case .size: return .systemPink
        default: return .systemPurple
        }
    }

    /// Stands in front of the rule in the search field and in the list of rules.
    var symbolName: String {
        switch baseKind {
        case .date: return "calendar"
        case .app: return "square.grid.2x2.fill"
        case .type: return "doc.fill"
        case .lang: return "chevron.left.forwardslash.chevron.right"
        default: return "ruler.fill"
        }
    }

    /// Whether it leaves out what it names.
    var isExclusion: Bool { self != baseKind }

    private var baseKind: SearchRuleKind {
        switch self {
        case .date, .dateExclude:
            return .date
        case .app, .appExclude:
            return .app
        case .type, .typeExclude:
            return .type
        case .lang, .langExclude:
            return .lang
        case .size, .sizeExclude:
            return .size
        }
    }
}
