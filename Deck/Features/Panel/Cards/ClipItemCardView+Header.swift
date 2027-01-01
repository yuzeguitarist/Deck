// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

extension ClipItemCardView {
    // MARK: - Header

    var headerTypeSymbolName: String {
        guard item.itemType == .url, let url = item.url else {
            return item.itemType.icon
        }

        switch AppleStreamingMetadataResolver.classifyForCardIcon(url: url) {
        case .podcast:
            if #available(macOS 26.0, *) {
                return "apple.podcasts.pages"
            }
            return "dot.radiowaves.left.and.right"
        case .appleMusicSong:
            return "music.note"
        case .appleMusicAlbum:
            return "music.note.list"
        case .none:
            return item.itemType.icon
        }
    }
    
    var cardHeader: some View {
        ZStack {
            if isEditingTitle {
                titleEditorHeader
            } else if let title = item.displayTitle {
                titleDisplayHeader(title)
                    .padding(.horizontal, item.isImportant ? HorizontalHistoryCardView.markWidth : 0)
                    .overlay(alignment: .trailing) { importantMark }
            } else {
                defaultHeaderContent
            }
        }
        .padding(.horizontal, Const.space12)
        .padding(.vertical, Const.space8)
        .frame(height: Const.cardHeaderSize)
        .background {
            if #available(macOS 26.0, *) {
                Const.headerShape
                    .fill(Const.cardHeaderBackground)
            } else {
                Const.headerShape
                    .fill(Const.cardHeaderBackground)
            }
        }
    }

    var defaultHeaderContent: some View {
        HStack(spacing: Const.space8) {
            if let sourceIconPath = item.sourceIconFilePath {
                HistoryFileIcon(path: sourceIconPath) { Color.clear }
                    .frame(width: headerAppIconSize, height: headerAppIconSize)
            }

            VStack(alignment: .leading, spacing: 1) {
                Text(item.appName.isEmpty ? NSLocalizedString("未知", comment: "Unknown source app") : item.appName)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                // A panel that stays open shows how long ago, using one shared minute clock.
                let _ = minuteClock.minuteTick
                Text(item.timestamp.relativeDate())
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if let queuePos = pasteQueue.queuePosition(of: item) {
                Text("#\(queuePos + 1)")
                    .font(.system(size: 11, weight: .bold))
                    .monospacedDigit()
                    .foregroundStyle(.orange)
                importantMark
            } else {
                VStack(spacing: 1) {
                    HStack(spacing: 4) {
                        Image(systemName: headerTypeSymbolName)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)

                        if item.isTemporary {
                            Image(systemName: "timer")
                                .font(.system(size: 10))
                                .foregroundStyle(.orange)
                        }
                        importantMark
                    }

                    if hasMultipleImages {
                        Text(multiImageTotalText)
                            .font(.system(size: 9, weight: .medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var importantMark: some View {
        if item.isImportant {
            Image(systemName: "pin.fill")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .accessibilityLabel("重要")
        }
    }

    func titleDisplayHeader(_ title: String) -> some View {
        Text(title)
            .font(.system(size: titleFontSize, weight: .semibold))
            .foregroundStyle(.primary)
            .lineLimit(1)
            .truncationMode(.tail)
            .frame(maxWidth: .infinity, alignment: .center)
    }

    var titleEditorHeader: some View {
        InlineTitleEditorField(
            text: $titleDraft,
            isFocused: $titleFieldFocused,
            placeholder: String(localized: "输入标题"),
            fontSize: titleFontSize,
            alignment: .left,
            onSubmit: commitTitleEdit,
            onCancel: cancelTitleEdit
        )
        .onChange(of: titleDraft) { _, newValue in
            sanitizeTitleDraft(newValue)
        }
        .padding(.horizontal, Const.space8)
        .padding(.vertical, 4)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Const.elementBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(Const.adaptiveGray(0.35, darkOpacity: 0.5), lineWidth: 0.6)
        )
        .frame(maxWidth: .infinity, alignment: .center)
    }
}
