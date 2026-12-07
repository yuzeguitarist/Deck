// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

/// Regex cache, so patterns are not recompiled on every match
/// Thread-safe; NSCache avoids the risk of copying/moving locks
final class RegexCache: @unchecked Sendable {
    nonisolated static let shared = RegexCache()

    nonisolated(unsafe) private let cache: NSCache<NSString, NSRegularExpression>

    nonisolated private init() {
        let cache = NSCache<NSString, NSRegularExpression>()
        cache.countLimit = 400
        self.cache = cache
    }

    nonisolated func regex(for pattern: String) -> NSRegularExpression? {
        regex(for: pattern, options: [])
    }

    nonisolated func regex(for pattern: String, options: NSRegularExpression.Options) -> NSRegularExpression? {
        let key = "\(options.rawValue)|\(pattern)" as NSString
        if let cached = cache.object(forKey: key) {
            return cached
        }

        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else {
            return nil
        }

        cache.setObject(regex, forKey: key)
        return regex
    }

    nonisolated func clearCache() {
        cache.removeAllObjects()
    }
}
