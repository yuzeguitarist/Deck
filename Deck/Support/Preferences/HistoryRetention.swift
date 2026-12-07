// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

enum HistoryRetention: Int, CaseIterable, Identifiable {
    case oneDay = 1
    case threeDays = 3
    case sevenDays = 7
    case fourteenDays = 14
    case thirtyDays = 30
    case ninetyDays = 90
    case oneYear = 365
    case forever = -1
    
    var id: Int { rawValue }
    
    var displayName: String {
        switch self {
        case .oneDay: return NSLocalizedString("1 天", comment: "1 day")
        case .threeDays: return NSLocalizedString("3 天", comment: "3 days")
        case .sevenDays: return NSLocalizedString("7 天", comment: "7 days")
        case .fourteenDays: return NSLocalizedString("14 天", comment: "14 days")
        case .thirtyDays: return NSLocalizedString("30 天", comment: "30 days")
        case .ninetyDays: return NSLocalizedString("90 天", comment: "90 days")
        case .oneYear: return NSLocalizedString("1 年", comment: "1 year")
        case .forever: return NSLocalizedString("永久保留", comment: "Forever")
        }
    }
}
