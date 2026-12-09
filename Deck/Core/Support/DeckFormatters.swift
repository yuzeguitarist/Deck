// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Thread-local formatter cache to avoid repeated heavy allocations.

import Foundation

extension Int64 {
    func formattedDate() -> String {
        let date = Date(timeIntervalSince1970: TimeInterval(self))
        return DeckFormatters.shortDateTime().string(from: date)
    }
    
    func relativeDate() -> String {
        // An item from this second is never "in 0 seconds".
        let now = Date()
        let date = Swift.min(Date(timeIntervalSince1970: TimeInterval(self)), now.addingTimeInterval(-1))
        return DeckFormatters.relativeDate().localizedString(for: date, relativeTo: now)
    }
}

enum DeckFormatters {
    private enum Key {
        static let decimalNumber = "com.deck.formatter.decimalNumber"
        static let shortDateTime = "com.deck.formatter.shortDateTime"
        static let relativeDate = "com.deck.formatter.relativeDate"
    }

    static func decimalNumber() -> NumberFormatter {
        if let formatter = Thread.current.threadDictionary[Key.decimalNumber] as? NumberFormatter {
            return formatter
        }
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        Thread.current.threadDictionary[Key.decimalNumber] = formatter
        return formatter
    }

    static func shortDateTime() -> DateFormatter {
        if let formatter = Thread.current.threadDictionary[Key.shortDateTime] as? DateFormatter {
            return formatter
        }
        let formatter = DateFormatter()
        formatter.locale = .autoupdatingCurrent
        formatter.calendar = .autoupdatingCurrent
        formatter.timeZone = .autoupdatingCurrent
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        Thread.current.threadDictionary[Key.shortDateTime] = formatter
        return formatter
    }

    static func relativeDate() -> RelativeDateTimeFormatter {
        if let formatter = Thread.current.threadDictionary[Key.relativeDate] as? RelativeDateTimeFormatter {
            return formatter
        }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        Thread.current.threadDictionary[Key.relativeDate] = formatter
        return formatter
    }
}
