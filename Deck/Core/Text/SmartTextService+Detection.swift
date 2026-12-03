// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import AppKit

extension SmartTextService {
    // MARK: - Email Detection

    nonisolated func detectEmails(in text: String) -> [String] {
        guard text.contains("@") else { return [] }
        var results: [String] = []
        var seen: Set<String> = []

        if let detector = Self.linkDetector {
            let range = NSRange(text.startIndex..., in: text)
            detector.enumerateMatches(in: text, range: range) { match, _, _ in
                guard let match, match.resultType == .link, let url = match.url else { return }
                guard url.scheme?.lowercased() == "mailto" else { return }
                for email in extractEmails(from: url) {
                    guard !isLikelyAssetFilename(email) else { continue }
                    guard isValidEmailCandidate(email) else { continue }
                    let key = email.lowercased()
                    if seen.insert(key).inserted {
                        results.append(email)
                    }
                }
            }
        }

        // Stricter boundaries to reduce false positives.
        let pattern = #"(?<![A-Za-z0-9._%+-])[A-Za-z0-9._%+-]{1,64}@[A-Za-z0-9-]{1,63}(?:\.[A-Za-z0-9-]{1,63})*\.[A-Za-z]{2,63}(?![A-Za-z0-9._%+-])"#
        for email in matches(for: pattern, in: text) {
            let decoded = email.removingPercentEncoding ?? email
            guard !isLikelyAssetFilename(decoded) else { continue }
            guard isValidEmailCandidate(decoded) else { continue }
            let key = decoded.lowercased()
            if seen.insert(key).inserted {
                results.append(decoded)
            }
        }

        return results
    }

    private nonisolated static let assetFileExtensions: Set<String> = [
        "png", "jpg", "jpeg", "gif", "webp", "heic", "tiff", "bmp", "svg", "icns", "ico"
    ]

    private nonisolated func isLikelyAssetFilename(_ value: String) -> Bool {
        let lowercased = value.lowercased()

        guard let at = lowercased.lastIndex(of: "@"),
              let dot = lowercased.lastIndex(of: "."),
              dot > at else {
            return false
        }

        let extStart = lowercased.index(after: dot)
        let ext = String(lowercased[extStart...])
        guard Self.assetFileExtensions.contains(ext) else { return false }

        let namePart = lowercased[..<dot]
        guard let x = namePart.lastIndex(of: "x"), x > at else { return false }

        let digitsStart = lowercased.index(after: at)
        let digitsPart = lowercased[digitsStart..<x]
        guard !digitsPart.isEmpty, digitsPart.count <= 3 else { return false }
        guard digitsPart.allSatisfy({ $0.isNumber }) else { return false }

        return true
    }

    private nonisolated func extractEmails(from url: URL) -> [String] {
        let raw = url.absoluteString
        let cleaned = raw.replacingOccurrences(of: "mailto:", with: "")
        let addressPart = cleaned.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first ?? Substring(cleaned)
        let recipients = addressPart.split(whereSeparator: { $0 == "," || $0 == ";" })
        return recipients.compactMap { part in
            let trimmed = String(part).trimmingCharacters(in: CharacterSet.whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            return trimmed.removingPercentEncoding ?? trimmed
        }
    }

    private nonisolated func isValidEmailCandidate(_ email: String) -> Bool {
        let parts = email.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return false }
        let local = String(parts[0])
        let domain = String(parts[1])

        guard !local.isEmpty, !domain.isEmpty else { return false }
        guard !local.hasPrefix("."),
              !local.hasSuffix("."),
              !local.contains("..") else { return false }
        guard !domain.contains("..") else { return false }

        let labels = domain.split(separator: ".")
        guard labels.count >= 2 else { return false }
        for label in labels {
            if label.isEmpty { return false }
            if label.count > 63 { return false }
            if label.hasPrefix("-") || label.hasSuffix("-") { return false }
        }

        if let tld = labels.last {
            if tld.count < 2 || tld.count > 63 { return false }
        }

        return true
    }
    
    // MARK: - URL Detection

