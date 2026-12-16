// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

extension DeckUserDefaults {
    @UserDefault(key: PrefKey.lanSharingEnabled.rawValue, defaultValue: false)
    static var lanSharingEnabled: Bool

    static var lanSharingDeviceName: String {
        get {
            storage.string(forKey: PrefKey.lanSharingDeviceName.rawValue) ?? Host.current().localizedName ?? "Mac"
        }
        set {
            storage.set(newValue, forKey: PrefKey.lanSharingDeviceName.rawValue)
        }
    }

    static var lanSharingDeviceIdentifier: String {
        get {
            if let existing = storage.string(forKey: PrefKey.lanSharingDeviceIdentifier.rawValue),
               !existing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return existing
            }

            let generated = UUID().uuidString
            storage.set(generated, forKey: PrefKey.lanSharingDeviceIdentifier.rawValue)
            return generated
        }
        set {
            storage.set(newValue, forKey: PrefKey.lanSharingDeviceIdentifier.rawValue)
        }
    }

    static var lanSharingRememberedPeers: [RememberedLANPeer] {
        get {
            guard let data = storage.data(forKey: PrefKey.lanSharingRememberedPeers.rawValue),
                  let peers = try? JSONDecoder().decode([RememberedLANPeer].self, from: data) else {
                return []
            }
            return peers
        }
        set {
            if newValue.isEmpty {
                storage.removeObject(forKey: PrefKey.lanSharingRememberedPeers.rawValue)
                return
            }

            if let data = try? JSONEncoder().encode(newValue) {
                storage.set(data, forKey: PrefKey.lanSharingRememberedPeers.rawValue)
            }
        }
    }

    static var directConnectPortHints: [String: Int] {
        get {
            let raw = storage.dictionary(forKey: PrefKey.directConnectPortHints.rawValue) ?? [:]
            return raw.reduce(into: [String: Int]()) { partialResult, entry in
                if let value = entry.value as? Int {
                    partialResult[entry.key] = value
                }
            }
        }
        set {
            if newValue.isEmpty {
                storage.removeObject(forKey: PrefKey.directConnectPortHints.rawValue)
                return
            }
            storage.set(newValue, forKey: PrefKey.directConnectPortHints.rawValue)
        }
    }
}
