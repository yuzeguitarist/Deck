// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

/// .deckrule file format, used to import/export/share rules
nonisolated struct DeckRuleFile: Codable {
    static let fileExtension = "deckrule"
    static let mimeType = "application/x-deckrule"
    static let urlScheme = "deck"

    let version: Int
    let rules: [SmartRule]
    let metadata: Metadata

    struct Metadata: Codable {
        let name: String
        let description: String?
        let author: String?
        let createdAt: Date
        let tags: [String]?
    }

    init(rules: [SmartRule], name: String, description: String? = nil, author: String? = nil, tags: [String]? = nil) {
        self.version = 1
        self.rules = rules
        self.metadata = Metadata(
            name: name,
            description: description,
            author: author,
            createdAt: Date(),
            tags: tags
        )
    }

    init(rule: SmartRule, description: String? = nil, author: String? = nil) {
        self.init(rules: [rule], name: rule.name, description: description, author: author)
    }

    func export() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(self)
    }

    static func `import`(from data: Data) throws -> DeckRuleFile {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(DeckRuleFile.self, from: data)
    }

    static func `import`(from url: URL) throws -> DeckRuleFile {
        let data = try Data(contentsOf: url)
        return try `import`(from: data)
    }

    /// Builds the share URL (deck://install-rule?payload=...)
    func generateShareURL() -> URL? {
        guard let data = try? export() else {
            return nil
        }
        let payload = Self.base64URLEncode(data)
        return URL(string: "\(Self.urlScheme)://install-rule?payload=\(payload)")
    }

    static func parse(from url: URL) -> DeckRuleFile? {
        guard url.scheme == urlScheme,
              url.host == "install-rule",
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let payload = components.queryItems?.first(where: { $0.name == "payload" })?.value,
              let data = base64URLDecode(payload) else {
            return nil
        }
        return try? `import`(from: data)
    }

    private static func base64URLEncode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func base64URLDecode(_ string: String) -> Data? {
        var base64 = string
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let padding = 4 - (base64.count % 4)
        if padding < 4 {
            base64 += String(repeating: "=", count: padding)
        }
        return Data(base64Encoded: base64)
    }
}
