// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Foundation
import SwiftUI

struct UpdatePromptView: View {
    @Bindable var updateService: UpdateService
    let update: UpdateInfo
    let onDismiss: () -> Void

    private var titleText: String {
        "Deck \(ReleaseTagHint.normalizedDisplayTag(update.tag))"
    }

    private var releaseNotesText: String {
        ReleaseNotesCleaner.clean(update.releaseNotes)
            ?? NSLocalizedString("暂无更新说明", comment: "Update: no release notes")
    }

    private var isFixRelease: Bool {
        ReleaseTagHint.containsFix(update.tag)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(spacing: 10) {
                AppIconView(size: 72)
                Text(titleText)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(SettingsColors.textPrimary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 8)
            .padding(.bottom, 20)

            SettingsSectionTitle(title: NSLocalizedString("更新说明", comment: "Update: release notes title")) {
                EmptyView()
            }
            .padding(.bottom, SettingsMetrics.sectionTitleSpacing)

            UpdateReleaseNotesView(text: releaseNotesText)
                .padding(.horizontal, SettingsMetrics.rowHorizontalPadding)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background {
                    RoundedRectangle(cornerRadius: SettingsMetrics.groupRadius, style: .continuous)
                        .fill(SettingsColors.surface)
                }

            if let error = updateService.lastError, !error.isEmpty {
                Text(error)
                    .font(.system(size: SettingsMetrics.footerFontSize))
                    .foregroundStyle(SettingsColors.danger)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, SettingsMetrics.rowHorizontalPadding)
                    .padding(.top, SettingsMetrics.footerSpacing)
            } else if let status = updateService.statusText, !status.isEmpty {
                SettingsFooterText(status)
                    .padding(.top, SettingsMetrics.footerSpacing)
            }

            HStack(spacing: 8) {
                Spacer(minLength: 0)
                Button(NSLocalizedString("现在不行", comment: "Update: cancel button")) {
                    onDismiss()
                }
                .buttonStyle(SettingsButtonStyle())
                .keyboardShortcut(.cancelAction)

                Button(NSLocalizedString("立即更新", comment: "Update: install button")) {
                    updateService.install(update)
                }
                .buttonStyle(SettingsButtonStyle(role: .primary))
                .keyboardShortcut(.defaultAction)
                .disabled(updateService.isInstalling)
            }
            .padding(.top, 16)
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
