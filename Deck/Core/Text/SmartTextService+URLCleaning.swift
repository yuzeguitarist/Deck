// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import AppKit

// MARK: - URL Cleaning

extension SmartTextService {
    /// Tracking parameters used across sites; matched by full name only.
    private static let trackingParams: Set<String> = [
        "fbclid", "gclid", "dclid", "msclkid", "twclid", "ttclid",
        "gbraid", "wbraid", "srsltid", "yclid", "ysclid", "irclickid",
        "utm_source", "utm_medium", "utm_campaign", "utm_term", "utm_content",
        "utm_id", "utm_source_platform", "utm_creative_format", "utm_marketing_tactic",
        "_ga", "_gl", "_hsenc", "_hsmi", "_openstat",
        "mc_cid", "mc_eid", "oly_anon_id", "oly_enc_id", "s_kwcid", "zanpid",
    ]

    private static let siteTrackingParams: [String: Set<String>] = [
        "youtube.com": ["si"],
        "youtu.be": ["si", "is"],
        "instagram.com": ["igsh", "igshid", "ig_rid"],
        "bilibili.com": ["vd_source", "spm_id_from", "trackid", "share_source", "unique_k", "buvid", "share_session_id"],
        "open.spotify.com": ["si"],
        "tiktok.com": ["_r", "_t", "share_iid", "share_app_name"],
        "taobao.com": ["spm", "scm"],
    ]

    // A signature may cover the whole query string, so even recognizable tracking parameters must be kept.
    private static let signatureParams: Set<String> = [
        "sig", "signature", "sign", "hmac", "oauth_signature", "x-amz-signature", "x-goog-signature",
    ]

    func cleanTrackingParams(from text: String) -> (original: String, cleaned: String, didClean: Bool) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let unchanged = (trimmed, trimmed, false)

        // Signatures and navigation may use the raw spelling of the query, so parse only parameter names.
        let scalars = trimmed.unicodeScalars
        let fragmentStart = scalars.firstIndex(of: "#") ?? scalars.endIndex
        guard let queryStart = scalars[..<fragmentStart].firstIndex(of: "?"),
              trimmed.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
              let components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              let parsedHost = components.host, !parsedHost.isEmpty else {
            return unchanged
        }

        let query = scalars[scalars.index(after: queryStart)..<fragmentStart]
        // Legacy URLs may also separate parameters with semicolons.
        guard !query.contains(";") else { return unchanged }

        let host = parsedHost.lowercased()
        let hostname = host.hasSuffix(".") ? String(host.dropLast()) : host
        let siteParams = Self.siteTrackingParams.first {
            hostname == $0.key || hostname.hasSuffix("." + $0.key)
        }?.value ?? []
        let fields = query.split(separator: "&", omittingEmptySubsequences: false)
        var keptFields: [String] = []
        for field in fields {
            if let name = String(field.prefix { $0 != "=" }).removingPercentEncoding?.lowercased() {
                guard !Self.signatureParams.contains(name) else { return unchanged }
                if Self.trackingParams.contains(name) || siteParams.contains(name) { continue }
            }
            keptFields.append(String(field))
        }
        guard keptFields.count != fields.count else { return unchanged }

        let cleanedQuery = keptFields.isEmpty ? "" : "?" + keptFields.joined(separator: "&")
        let cleaned = String(scalars[..<queryStart]) + cleanedQuery + String(scalars[fragmentStart...])
        return (trimmed, cleaned, true)
    }

    /// Removes hard line breaks left by copying from PDFs or web pages.
    nonisolated func removeSmartLineBreaks(from text: String) -> String {
        let normalized = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        guard normalized.contains("\n") else { return text }

        let lines = normalized.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        guard lines.count >= 3 else { return text }
        guard !shouldSkipLineBreakCleanup(normalized) else { return text }

        var output: [String] = []
        output.reserveCapacity(lines.count)

        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: CharacterSet.whitespaces)
            if line.isEmpty {
                if output.last != "" {
                    output.append("")
                }
                continue
            }

            if output.isEmpty || output.last == "" {
                output.append(line)
                continue
            }

            let prev = output.removeLast()
            output.append(joinLine(prev: prev, next: line))
        }

        return output.joined(separator: "\n")
    }

    nonisolated func isURL(_ text: String) -> Bool {
        normalizeURLCandidate(text) != nil
    }

    private nonisolated func shouldSkipLineBreakCleanup(_ text: String) -> Bool {
        let lower = text.lowercased()
        let codeIndicators = [
            "```", "{", "}", ";", "->", "=>",
            "class ", "func ", "def ", "import ", "let ", "var ", "const "
        ]
        let codeHitCount = codeIndicators.filter { lower.contains($0) }.count
        if codeHitCount >= 2 { return true }

        let lines = lower.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        var listLineCount = 0
        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: CharacterSet.whitespaces)
            if line.hasPrefix("- ") || line.hasPrefix("• ") || line.hasPrefix("* ") {
                listLineCount += 1
                continue
            }
            if let first = line.first, first.isNumber,
               line.contains(". ") || line.contains(") ") {
                listLineCount += 1
            }
        }
        return listLineCount >= 3
    }

    private nonisolated func joinLine(prev: String, next: String) -> String {
        let left = prev.trimmingCharacters(in: .whitespaces)
        let right = next.trimmingCharacters(in: .whitespaces)

        if shouldRemoveHyphen(left: left, right: right) {
            var trimmedLeft = left
            trimmedLeft.removeLast()
            return trimmedLeft + right
        }

        if shouldJoinWithoutSpace(left: left, right: right) {
            return left + right
        }

        return left + " " + right
    }

    private nonisolated func shouldRemoveHyphen(left: String, right: String) -> Bool {
        guard let last = left.last, let first = right.first else { return false }
        let hyphens: Set<Character> = ["-", "‐", "‑", "‒", "–", "—", "－", "\u{00AD}"]
        guard hyphens.contains(last) else { return false }
        return first.isLetter
    }

    private nonisolated func shouldJoinWithoutSpace(left: String, right: String) -> Bool {
        guard let last = left.last, let first = right.first else { return false }
        return last.isChineseCharacter || first.isChineseCharacter
    }
}
