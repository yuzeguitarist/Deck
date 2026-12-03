// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Foundation
import SwiftUI

struct UpdatePromptView: View {
    @Bindable var updateService: UpdateService
    let update: UpdateInfo
    let onDismiss: () -> Void

    private var titleText: String {
        "Deck | \(ReleaseTagHint.normalizedDisplayTag(update.tag))"
    }

    private var releaseNotesText: String {
        ReleaseNotesCleaner.clean(update.releaseNotes)
            ?? NSLocalizedString("暂无更新说明", comment: "Update: no release notes")
    }

    private var updateButtonBackground: Color {
        Color(light: "1976D2", dark: "4C7DBA")
    }

    private var isFixRelease: Bool {
        ReleaseTagHint.containsFix(update.tag)
    }

    var body: some View {
        VStack(spacing: 16) {
            VStack(spacing: 10) {
                AppIconView(size: 80)
                Text(titleText)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(SettingsColors.textPrimary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 6)

            Text(NSLocalizedString("更新说明", comment: "Update: release notes title"))
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(SettingsColors.textSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)

            UpdateReleaseNotesView(text: releaseNotesText)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(14)
                .background(
                    RoundedRectangle(cornerRadius: 12)
                        .fill(SettingsColors.surfaceVariant)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(SettingsColors.divider, lineWidth: 1)
                )

            if let error = updateService.lastError, !error.isEmpty {
                Text(error)
                    .font(.system(size: 11))
                    .foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else if let status = updateService.statusText, !status.isEmpty {
                Text(status)
                    .font(.system(size: 11))
                    .foregroundStyle(SettingsColors.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            HStack(spacing: 12) {
                Button(NSLocalizedString("现在不行", comment: "Update: cancel button")) {
                    onDismiss()
                }
                .buttonStyle(.plain)
                .font(.system(size: 13))
                .foregroundStyle(SettingsColors.textSecondary)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: 8)
                        .fill(SettingsColors.surfaceVariant)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(SettingsColors.divider, lineWidth: 1)
                )

                Spacer()

                Button(NSLocalizedString("立即更新", comment: "Update: install button")) {
                    updateService.install(update)
                }
                .buttonStyle(.plain)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 18)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: 8)
                        .fill(updateButtonBackground)
                )
                .opacity(updateService.isInstalling ? 0.7 : 1.0)
                .disabled(updateService.isInstalling)
            }
        }
        .padding(24)
        .frame(width: 520, height: 620)
        .background(SettingsColors.background)
        .overlay(alignment: .topTrailing) {
            if isFixRelease {
                FixBadgeView()
                    .padding(.top, 12)
                    .padding(.trailing, 12)
            }
        }
    }
}

private struct UpdateReleaseNotesView: NSViewRepresentable {
    let text: String

    func makeNSView(context: Context) -> NSScrollView {
        let textView = NSTextView()
        textView.isEditable = false
        textView.isSelectable = true
        textView.drawsBackground = false
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainerInset = .zero
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.heightTracksTextView = false
        textView.textColor = NSColor(SettingsColors.textPrimary)
        textView.linkTextAttributes = [
            .foregroundColor: NSColor(SettingsColors.accent),
            .underlineStyle: NSUnderlineStyle.single.rawValue
        ]

        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.documentView = textView
        return scrollView
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        guard let textView = nsView.documentView as? NSTextView else { return }
        textView.textColor = NSColor(SettingsColors.textPrimary)
        textView.font = NSFont.systemFont(ofSize: 13)
        if let container = textView.textContainer {
            container.containerSize = NSSize(width: nsView.contentSize.width, height: CGFloat.greatestFiniteMagnitude)
        }
        let rendered = ReleaseNotesRenderer.render(text)
        if textView.textStorage?.string != rendered.string {
            textView.textStorage?.setAttributedString(rendered)
        }
    }
}

