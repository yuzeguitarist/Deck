// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

extension DeckUserDefaults {
    @UserDefault(key: PrefKey.lanSharingEnabled.rawValue, defaultValue: false)
    static var lanSharingEnabled: Bool

    static var lanSharingDeviceName: String {
        get {
            UserDefaults.standard.string(forKey: PrefKey.lanSharingDeviceName.rawValue) ?? Host.current().localizedName ?? "Mac"
        }
        set {
            UserDefaults.standard.set(newValue, forKey: PrefKey.lanSharingDeviceName.rawValue)
        }
    }

    static var lanSharingDeviceIdentifier: String {
        get {
            if let existing = UserDefaults.standard.string(forKey: PrefKey.lanSharingDeviceIdentifier.rawValue),
               !existing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return existing
            }

            let generated = UUID().uuidString
            UserDefaults.standard.set(generated, forKey: PrefKey.lanSharingDeviceIdentifier.rawValue)
            return generated
        }
        set {
            UserDefaults.standard.set(newValue, forKey: PrefKey.lanSharingDeviceIdentifier.rawValue)
        }
    }

    static var lanSharingRememberedPeers: [RememberedLANPeer] {
        get {
            guard let data = UserDefaults.standard.data(forKey: PrefKey.lanSharingRememberedPeers.rawValue),
                  let peers = try? JSONDecoder().decode([RememberedLANPeer].self, from: data) else {
                return []
            }
            return peers
        }
        set {
            if newValue.isEmpty {
                UserDefaults.standard.removeObject(forKey: PrefKey.lanSharingRememberedPeers.rawValue)
                return
            }

            if let data = try? JSONEncoder().encode(newValue) {
                UserDefaults.standard.set(data, forKey: PrefKey.lanSharingRememberedPeers.rawValue)
            }
        }
    }

    static var directConnectPortHints: [String: Int] {
        get {
            let raw = UserDefaults.standard.dictionary(forKey: PrefKey.directConnectPortHints.rawValue) ?? [:]
            return raw.reduce(into: [String: Int]()) { partialResult, entry in
                if let value = entry.value as? Int {
                    partialResult[entry.key] = value
                }
            }
        }
        set {
            if newValue.isEmpty {
                UserDefaults.standard.removeObject(forKey: PrefKey.directConnectPortHints.rawValue)
                return
            }
            UserDefaults.standard.set(newValue, forKey: PrefKey.directConnectPortHints.rawValue)
        }
    }
}
