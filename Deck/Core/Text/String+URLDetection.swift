// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

extension String {
    nonisolated func asCompleteURL() -> URL? {
        var candidate = self.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !candidate.isEmpty else { return nil }

        // At least two characters, without counting a possibly huge text.
        if candidate.index(after: candidate.startIndex) != candidate.endIndex,
           let first = candidate.first,
           let last = candidate.last {
            let pairs: [(Character, Character)] = [("<", ">"), ("(", ")"), ("[", "]"), ("{", "}"), ("\"", "\""), ("'", "'")]
            if pairs.contains(where: { $0.0 == first && $0.1 == last }) {
                candidate.removeFirst()
                candidate.removeLast()
                candidate = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }

        // Trailing punctuation never includes whitespace and is removed only from the
        // end, so any whitespace here would survive it. Checking first skips scanning
        // long texts for brackets.
        guard candidate.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else { return nil }
        candidate = trimTrailingURLPunctuation(candidate)
        guard !candidate.isEmpty else { return nil }

        let lower = candidate.lowercased()
        guard !lower.hasPrefix("mailto:") else { return nil }

        func buildURL(_ string: String) -> URL? {
            if let url = URL(string: string) { return url }
            if let encoded = string.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed) {
                return URL(string: encoded)
            }
            return nil
        }

        func isIPv4(_ host: String) -> Bool {
            let parts = host.split(separator: ".")
            guard parts.count == 4 else { return false }
            for part in parts {
                guard let value = Int(part), (0...255).contains(value) else { return false }
            }
            return true
        }

        func isValidHost(_ host: String) -> Bool {
            if host == "localhost" { return true }
            if isIPv4(host) { return true }
            if host.contains(":") { return true } // IPv6 literal

            let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-.")
            if host.rangeOfCharacter(from: allowed.inverted) != nil { return false }
            if host.contains("..") { return false }

            let labels = host.split(separator: ".")
            guard labels.count >= 2 else { return false }
            for label in labels {
                if label.isEmpty { return false }
                if label.count > 63 { return false }
                if label.hasPrefix("-") || label.hasSuffix("-") { return false }
            }
            return true
        }

        // Already has a scheme: accept common web schemes + Apple Music/Podcasts deep links.
        // Be conservative for host-less forms like `http:foo` / `music:abc` to avoid treating plain text as URL.
        if let url = buildURL(candidate),
           let scheme = url.scheme?.lowercased() {
            switch scheme {
            case "http", "https", "ftp":
                // Require a valid host for web URLs.
                guard let host = url.host, isValidHost(host) else { return nil }
                return url
            case "itms", "itmss", "music", "podcast", "podcasts":
                // Require an authority marker (://) for deep links to avoid false positives like `podcast:true`.
                guard candidate.contains("://") else { return nil }
                if let host = url.host {
                    guard isValidHost(host) else { return nil }
                }
                return url
            default:
                break
            }
        }

        if lower.hasPrefix("www.") {
            let normalized = "https://" + candidate
            if let url = buildURL(normalized), let host = url.host, isValidHost(host) {
                return url
            }
        }

        let hostPart = candidate.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: true).first ?? Substring(candidate)
        let host = String(hostPart.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: true).first ?? hostPart)
        if host == "localhost" || isIPv4(host) {
            let normalized = "http://" + candidate
            if let url = buildURL(normalized), let urlHost = url.host, isValidHost(urlHost) {
                return url
            }
        }

        // Bare domain validation (avoid matching "Foo.swift" as URL).
        guard !candidate.contains("@") else { return nil }
        let domainMatched: Bool
        if let bareDomainRegex = Self.bareDomainRegex {
            domainMatched = bareDomainRegex.firstMatch(
                in: candidate,
                range: NSRange(candidate.startIndex..., in: candidate)
            ) != nil
        } else {
            let domainPattern = #"^(?:[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?\.)+(?:[A-Za-z]{2,63})(?::\d{2,5})?(?:/[^\s]*)?$"#
            domainMatched = candidate.range(of: domainPattern, options: .regularExpression) != nil
        }
        if domainMatched {
            let hostPart = candidate.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: true).first ?? Substring(candidate)
            let hostOnly = String(hostPart.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: true).first ?? hostPart)
            if let tld = hostOnly.split(separator: ".").last {
                let tldLower = tld.lowercased()
                if !Self.blockedBareDomainTLDs.contains(tldLower) {
                    let hasPathOrPort = candidate.contains("/") || candidate.contains(":")
                    if hasPathOrPort || Self.commonBareDomainTLDs.contains(tldLower) {
                        let normalized = "https://" + candidate
                        if let url = buildURL(normalized), let urlHost = url.host, isValidHost(urlHost) {
                            return url
                        }
                    }
                }
            }
        }

        return nil
    }

    private nonisolated static let urlTrailingPunctuation: Set<Character> = [
        ".", ",", ";", ":", "!", "?", "'", "\"",
        "，", "。", "；", "：", "！", "？", "、", "…"
    ]

    private nonisolated static let urlTrailingBracketPairs: [Character: Character] = [
        ")": "(", "]": "[", "}": "{", ">": "<",
        "）": "（", "】": "【", "》": "《"
    ]

    private nonisolated static let bareDomainRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"^(?:[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?\.)+(?:[A-Za-z]{2,63})(?::\d{2,5})?(?:/[^\s]*)?$"#
    )

    private nonisolated static let blockedBareDomainTLDs: Set<String> = [
        // Common file / code extensions to reduce false positives for bare-domain detection.
        "swift", "js", "ts", "py", "json", "yaml", "yml", "md", "txt", "csv", "log", "plist",
        "c", "h", "m", "mm", "cpp", "hpp", "java", "kt", "cs", "rs", "go", "rb", "php",
        "html", "css", "sql", "sh", "bat",
        // Common asset / archive extensions.
        "png", "jpg", "jpeg", "gif", "webp", "heic", "tiff", "bmp", "svg", "icns", "ico",
        "pdf", "zip", "tar", "gz", "bz2", "7z", "dmg", "pkg", "app"
    ]

    private nonisolated static let commonBareDomainTLDs: Set<String> = [
        "com", "net", "org", "edu", "gov", "mil",
        "io", "ai", "app", "dev", "co", "me", "info", "biz", "name", "pro",
        "cn", "jp", "kr", "uk", "de", "fr", "es", "it", "nl", "ru", "br", "in", "au", "ca", "us",
        "ch", "se", "no", "fi", "dk", "pl", "tr", "mx", "id", "sg", "hk", "tw", "vn", "th", "my", "ph", "za", "nz",
        "tech", "site", "online", "store", "blog", "cloud"
    ]

    nonisolated private func trimTrailingURLPunctuation(_ input: String) -> String {
        var output = input
        while let last = output.last {
            if Self.urlTrailingPunctuation.contains(last) {
                output.removeLast()
                continue
            }
            if let opener = Self.urlTrailingBracketPairs[last] {
                let opens = output.filter { $0 == opener }.count
                let closes = output.filter { $0 == last }.count
                if closes > opens {
                    output.removeLast()
                    continue
                }
            }
            break
        }
        return output
    }
}
