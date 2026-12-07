// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

enum SearchMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case exact
    case fuzzy
    case regex
    case mixed
    case semantic

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .exact:
            return String(localized: "SearchMode.exact")
        case .fuzzy:
            return String(localized: "SearchMode.fuzzy")
        case .regex:
            return String(localized: "SearchMode.regex")
        case .mixed:
            return String(localized: "SearchMode.mixed")
        case .semantic:
            return String(localized: "SearchMode.semantic")
        }
    }

    var description: String {
        switch self {
        case .exact:
            return String(localized: "SearchMode.exact.description")
        case .fuzzy:
            return String(localized: "SearchMode.fuzzy.description")
        case .regex:
            return String(localized: "SearchMode.regex.description")
        case .mixed:
            return String(localized: "SearchMode.mixed.description")
        case .semantic:
            return String(localized: "SearchMode.semantic.description")
        }
    }
}
