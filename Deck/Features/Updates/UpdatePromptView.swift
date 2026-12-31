// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Foundation
import SwiftUI

struct UpdatePromptView: View {
    @Bindable var updateService: UpdateService
    let update: UpdateInfo
    let onDismiss: () -> Void

    @State private var scroll = UpdatePromptHeader.Scroll()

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
        let headerHeight = UpdatePromptHeader.height(isFix: isFixRelease)
        MarkdownTextPreviewView(
            text: releaseNotesText,
            textHorizontalInset: Self.margin,
            ends: ScrollEnds(
                top: .init(rest: headerHeight, scrollers: headerHeight), bottom: .init(rest: Self.footerHeight, scrollers: Self.footerHeight)
            )
        ) { scroll.move(to: $0) }
        .overlay(alignment: .top) {
            // The notes get below the header only once it is one line.
            ProgressiveBlur(edge: .top).frame(height: Self.topBlurHeight)
        }
        .overlay(alignment: .top) {
            UpdatePromptHeader(title: titleText, isFix: isFixRelease, scroll: scroll)
        }
        .overlay(alignment: .bottom) {
            footer
                .padding(.horizontal, Self.margin)
                .frame(height: Self.footerHeight)
                .background(alignment: .bottom) {
                    ProgressiveBlur(edge: .bottom).frame(height: Self.bottomBlurHeight)
                }
        }
        .frame(width: 520, height: 620)
        .background(SettingsColors.background)
    }

    private static let margin: CGFloat = 28
    private static let footerHeight: CGFloat = 84
    /// Both blurs are even behind the title and the buttons, and grow over two lines of the notes beside them.
    private static let topBlurHeight: CGFloat = 76
    private static let bottomBlurHeight: CGFloat = 104

    private var footer: some View {
        HStack(spacing: 8) {
            if let error = updateService.lastError, !error.isEmpty {
                Text(error)
                    .foregroundStyle(SettingsColors.danger)
            } else if let status = updateService.statusText, !status.isEmpty {
                Text(status)
                    .foregroundStyle(SettingsColors.textSecondary)
            }
            Spacer(minLength: 0)
            Button(NSLocalizedString("现在不行", comment: "Update: cancel button")) {
                onDismiss()
            }
            .buttonStyle(SettingsButtonStyle())
            .keyboardShortcut(.cancelAction)
            .fixedSize()

            Button(NSLocalizedString("立即更新", comment: "Update: install button")) {
                updateService.install(update)
            }
            .buttonStyle(SettingsButtonStyle(role: .primary))
            .keyboardShortcut(.defaultAction)
            .disabled(updateService.isInstalling)
            .fixedSize()
        }
        .font(.system(size: SettingsMetrics.footerFontSize))
        .lineLimit(3)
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
