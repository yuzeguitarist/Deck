// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

/// Which web addresses an AI may open without asking. Opening one sends it to whoever runs the site, and
/// something the AI read can have told it to put a password into it. So once it has seen something
/// private, an address has to have been there before, exactly as it is: the person wrote it, a search
/// found it, or it stood in what was read.
nonisolated struct AIWebTrust: Equatable, Sendable {
    /// Whether the model has read clipboard items, files or other private content.
    private(set) var hasSeenPrivate = false
    private var known: Set<String> = []
    /// Short user-authored messages and normalized tokens, used to allow benign user-requested web searches
    /// seamlessly while prompting when a search query carries terms derived from private content.
    private var userMessages: [String] = []
    private var userTokens: Set<String> = []

    /// Messages longer than this count as private content, such as a pasted document.
    private static let longMessage = 400
    private static let maxUserMessages = 64

    mutating func sawPrivate() {
        hasSeenPrivate = true
    }

    mutating func readMessage(_ text: String) {
        if text.count > Self.longMessage {
            hasSeenPrivate = true
        } else {
            recordAuthorText(text)
        }
        learn(from: text)
    }

    /// Records a user-authored prompt (such as a Smart Rule instruction) regardless of length,
    /// preserving its search terms and URLs without relaxing `hasSeenPrivate`.
    mutating func trustAuthorPrompt(_ text: String) {
        recordAuthorText(text)
        learn(from: text)
    }

    private mutating func recordAuthorText(_ text: String) {
        let normalizedText = Self.normalizedSearchText(text)
        if !normalizedText.isEmpty {
            if userMessages.count >= Self.maxUserMessages {
                userMessages.removeFirst()
            }
            userMessages.append(normalizedText)
            userTokens.formUnion(Self.searchTokens(in: normalizedText))
        }
    }

    /// Remembers the addresses in a text.
    mutating func learn(from text: String) {
        // Matching bare host names is slow, so long texts are only searched for complete URLs.
        let isShort = text.utf8.count <= Self.shortText
        guard text.utf8.contains(UInt8(ascii: ".")), isShort || text.range(of: "://", options: .literal) != nil else { return }
        let whole = text as NSString
        for match in (isShort ? Self.anyAddress : Self.wholeAddress).matches(in: text, range: NSRange(location: 0, length: whole.length)) {
            var found = whole.substring(with: match.range)
            known.insert(Self.normalized(found))
            // Trailing punctuation may belong to the sentence or to the URL, so both forms are known.
            while let last = found.last, ".,;:!?)]}*_~".contains(last) {
                found.removeLast()
                known.insert(Self.normalized(found))
            }
            if let bracket = found.firstIndex(where: { ")]".contains($0) }) { known.insert(Self.normalized(String(found[..<bracket]))) }
        }
    }

    mutating func formUnion(_ other: AIWebTrust) {
        hasSeenPrivate = hasSeenPrivate || other.hasSeenPrivate
        known.formUnion(other.known)
        userTokens.formUnion(other.userTokens)
        for message in other.userMessages where !userMessages.contains(message) {
            if userMessages.count >= Self.maxUserMessages {
                userMessages.removeFirst()
            }
            userMessages.append(message)
        }
    }

    func asks(before address: String) -> Bool {
        hasSeenPrivate && !known.contains(Self.normalized(address))
    }

    /// Whether sending `query` to an external web search service needs approval.
    /// Before private content enters the chat, searches run without prompting.
    /// Once private content has been read, searches stay seamless if the query terms
    /// come from what the person wrote themselves; otherwise approval is required.
    func asks(beforeSearching query: String) -> Bool {
        guard hasSeenPrivate else { return false }
        let normalizedQuery = Self.normalizedSearchText(query)
        guard !normalizedQuery.isEmpty else { return false }
        if userMessages.contains(where: { $0.contains(normalizedQuery) }) {
            return false
        }
        let tokens = Self.searchTokens(in: normalizedQuery)
        guard !tokens.isEmpty else { return true }
        return !tokens.allSatisfy { userTokens.contains($0) }
    }

    /// Allows canonical redirects on the same host (or adding/removing `www.`) that do not
    /// downgrade HTTPS to HTTP, change ports, introduce a new query string, or redirect to an untrusted host.
    static func isSameHostCanonicalRedirect(from source: URL, to destination: URL) -> Bool {
        guard let sourceScheme = source.scheme?.lowercased(),
              let destinationScheme = destination.scheme?.lowercased(),
              destinationScheme == "http" || destinationScheme == "https",
              !(sourceScheme == "https" && destinationScheme != "https"),
              let sourceHost = source.host?.lowercased(),
              let destinationHost = destination.host?.lowercased(),
              !sourceHost.isEmpty,
              !destinationHost.isEmpty else {
            return false
        }
        let sourcePort = source.port ?? (sourceScheme == "https" ? 443 : 80)
        let destPort = destination.port ?? (destinationScheme == "https" ? 443 : 80)
        let isHttpToHttpsUpgrade = sourceScheme == "http" && destinationScheme == "https" && sourcePort == 80 && destPort == 443
        guard sourcePort == destPort || isHttpToHttpsUpgrade else { return false }

        let sameHost = sourceHost == destinationHost
            || sourceHost == "www." + destinationHost
            || "www." + sourceHost == destinationHost
        guard sameHost else { return false }
        let sourceQuery = source.query ?? ""
        let destinationQuery = destination.query ?? ""
        if !destinationQuery.isEmpty && destinationQuery != sourceQuery {
            return false
        }
        return true
    }

    private static func normalizedSearchText(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
    }

    private static func searchTokens(in normalizedText: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        for scalar in normalizedText.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) || scalar == "_" || scalar == "-" {
                current.unicodeScalars.append(scalar)
            } else if !current.isEmpty {
                tokens.append(current)
                current.removeAll(keepingCapacity: true)
            }
        }
        if !current.isEmpty {
            tokens.append(current)
        }
        return tokens
    }

    private static let shortText = 2_000
    private static let anyAddress = expression(#"(?:https?://)?(?:[a-z0-9\-]+\.)+[a-z]{2,}"#)
    private static let wholeAddress = expression(#"https?://(?:[a-z0-9\-]+\.)+[a-z]{2,}"#)

    /// Matches a host and the path after it, up to white space, a quote or CJK punctuation.
    private static func expression(_ site: String) -> NSRegularExpression {
        let rest = #"(?::\d+)?(?:[/?#][^\s<>"'`\u3000-\u303F\uFF00-\uFF0F\uFF1A-\uFF1F]*)?"#
        // The pattern is a constant, and a test uses it.
        return (try? NSRegularExpression(pattern: site + rest, options: [.caseInsensitive])) ?? NSRegularExpression()
    }

    /// Normalizes a URL for comparison: the scheme, the fragment and a trailing slash are ignored.
    private static func normalized(_ address: String) -> String {
        var rest = Substring(address.trimmingCharacters(in: .whitespacesAndNewlines))
        if let scheme = rest.range(of: "://") { rest = rest[scheme.upperBound...] }
        if let fragment = rest.firstIndex(of: "#") { rest = rest[..<fragment] }
        let end = rest.firstIndex { "/?".contains($0) } ?? rest.endIndex
        var path = rest[end...]
        if path.hasSuffix("/") { path.removeLast() }
        return rest[..<end].lowercased() + path
    }
}
