// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

/// Where an install link may take a plugin from without asking: the releases of Deck's plugin repository, which hold
/// the plugins that the store lists. A plugin from any other address is installed only when the person agrees.
enum PluginStoreSource {
    private static let host = "github.com"
    private static let folder = "/yuzeguitarist/deck-plugins/releases/download/"

    static func isStore(_ url: URL) -> Bool {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme?.lowercased() == "https",
              parts.host?.lowercased() == host,
              parts.user == nil, parts.password == nil,
              parts.port == nil || parts.port == 443
        else { return false }

        // The path as it is written: GitHub would follow ".." or an encoded "/" out of the repository.
        let path = parts.percentEncodedPath
        let steps = path.dropFirst(folder.count).split(separator: "/", omittingEmptySubsequences: false)
        return path.hasPrefix(folder) && !path.contains("%") && !path.contains("\\")
            && !steps.isEmpty && steps.allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
    }
}
