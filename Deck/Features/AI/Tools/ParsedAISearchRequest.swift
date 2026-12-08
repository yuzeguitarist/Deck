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
    case invalidMode(String)
    case invalidTagId
    case unknownTag(String)

    var errorDescription: String? {
        switch self {
        case .invalidMode(let mode):
            return String(format: "Invalid mode: %@", mode)
        case .invalidTagId:
            return "Invalid tag_id"
        case .unknownTag(let name):
            return String(format: NSLocalizedString("找不到标签“%@”。", comment: "DeckClip: unknown tag"), name)
        }
    }
}
