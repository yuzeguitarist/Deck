// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

extension DeckUserDefaults {
    static var templateLibraries: [TemplateLibrary] {
        get {
            guard let data = UserDefaults.standard.data(forKey: PrefKey.templateLibraries.rawValue),
                  let libraries = try? JSONDecoder().decode([TemplateLibrary].self, from: data) else {
                return []
            }
            return libraries
        }
        set {
            if let data = try? JSONEncoder().encode(newValue) {
                UserDefaults.standard.set(data, forKey: PrefKey.templateLibraries.rawValue)
            }
        }
    }

    /// Template item metadata index (excludes large data / previewData)
    static var templateItemIndices: [TemplateItemIndex] {
        get {
            guard let data = UserDefaults.standard.data(forKey: PrefKey.templateItemIndices.rawValue),
                  let items = try? JSONDecoder().decode([TemplateItemIndex].self, from: data) else {
                return []
            }
            return items
        }
        set {
            if let data = try? JSONEncoder().encode(newValue) {
                UserDefaults.standard.set(data, forKey: PrefKey.templateItemIndices.rawValue)
            }
        }
    }

    /// Template item storage format version (for migration; a missing key means 0, i.e. a legacy UserDefaults blob may exist)
    static var templateItemsStorageVersion: Int {
        get {
            guard UserDefaults.standard.object(forKey: PrefKey.templateItemsStorageVersion.rawValue) != nil else {
                return 0
            }
            return UserDefaults.standard.integer(forKey: PrefKey.templateItemsStorageVersion.rawValue)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: PrefKey.templateItemsStorageVersion.rawValue)
        }
    }

    /// Deprecated: legacy whole-blob JSON, read only by migration. New code should use `templateItemIndices` + `TemplatePayloadStore`.
    static var legacyTemplateItemsBlob: Data? {
        UserDefaults.standard.data(forKey: PrefKey.templateItems.rawValue)
    }

    static func clearLegacyTemplateItemsBlob() {
        UserDefaults.standard.removeObject(forKey: PrefKey.templateItems.rawValue)
    }
}
