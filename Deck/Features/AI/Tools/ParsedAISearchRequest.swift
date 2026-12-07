// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

enum AISearchToolMode: String, Equatable {
    case auto
    case exact
    case fuzzy
    case regex
    case mixed
    case semantic

    var searchMode: SearchMode? {
        switch self {
        case .auto:
            return nil
        case .exact:
            return .exact
        case .fuzzy:
            return .fuzzy
        case .regex:
            return .regex
        case .mixed:
            return .mixed
        case .semantic:
            return .semantic
        }
    }

    var usesAutoFallback: Bool {
        self == .auto
    }
}

struct ParsedAISearchRequest: Equatable {
    let keyword: String
    let mode: AISearchToolMode
    let limit: Int
    let typeFilter: [String]?
    let tagId: Int
    let ruleFilters: SearchRuleFilters
}

enum AISearchRequestParseError: LocalizedError, Equatable {
    case emptyQueryAndRules
    case invalidMode(String)
    case invalidTagId

    var errorDescription: String? {
        switch self {
        case .emptyQueryAndRules:
            return NSLocalizedString("query 与规则不能同时为空", comment: "AI tool search parse error: query and rules both empty")
        case .invalidMode(let mode):
            return String(format: NSLocalizedString("mode 无效：%@", comment: "AI tool search parse error: invalid mode"), mode)
        case .invalidTagId:
            return NSLocalizedString("tag_id 无效", comment: "AI tool search parse error: invalid tag id")
        }
    }
}
