// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

extension DeckUserDefaults {
    /// The sharing choice persists independently of the report format and installation identifier.
    static var diagnosticsUploadEnabled: Bool {
        get { storage.object(forKey: PrefKey.diagnosticsUploadEnabled.rawValue) as? Bool ?? false }
        set {
            guard newValue != diagnosticsUploadEnabled else { return }
            // Keep the last identifier available for deletion requests until sharing is enabled again.
            if newValue {
                storage.removeObject(forKey: PrefKey.diagnosticsClientId.rawValue)
            }
            storage.set(newValue, forKey: PrefKey.diagnosticsUploadEnabled.rawValue)
        }
    }

    static var diagnosticsClientId: UUID? {
        guard diagnosticsUploadEnabled else { return nil }
        let key = PrefKey.diagnosticsClientId.rawValue
        if let stored = storage.string(forKey: key), let id = UUID(uuidString: stored) { return id }
        let id = UUID()
        storage.set(id.uuidString, forKey: key)
        return id
    }
}