private enum ReleaseNotesRenderer {
    static func render(_ text: String) -> NSAttributedString {
        let prepared = prepare(text)
        let lines = prepared.components(separatedBy: "\n")
        let output = NSMutableAttributedString()
        var previousWasBlank = false
        var inCodeBlock = false

        for rawLine in lines {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)

            if trimmed.hasPrefix("```") {
                inCodeBlock.toggle()
                continue
            }

            if trimmed.isEmpty {
                if !previousWasBlank {
                    output.append(NSAttributedString(string: "\n"))
                }
                previousWasBlank = true
                continue
            }
            previousWasBlank = false

            if inCodeBlock {
                let codeFont = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
                let line = renderInline(rawLine, baseFont: codeFont, color: NSColor(SettingsColors.textSecondary))
                append(line, to: output, paragraphStyle: paragraphStyle())
                continue
            }

            if let heading = parseHeading(from: trimmed) {
                let font = headingFont(level: heading.level)
                let line = renderInline(heading.text, baseFont: font, color: NSColor(SettingsColors.textPrimary))
                append(
                    line,
                    to: output,
                    paragraphStyle: paragraphStyle(spacingAfter: headingSpacing(level: heading.level))
                )
                continue
            }

            if isHorizontalRule(trimmed) {
                let hr = NSAttributedString(
                    string: "----------------",
                    attributes: [
                        .font: NSFont.systemFont(ofSize: 11),
                        .foregroundColor: NSColor(SettingsColors.divider)
                    ]
                )
                append(hr, to: output, paragraphStyle: paragraphStyle(spacingAfter: 4))
                continue
            }

            if let quote = parseBlockquote(from: rawLine) {
                let font = italicFont(base: NSFont.systemFont(ofSize: 13))
                let content = "| " + quote
                let line = renderInline(content, baseFont: font, color: NSColor(SettingsColors.textSecondary))
                append(line, to: output, paragraphStyle: paragraphStyle(headIndent: 10, firstLineHeadIndent: 0))
                continue
            }

            if let listItem = parseListItem(from: trimmed) {
                let font = NSFont.systemFont(ofSize: 13)
                let line = renderInline(listItem, baseFont: font, color: NSColor(SettingsColors.textPrimary))
                append(line, to: output, paragraphStyle: paragraphStyle(headIndent: 14, firstLineHeadIndent: 0))
                continue
            }

            let line = renderInline(rawLine, baseFont: NSFont.systemFont(ofSize: 13), color: NSColor(SettingsColors.textPrimary))
            append(line, to: output, paragraphStyle: paragraphStyle())
        }

        return output
    }

    private static func prepare(_ text: String) -> String {
        var result = text
        result = result.replacingOccurrences(of: "\r\n", with: "\n")
        result = result.replacingOccurrences(of: "\r", with: "\n")
        result = result.replacingOccurrences(
            of: "<br\\s*/?>",
            with: "\n",
            options: [.regularExpression, .caseInsensitive]
        )
        result = result.replacingOccurrences(
            of: "</p>",
            with: "\n\n",
            options: [.regularExpression, .caseInsensitive]
        )
        result = result.replacingOccurrences(
            of: "<p[^>]*>",
            with: "",
            options: [.regularExpression, .caseInsensitive]
        )
        result = result.replacingOccurrences(
            of: "<[^>]+>",
            with: "",
            options: [.regularExpression, .caseInsensitive]
        )
        result = decodeHTMLEntities(result)
        result = collapseExtraLineBreaks(in: result)
        result = result.trimmingCharacters(in: .whitespacesAndNewlines)
        return result
    }

    private static func decodeHTMLEntities(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
    }

    private static func collapseExtraLineBreaks(in text: String) -> String {
        text.replacingOccurrences(
            of: "\n{2,}",
            with: "\n",
            options: [.regularExpression]
        )
    }

    private static func renderInline(
        _ text: String,
        baseFont: NSFont,
        color: NSColor
    ) -> NSAttributedString {
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace,
            failurePolicy: .returnPartiallyParsedIfPossible
        )

        let base: NSAttributedString
        if let parsed = try? AttributedString(markdown: text, options: options) {
            base = NSAttributedString(parsed)
        } else {
            base = NSAttributedString(string: text)
        }

        let mutable = NSMutableAttributedString(attributedString: base)
        let full = NSRange(location: 0, length: mutable.length)
        mutable.addAttribute(.font, value: baseFont, range: full)
        mutable.addAttribute(.foregroundColor, value: color, range: full)

        mutable.enumerateAttribute(.inlinePresentationIntent, in: full) { value, range, _ in
            guard let intent = value as? InlinePresentationIntent else { return }
            var font = baseFont
            if intent.contains(.stronglyEmphasized) {
                font = NSFont.systemFont(ofSize: baseFont.pointSize, weight: .bold)
            }
            if intent.contains(.emphasized) {
                font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask)
            }
            mutable.addAttribute(.font, value: font, range: range)
        }

        mutable.enumerateAttribute(.link, in: full) { value, range, _ in
            guard value != nil else { return }
            mutable.addAttributes([
                .foregroundColor: NSColor(SettingsColors.accent),
                .underlineStyle: NSUnderlineStyle.single.rawValue
            ], range: range)
        }

        return mutable
    }

    private static func parseHeading(from line: String) -> (level: Int, text: String)? {
        var level = 0
        for ch in line {
            if ch == "#" { level += 1 } else { break }
        }
        guard level > 0, level <= 6 else { return nil }
        let index = line.index(line.startIndex, offsetBy: level)
        guard index < line.endIndex, line[index] == " " else { return nil }
        let text = String(line[line.index(after: index)...]).trimmingCharacters(in: .whitespaces)
        return (level, text.isEmpty ? line : text)
    }

    private static func isHorizontalRule(_ line: String) -> Bool {
        let trimmed = line.replacingOccurrences(of: " ", with: "")
        return trimmed == "---" || trimmed == "***" || trimmed == "___"
    }

    private static func parseBlockquote(from line: String) -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix(">") else { return nil }
        var content = trimmed
        content.removeFirst()
        if content.hasPrefix(" ") { content.removeFirst() }
        return content.trimmingCharacters(in: .whitespaces)
    }

    private static func parseListItem(from line: String) -> String? {
        if line.hasPrefix("- ") || line.hasPrefix("* ") || line.hasPrefix("+ ") {
            let content = line.dropFirst(2)
            return "- " + content
        }

        if let dotIndex = line.firstIndex(of: ".") {
            let numberPart = line[..<dotIndex]
            if !numberPart.isEmpty, numberPart.allSatisfy({ $0.isNumber }) {
                let rest = line[line.index(after: dotIndex)...]
                if rest.hasPrefix(" ") {
                    let content = rest.dropFirst()
                    return "\(numberPart). " + content
                }
            }
        }

        return nil
    }

    private static func headingFont(level: Int) -> NSFont {
        switch level {
        case 1: return NSFont.systemFont(ofSize: 16, weight: .bold)
        case 2: return NSFont.systemFont(ofSize: 15, weight: .semibold)
        case 3: return NSFont.systemFont(ofSize: 14, weight: .semibold)
        case 4: return NSFont.systemFont(ofSize: 13, weight: .semibold)
        case 5: return NSFont.systemFont(ofSize: 13, weight: .medium)
        default: return NSFont.systemFont(ofSize: 13, weight: .regular)
        }
    }

    private static func headingSpacing(level: Int) -> CGFloat {
        switch level {
        case 1: return 4
        case 2: return 3
        default: return 2
        }
    }

    private static func italicFont(base: NSFont) -> NSFont {
        NSFontManager.shared.convert(base, toHaveTrait: .italicFontMask)
    }

    private static func paragraphStyle(
        spacingAfter: CGFloat = 0,
        headIndent: CGFloat = 0,
        firstLineHeadIndent: CGFloat = 0
    ) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.paragraphSpacing = spacingAfter
        style.headIndent = headIndent
        style.firstLineHeadIndent = firstLineHeadIndent
        return style
    }

    private static func append(
        _ line: NSAttributedString,
        to output: NSMutableAttributedString,
        paragraphStyle: NSParagraphStyle
    ) {
        let mutable = NSMutableAttributedString(attributedString: line)
        let full = NSRange(location: 0, length: mutable.length)
        mutable.addAttribute(.paragraphStyle, value: paragraphStyle, range: full)
        output.append(mutable)
        output.append(NSAttributedString(string: "\n"))
    }

}

