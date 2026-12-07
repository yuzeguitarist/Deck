// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

/// The models Deck has read from each provider, kept between launches.
nonisolated enum AIModelCatalogCache {
    private static let key = "aiModelCatalogs"

    private struct Entry: Codable {
        var models: [AIModelInfo]
        var updatedAt: Date
    }

    static func models(for provider: AIProviderType) -> [AIModelInfo] {
        entries()[provider.rawValue]?.models ?? []
    }

    static func updatedAt(for provider: AIProviderType) -> Date? {
        entries()[provider.rawValue]?.updatedAt
    }

    static func store(_ models: [AIModelInfo], for provider: AIProviderType) {
        var all = entries()
        all[provider.rawValue] = Entry(models: models, updatedAt: Date())
        if let data = try? JSONEncoder().encode(all) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    static func remove(_ provider: AIProviderType) {
        var all = entries()
        all[provider.rawValue] = nil
        if let data = try? JSONEncoder().encode(all) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    private static func entries() -> [String: Entry] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let decoded = try? JSONDecoder().decode([String: Entry].self, from: data) else { return [:] }
        return decoded
    }
}