    nonisolated func detectURLs(in text: String) -> [URL] {
        // Fast pre-check to avoid scanning most plain texts.
        guard text.contains(".") || text.contains("://") || text.contains("www.") || text.contains("localhost") else { return [] }

        var urls: [URL] = []
        var seen: Set<String> = []

        func dedupKey(for url: URL) -> String {
            let scheme = url.scheme?.lowercased() ?? ""
            let normalizedScheme = (scheme == "http" || scheme == "https") ? "http" : scheme
            let host = url.host?.lowercased() ?? ""
            let port = url.port ?? 0
            let path = url.path.removingPercentEncoding ?? url.path
            let query = url.query?.removingPercentEncoding ?? url.query ?? ""
            let fragment = url.fragment?.removingPercentEncoding ?? url.fragment ?? ""
            if host.isEmpty {
                return url.absoluteString.lowercased()
            }
            return "\(normalizedScheme)|\(host)|\(port)|\(path)|\(query)|\(fragment)"
        }

        func append(_ candidate: String) {
            guard urls.count < 32 else { return }
            guard let url = normalizeURLCandidate(candidate) else { return }
            let key = dedupKey(for: url)
            if seen.insert(key).inserted {
                urls.append(url)
            }
        }

        if let detector = Self.linkDetector {
            let range = NSRange(text.startIndex..., in: text)
            detector.enumerateMatches(in: text, range: range) { match, _, _ in
                guard let match, match.resultType == .link, let matchRange = Range(match.range, in: text) else { return }
                let candidate = String(text[matchRange])
                append(candidate)
            }
        }

        // Avoid extra regex scans if detector already found URLs.
        if urls.isEmpty {
            // 1) Explicit schemes / www.*
            let explicitPattern = #"(?i)\b(?:https?://|ftp://|www\.)[^\s<>()\[\]{}]+"#
            // 2) Bare domains (avoid emails via (?<!@))
            let bareDomainPattern = #"(?i)(?<!@)(?<!http://)(?<!https://)(?<!ftp://)\b(?:[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?\.)+(?:[A-Za-z]{2,63})(?::\d{2,5})?(?:/[^\s<>()\[\]{}]*)?"#
            let localhostPattern = #"(?i)\blocalhost(?::\d{2,5})?(?:/[^\s<>()\[\]{}]*)?"#
            let ipv4Pattern = #"\b(?:\d{1,3}\.){3}\d{1,3}(?::\d{2,5})?(?:/[^\s<>()\[\]{}]*)?"#

            for candidate in matches(for: explicitPattern, in: text) {
                append(candidate)
                if urls.count >= 32 { break }
            }
            if urls.count < 32 {
                for candidate in matches(for: bareDomainPattern, in: text) {
                    append(candidate)
                    if urls.count >= 32 { break }
                }
            }
            if urls.count < 32 {
                for candidate in matches(for: localhostPattern, in: text) {
                    append(candidate)
                    if urls.count >= 32 { break }
                }
            }
            if urls.count < 32 {
                for candidate in matches(for: ipv4Pattern, in: text) {
                    append(candidate)
                    if urls.count >= 32 { break }
                }
            }
        }

        return urls
    }

    nonisolated func normalizeURLCandidate(_ candidate: String) -> URL? {
        var text = candidate.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }

