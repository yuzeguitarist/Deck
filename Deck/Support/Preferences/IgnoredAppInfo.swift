// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

struct IgnoredAppInfo: Codable, Hashable, Identifiable {
    let id: String
    let name: String
    let bundleIdentifier: String?
    let path: String
    
    init(name: String, bundleIdentifier: String? = nil, path: String) {
        self.name = name
        self.bundleIdentifier = bundleIdentifier
        self.path = path
        self.id = bundleIdentifier ?? path
    }
}