private struct FixBadgeView: View {
    private var background: Color {
        Color(light: "FDECEC", dark: "3A1D1D")
    }

    private var textColor: Color {
        Color(light: "C62828", dark: "FFB4B4")
    }

    var body: some View {
        VStack(alignment: .trailing, spacing: 2) {
            Text("重要修复")
                .font(.system(size: 11, weight: .semibold))
            Text("强烈建议升级")
                .font(.system(size: 10))
        }
        .foregroundStyle(textColor)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(background)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(textColor.opacity(0.35), lineWidth: 1)
        )
    }
}

private enum ReleaseTagHint {
    static func containsFix(_ tag: String) -> Bool {
        let normalized = tag
            .replacingOccurrences(of: "（", with: "(")
            .replacingOccurrences(of: "）", with: ")")
            .lowercased()

        if normalized.contains("hotfix") {
            return true
        }

        let pattern = "(^|[^a-z0-9])fix([^a-z0-9]|$)"
        return normalized.range(of: pattern, options: [.regularExpression]) != nil
    }

    static func normalizedDisplayTag(_ tag: String) -> String {
        var normalized = tag
            .replacingOccurrences(of: "（", with: "(")
            .replacingOccurrences(of: "）", with: ")")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        if normalized.contains("("), !normalized.contains(")") {
            normalized += ")"
        }

        if normalized.contains(")"), !normalized.contains("(") {
            normalized = "(" + normalized
        }

        normalized = normalized.replacingOccurrences(
            of: "([A-Za-z0-9])\\(",
            with: "$1 (",
            options: [.regularExpression]
        )

        return normalized
    }
}

#Preview {
    UpdatePromptView(
        updateService: UpdateService.shared,
        update: UpdateInfo(
            version: SemVer(1, 1, 9),
            tag: "v1.1.9",
            releasePageURL: URL(string: "https://github.com")!,
            downloadURL: URL(string: "https://github.com")!,
            releaseNotes: "## Release Notes v1.1.9\n\n- Example note",
            publishedAt: nil,
            assetName: "Deck.dmg",
            assetSHA256: String(repeating: "a", count: 64),
            assetSize: 1024,
            assetVersionTag: "1.1.9"
        ),
        onDismiss: {}
    )
}
