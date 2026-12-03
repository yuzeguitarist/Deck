// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import AppKit

// MARK: - Virtual File Generation

extension SmartTextService {
    nonisolated func generateSmartFilename(for text: String, preferredName: String? = nil) -> (filename: String, extension: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)

        // 0. High-confidence special formats must be detected before code languages: a diff contains
        // snippets in many languages and would otherwise be misdetected as .swift/.py etc.
        if let specialExt = detectHighConfidenceTextFileExtension(in: trimmed) {
            let baseName = preferredName ?? generateBaseFilename(from: trimmed, maxLength: 30)
            return (baseName, specialExt)
        }

        // Parsed at most once; this runs on the main thread while dragging.
        var strictJSON: Bool?
        func isStrictJSON() -> Bool {
            if let strictJSON { return strictJSON }
            let result = Self.isStrictJSONDocument(trimmed)
            strictJSON = result
            return result
        }

        // A `.json` file must contain parseable JSON; heuristics alone are not enough.
        // Very large texts keep the detector's answer instead of a full parse.
        if let language = detectCodeLanguage(in: trimmed),
           language != .json
            || (trimmed.utf8.count > Self.strictJSONCheckByteLimit ? Self.opensJSONContainer(trimmed) : isStrictJSON()) {
            let baseName = preferredName ?? generateBaseFilename(from: trimmed, maxLength: 30)
            return (baseName, language.fileExtension)
        }

        if trimmed.hasPrefix("{") || trimmed.hasPrefix("["), isStrictJSON() {
            let baseName = preferredName ?? "data"
            return (baseName, "json")
        }

        if isMarkdown(trimmed) {
            let baseName = preferredName ?? generateBaseFilename(from: trimmed, maxLength: 30)
            return (baseName, "md")
        }

        if isURL(trimmed) {
            return ("link", "url")
        }

        let baseName = preferredName ?? generateBaseFilename(from: trimmed, maxLength: 30)
        return (baseName, "txt")
    }

    nonisolated static let strictJSONCheckByteLimit = 4 * 1024 * 1024

    nonisolated static func isStrictJSONDocument(_ text: String) -> Bool {
        guard opensJSONContainer(text), let data = text.data(using: .utf8) else { return false }
        return (try? JSONSerialization.jsonObject(with: data)) != nil
    }

    private nonisolated func generateBaseFilename(from text: String, maxLength: Int) -> String {
        let firstLine = text.components(separatedBy: .newlines).first ?? text
        var baseName = String(firstLine.prefix(maxLength))

        let invalidChars = CharacterSet(charactersIn: "/\\:*?\"<>|")
        baseName = baseName.components(separatedBy: invalidChars).joined(separator: "_")

        baseName = baseName.trimmingCharacters(in: .whitespaces)

        if baseName.isEmpty || baseName.count < 3 {
            let dateFormatter = DateFormatter()
            dateFormatter.dateFormat = "yyyyMMdd_HHmmss"
            return "snippet_\(dateFormatter.string(from: Date()))"
        }

        if firstLine.count > maxLength {
            baseName += "..."
        }

        return baseName
    }

    // MARK: - Smart Filename Special Format Detection

    /// Structurally strong text formats must be recognized before language detection,
    /// otherwise code snippets inside a diff get it misdetected as a language file (e.g. Swift).
    private nonisolated func detectHighConfidenceTextFileExtension(in text: String) -> String? {
        if isLikelyDiffOrPatch(text) { return "patch" }

        if isLikelyLilyPond(text) { return "ly" }

        // 3) XML family (only when it has the XML declaration, to avoid false positives)
        if let xmlExt = detectXMLFamilyExtension(in: text) { return xmlExt }

        return nil
    }

    private nonisolated func isLikelyDiffOrPatch(_ text: String) -> Bool {
        // Limit the scan length so huge dragged text adds no extra cost
        let sample = String(text.prefix(200_000))

        var hasDiffGit = false
        var hasHunkHeader = false
        var hasMinusFileHeader = false
        var hasPlusFileHeader = false
        var hasGitBinaryPatch = false
        var hasBinaryFilesLine = false

        var changedLineCount = 0

        var scannedLines = 0
        sample.enumerateLines { line, stop in
            scannedLines += 1
            if scannedLines > 500 {
                stop = true
                return
            }

            if line.hasPrefix("diff --git ") {
                hasDiffGit = true
                return
            }

            if line.hasPrefix("@@") {
                // @@ -1,2 +1,2 @@ (unified) / @@@ for combined diff
                hasHunkHeader = true
                return
            }

            if line.hasPrefix("--- ") {
                hasMinusFileHeader = true
                return
            }

            if line.hasPrefix("+++ ") {
                hasPlusFileHeader = true
                return
            }

            if line.hasPrefix("GIT binary patch") {
                hasGitBinaryPatch = true
                return
            }

            if line.hasPrefix("Binary files ") {
                hasBinaryFilesLine = true
                return
            }

            if line.hasPrefix("+") && !line.hasPrefix("+++") {
                changedLineCount += 1
                return
            }

            if line.hasPrefix("-") && !line.hasPrefix("---") {
                changedLineCount += 1
                return
            }
        }

        let hasFileHeaderPair = hasMinusFileHeader && hasPlusFileHeader

        if hasGitBinaryPatch || hasBinaryFilesLine {
            return true
        }

        // Git diff normally includes diff --git and either file headers or hunks
        if hasDiffGit && (hasFileHeaderPair || hasHunkHeader) {
            return true
        }

        // Unified diff without diff --git
        if hasFileHeaderPair && hasHunkHeader {
            return true
        }

        // Hunk-only snippet (e.g. copied from a UI)
        if hasHunkHeader && changedLineCount >= 3 {
            return true
        }

        return false
    }

    private nonisolated func isLikelyLilyPond(_ text: String) -> Bool {
        // LilyPond files usually declare a version: \version "2.24.0"
        let sample = String(text.prefix(20_000))

        var scannedLines = 0
        var foundVersionDirective = false

        sample.enumerateLines { line, stop in
            scannedLines += 1
            if scannedLines > 80 {
                stop = true
                return
            }

            var trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }

            // Skip LilyPond comments: %, %{ ... %}
            if trimmed.hasPrefix("%") { return }

            if trimmed.hasPrefix("\u{feff}") {
                trimmed = String(trimmed.dropFirst())
            }

            if trimmed.hasPrefix("\\version") {
                // Keep it strict to avoid false positives
                if trimmed.range(
                    of: #"^\\version\s+"[0-9]+(\.[0-9]+)*""#,
                    options: [.regularExpression]
                ) != nil {
                    foundVersionDirective = true
                    stop = true
                    return
                }
            }
        }

        return foundVersionDirective
    }

    /// XML family detection; only with an XML declaration, so HTML fragments aren't mistaken for XML.
    private nonisolated func detectXMLFamilyExtension(in text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)

        let normalized: String
        if trimmed.hasPrefix("\u{feff}") {
            normalized = String(trimmed.dropFirst())
        } else {
            normalized = trimmed
        }

        let head = normalized.prefix(4096).lowercased()
        guard head.hasPrefix("<?xml") else { return nil }

        if head.contains("<svg") { return "svg" }

        if head.contains("<plist") || head.contains("doctype plist") { return "plist" }

        return "xml"
    }
}