        if text.count >= 2,
           let first = text.first,
           let last = text.last {
            let pairs: [(Character, Character)] = [("<", ">"), ("(", ")"), ("[", "]"), ("{", "}"), ("\"", "\""), ("'", "'")]
            if pairs.contains(where: { $0.0 == first && $0.1 == last }) {
                text.removeFirst()
                text.removeLast()
                text = text.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines)
            }
        }

        text = trimTrailingURLPunctuation(text)
        guard !text.isEmpty else { return nil }
        guard text.rangeOfCharacter(from: CharacterSet.whitespacesAndNewlines) == nil else { return nil }

        let lower = text.lowercased()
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

        if let url = buildURL(text),
           let scheme = url.scheme?.lowercased(),
           ["http", "https", "ftp"].contains(scheme) {
            guard let host = url.host, isValidHost(host) else { return nil }
            return url
        }

        if lower.hasPrefix("www.") {
            let normalized = "https://" + text
            if let url = buildURL(normalized), let host = url.host, isValidHost(host) {
                return url
            }
        }

        let hostPart = text.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: true).first ?? Substring(text)
        let host = String(hostPart.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: true).first ?? hostPart)
        if host == "localhost" || isIPv4(host) {
            let normalized = "http://" + text
            if let url = buildURL(normalized), let urlHost = url.host, isValidHost(urlHost) {
                return url
            }
        }

        // Bare domain validation (avoid matching "Foo.swift" as URL).
        guard !text.contains("@") else { return nil }
        let domainPattern = #"^(?:[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?\.)+(?:[A-Za-z]{2,63})(?::\d{2,5})?(?:/[^\s]*)?$"#
        if let domainRegex = self.regex(for: domainPattern),
           domainRegex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil {
            let hostPart = text.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: true).first ?? Substring(text)
            let hostOnly = String(hostPart.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: true).first ?? hostPart)
            if let tld = hostOnly.split(separator: ".").last {
                let tldLower = tld.lowercased()
                if !Self.blockedBareDomainTLDs.contains(tldLower) {
                    let hasPathOrPort = text.contains("/") || text.contains(":")
                    if hasPathOrPort || Self.commonBareDomainTLDs.contains(tldLower) {
                        let normalized = "https://" + text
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

    private nonisolated func trimTrailingURLPunctuation(_ input: String) -> String {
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
    
    // MARK: - Phone Detection

    nonisolated func detectPhoneNumbers(in text: String) -> [String] {
        guard text.rangeOfCharacter(from: .decimalDigits) != nil else { return [] }
        // Skip if text has too many digits (likely code/data rather than phone numbers).
        let counts = Self.characterAndNumberCounts(in: text)
        let digitCount = counts.numberCount
        let totalCount = counts.characterCount
        let cacheKey: NSString? = totalCount <= Self.phoneNumberCacheCharacterLimit ? text as NSString : nil
        if let cacheKey, let cached = phoneNumberCache.object(forKey: cacheKey) {
            return cached.values
        }

        func cacheAndReturn(_ values: [String]) -> [String] {
            if let cacheKey {
                phoneNumberCache.setObject(StringArrayCacheBox(values), forKey: cacheKey, cost: totalCount)
            }
            return values
        }

        if totalCount > 100 && Double(digitCount) / Double(totalCount) > 0.4 { return cacheAndReturn([]) }

        // Avoid scanning obvious code/data blobs.
        let lower = text.lowercased()
        let keywordCount = Self.phoneCodeKeywordIndicators.filter { lower.contains($0) }.count
        let symbolCount = Self.phoneCodeSymbolIndicators.filter { text.contains($0) }.count
        if keywordCount >= 1 && symbolCount >= 1 { return cacheAndReturn([]) }
        if keywordCount + symbolCount >= 4 { return cacheAndReturn([]) }

        let fullTrimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)

        func isChinaMobile(_ digits: String) -> Bool {
            guard digits.count == 11 else { return false }
            guard digits.first == "1" else { return false }
            let second = digits[digits.index(digits.startIndex, offsetBy: 1)]
            return ("3"..."9").contains(second)
        }

        func appendPhone(_ raw: String, results: inout [String], seen: inout Set<String>) {
            let phone = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            let digits = phone.filter { $0.isNumber }
            guard digits.count >= 10 && digits.count <= 15 else { return }

            // Reject obviously fake numbers like 0000000000.
            if Set(digits).count == 1 { return }

            let hasPlus = phone.contains("+")
            let hasSep = phone.contains("-") || phone.contains(" ") || phone.contains(".") || phone.contains("(") || phone.contains(")")
            let isStandalone = (fullTrimmed == phone) || (fullTrimmed == digits) || (fullTrimmed == ("+" + digits))

            // Require separators/plus unless clearly standalone or CN mobile.
            if !hasPlus && !hasSep && !isStandalone && !isChinaMobile(digits) {
                return
            }

            var dedupDigits = digits
            if digits.count == 13 && digits.hasPrefix("86") {
                let tail = String(digits.dropFirst(2))
                if isChinaMobile(tail) {
                    dedupDigits = tail
                }
            }
            if seen.insert(dedupDigits).inserted {
                results.append(phone)
            }
        }

        var results: [String] = []
        var seen: Set<String> = []
        let fullRange = NSRange(text.startIndex..., in: text)

        if let detector = Self.phoneDetector {
            detector.enumerateMatches(in: text, range: fullRange) { match, _, _ in
                guard let match, let phone = match.phoneNumber else { return }
                appendPhone(phone, results: &results, seen: &seen)
            }
        }

        for regex in Self.phoneRegexes {
            regex.enumerateMatches(in: text, range: fullRange) { match, _, _ in
                guard let match, let matchRange = Range(match.range, in: text) else { return }
                let phone = String(text[matchRange])
                appendPhone(phone, results: &results, seen: &seen)
            }
        }

        return cacheAndReturn(results)
    }

    private nonisolated static func characterAndNumberCounts(in text: String) -> (characterCount: Int, numberCount: Int) {
        var characterCount = 0
        var numberCount = 0
        for character in text {
            characterCount += 1
            if character.isNumber {
                numberCount += 1
            }
        }
        return (characterCount, numberCount)
    }
    
    nonisolated func detectIPAddresses(in text: String) -> [String] {
        let ipv4Pattern = #"\b(?:(?:25[0-5]|2[0-4][0-9]|[01]?[0-9][0-9]?)\.){3}(?:25[0-5]|2[0-4][0-9]|[01]?[0-9][0-9]?)\b"#
        return matches(for: ipv4Pattern, in: text)
    }
    
    nonisolated func detectHashtags(in text: String) -> [String] {
        guard text.contains("#") else { return [] }
        let pattern = #"#[a-zA-Z0-9\u4e00-\u9fa5_]+"#
        return matches(for: pattern, in: text)
    }
    
    nonisolated func detectMentions(in text: String) -> [String] {
        guard text.contains("@") else { return [] }
        let pattern = #"(?<![A-Za-z0-9._%+-])@[a-zA-Z0-9_]+"#
        return matches(for: pattern, in: text)
    }

    // MARK: - JWT Detection

    nonisolated func detectJWT(in text: String) -> JWTInfo? {
        guard text.contains(".") else { return nil }

        let maxTokenLength = 4096
        guard let token = firstJWTCandidate(in: text, maxTokenLength: maxTokenLength) else { return nil }

        let parts = token.split(separator: ".")
        guard parts.count >= 3 else { return nil }

        guard let headerData = decodeBase64URL(String(parts[0])),
              let payloadData = decodeBase64URL(String(parts[1])) else { return nil }

        guard let header = prettyPrintedJSON(from: headerData),
              let payload = prettyPrintedJSON(from: payloadData) else { return nil }

        return JWTInfo(header: header, payload: payload)
    }

    private nonisolated func firstJWTCandidate(in text: String, maxTokenLength: Int) -> String? {
        var buffer: [UInt8] = []
        buffer.reserveCapacity(256)
        var dotCount = 0
        var segmentLength = 0
        var discardingOversizedCandidate = false

        func reset() {
            buffer.removeAll(keepingCapacity: true)
            dotCount = 0
            segmentLength = 0
            discardingOversizedCandidate = false
        }

        func currentToken() -> String? {
            guard dotCount >= 2, segmentLength > 0 else { return nil }
            return String(bytes: buffer, encoding: .utf8)
        }

        for byte in text.utf8 {
            if Self.isJWTByte(byte) {
                segmentLength += 1
                guard !discardingOversizedCandidate else { continue }
                buffer.append(byte)
                if buffer.count > maxTokenLength {
                    discardingOversizedCandidate = true
                }
                continue
            }

            if byte == 46 { // "."
                if discardingOversizedCandidate {
                    if dotCount >= 2 { return nil }
                    continue
                }
                guard !buffer.isEmpty, segmentLength > 0 else {
                    reset()
                    continue
                }
                if dotCount >= 2 {
                    return currentToken()
                }
                buffer.append(byte)
                dotCount += 1
                segmentLength = 0
                if buffer.count > maxTokenLength {
                    discardingOversizedCandidate = true
                }
                continue
            }

            if discardingOversizedCandidate, dotCount >= 2 {
                return nil
            }
            if let token = currentToken() {
                return token
            }
            reset()
        }

        if discardingOversizedCandidate, dotCount >= 2 {
            return nil
        }
        return currentToken()
    }

    private nonisolated static func isJWTByte(_ byte: UInt8) -> Bool {
        (byte >= 65 && byte <= 90) ||  // A-Z
        (byte >= 97 && byte <= 122) || // a-z
        (byte >= 48 && byte <= 57) ||  // 0-9
        byte == 95 ||                  // _
        byte == 45                     // -
    }

    private nonisolated func decodeBase64URL(_ input: String) -> Data? {
        var normalized = input
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")

        let remainder = normalized.count % 4
        if remainder != 0 {
            normalized += String(repeating: "=", count: 4 - remainder)
        }

        return Data(base64Encoded: normalized)
    }

    private nonisolated func prettyPrintedJSON(from data: Data, maxLength: Int = 4000) -> String? {
        if let object = try? JSONSerialization.jsonObject(with: data, options: []),
           let prettyData = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]),
           var string = String(data: prettyData, encoding: .utf8) {
            if string.count > maxLength {
                string = String(string.prefix(maxLength)) + "…"
            }
            return string
        }

        if var fallback = String(data: data, encoding: .utf8) {
            if fallback.count > maxLength {
                fallback = String(fallback.prefix(maxLength)) + "…"
            }
            return fallback
        }

        return nil
    }
}

extension SmartTextService {
    // MARK: - Helpers

    private nonisolated func matches(for pattern: String, in text: String) -> [String] {
        guard let regex = self.regex(for: pattern) else { return [] }
        let range = NSRange(text.startIndex..., in: text)

        var results: [String] = []
        results.reserveCapacity(8)
        regex.enumerateMatches(in: text, range: range) { match, _, _ in
            guard let match, let matchRange = Range(match.range, in: text) else { return }
            results.append(String(text[matchRange]))
        }
        return results
    }
}

// MARK: - Regex Search

extension SmartTextService {
    func searchWithRegex(pattern: String, in text: String) -> [(range: Range<String.Index>, match: String)] {
        guard let regex = self.regex(for: pattern, options: .caseInsensitive) else {
            return []
        }

        let nsRange = NSRange(text.startIndex..., in: text)
        let matches = regex.matches(in: text, range: nsRange)

        return matches.compactMap { match in
            guard let range = Range(match.range, in: text) else { return nil }
            return (range, String(text[range]))
        }
    }
}
