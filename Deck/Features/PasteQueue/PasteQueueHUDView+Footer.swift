// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

extension PasteQueueHUDView {
    // MARK: - Footer Bar (34 pt Strictly Fixed)

    func footerBar(queueShortcutText: String, isInterceptingCmdV: Bool) -> some View {
        let bannerID = footerBannerIdentifier(queueShortcutText: queueShortcutText, isInterceptingCmdV: isInterceptingCmdV)
        let isTransientToast = viewModel.footerToast == .skippedPrivate || isStackFullToast

        return VStack(spacing: 0) {
            Spacer().frame(height: 5)

            Rectangle()
                .fill(SettingsColors.divider)
                .frame(height: 0.5)
                .padding(.horizontal, 12)

            HStack(spacing: 6) {
                ZStack(alignment: .leading) {
                    footerLeftContent(
                        queueShortcutText: queueShortcutText,
                        isInterceptingCmdV: isInterceptingCmdV
                    )
                    .id(bannerID)
                    .transition(footerBannerTransition)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .clipped()
                .animation(
                    reduceMotion ? PasteQueueHUDMotion.reduceMotionCrossfade : PasteQueueHUDMotion.toastSwap,
                    value: bannerID
                )

                if !isTransientToast {
                    footerTrailingControls
                }
            }
            .padding(.leading, 14)
            .padding(.trailing, 8)
            .padding(.top, 3)
            .padding(.bottom, 5.5)
            .frame(height: 28.5)
        }
        .frame(height: PasteQueueHUDMetrics.footerHeight)
        .coordinateSpace(name: Self.footerSpace)
        .onPreferenceChange(PasteQueueHUDFooterRectsKey.self) { rects in
            onFooterInteractiveRectsChanged?(rects)
        }
    }

    private var isStackFullToast: Bool {
        if case .stackFull = viewModel.footerToast { return true }
        return false
    }

    private func footerBannerIdentifier(queueShortcutText: String, isInterceptingCmdV: Bool) -> String {
        if let toast = viewModel.footerToast {
            switch toast {
            case .skippedPrivate: return "toast-private"
            case .stackFull(let limit): return "toast-full-\(limit)"
            case .idleReminder: return "toast-idle"
            }
        }
        if viewModel.isCollectingCopies {
            if isInterceptingCmdV {
                return viewModel.forcePlainText ? "stack-cmdv-plain" : "stack-cmdv"
            }
            return queueShortcutText.isEmpty ? "stack-click" : "stack-custom-\(queueShortcutText)"
        }
        return "panel-queue"
    }

    private var footerBannerTransition: AnyTransition {
        if reduceMotion {
            return .opacity
        }
        return .asymmetric(
            insertion: .opacity.combined(with: .offset(y: 4)),
            removal: .opacity.combined(with: .offset(y: -4))
        )
    }

    @ViewBuilder
    private func footerLeftContent(queueShortcutText: String, isInterceptingCmdV: Bool) -> some View {
        if let toast = viewModel.footerToast {
            switch toast {
            case .skippedPrivate:
                HStack(spacing: 4) {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 9.5, weight: .medium))
                    Text(NSLocalizedString("已跳过私密内容", comment: "Skipped private item toast"))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .font(.system(size: 10.5, weight: .regular))
                .foregroundStyle(PasteStackColors.textMuted)

            case .stackFull(let limit):
                HStack(spacing: 4) {
                    Image(systemName: "exclamationmark.circle")
                        .font(.system(size: 9.5, weight: .semibold))
                    Text(
                        String.localizedStringWithFormat(
                            NSLocalizedString("粘贴栈已满 (%lld)", comment: "Stack full footer toast"),
                            Int64(limit)
                        )
                    )
                    .lineLimit(1)
                    .truncationMode(.tail)
                }
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(PasteStackColors.accentInk)

            case .idleReminder:
                Text(NSLocalizedString("空闲中 · 仍在收集", comment: "Idle reminder footer text"))
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(PasteStackColors.accentInk)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        } else if viewModel.isCollectingCopies {
            if isInterceptingCmdV {
                Text(
                    viewModel.forcePlainText
                        ? NSLocalizedString("⌘V 以纯文本粘贴", comment: "Footer hint Cmd+V plain text")
                        : NSLocalizedString("⌘V 粘贴 · ⌥⇧⌘V 纯文本", comment: "Footer hint Cmd+V paste and Opt+Shift+Cmd+V plain")
                )
                .font(.system(size: 10.5, weight: .regular))
                .foregroundStyle(PasteStackColors.textMuted)
                .lineLimit(1)
                .truncationMode(.tail)
            } else if !queueShortcutText.isEmpty {
                Text(
                    String(
                        format: NSLocalizedString("%@ 粘贴 · ⌘C 添加", comment: "Footer hint custom shortcut and Cmd+C add"),
                        queueShortcutText
                    )
                )
                .font(.system(size: 10.5, weight: .regular))
                .foregroundStyle(PasteStackColors.textMuted)
                .lineLimit(1)
                .truncationMode(.tail)
            } else {
                Text(NSLocalizedString("点按条目直接粘贴", comment: "Click item to paste footer hint"))
                    .font(.system(size: 10.5, weight: .regular))
                    .foregroundStyle(PasteStackColors.textMuted)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        } else {
            // Panel Queue Mode: intentionally free of "⌘" so PasteQueueCheck AX shortcut test matches only Row #1.
            Text(NSLocalizedString("点按条目直接粘贴", comment: "Click item to paste footer hint"))
                .font(.system(size: 10.5, weight: .regular))
                .foregroundStyle(PasteStackColors.textMuted)
                .lineLimit(1)
                .truncationMode(.tail)
        }
    }

    @ViewBuilder
    private var footerTrailingControls: some View {
        let showPasteAll = viewModel.isHUDHovered && viewModel.canPasteAllText && !viewModel.canUndoLastPaste

        if viewModel.footerToast == .idleReminder {
            idleCloseChip(zone: .footer)
        } else {
            // Keep [↩ Undo] permanently anchored at bottom-right (never shove it left on hover).
            // Paste All appears inline on hover only when Undo is absent, and remains in the context menu.
            Group {
                if viewModel.canUndoLastPaste {
                    undoFooterChip
                        .transition(reduceMotion ? .opacity : .scale(scale: 0.92).combined(with: .opacity))
                } else if showPasteAll {
                    pasteAllFooterChip
                        .transition(.opacity)
                }
            }
            .animation(reduceMotion ? PasteQueueHUDMotion.reduceMotionCrossfade : .easeOut(duration: 0.10), value: showPasteAll)
            .animation(reduceMotion ? PasteQueueHUDMotion.reduceMotionCrossfade : .easeOut(duration: 0.12), value: viewModel.canUndoLastPaste)
        }
    }

    func idleCloseChip(zone: PasteQueueHUDInteractiveZone) -> some View {
        Button {
            PasteQueueService.shared.closeQueue(style: .earlyManual)
        } label: {
            Text(NSLocalizedString("关闭", comment: "Close"))
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(isIdleCloseHovered ? SettingsColors.textPrimary : PasteStackColors.textSecondary)
                .padding(.horizontal, 7)
                .frame(height: 20)
                .background(
                    Capsule()
                        .fill(isIdleCloseHovered ? SettingsColors.controlPressed : SettingsColors.surfaceVariant)
                )
        }
        .buttonStyle(PasteQueueHUDPillButtonStyle())
        .onHover { isIdleCloseHovered = $0 }
        .reportHUDInteractiveRect(in: zone)
    }

    /// Compact circular Undo button used in the `40pt` Ready band when the last item was discarded
    /// after an earlier paste (keeping the in-session undo slot reachable without crowding 7-locale text).
    var readyUndoButton: some View {
        Button {
            PasteQueueService.shared.undoLastPaste()
        } label: {
            Image(systemName: "arrow.uturn.backward")
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(isUndoHovered ? SettingsColors.textPrimary : PasteStackColors.textSecondary)
                .frame(width: 22, height: 22)
                .background(
                    Circle()
                        .fill(isUndoHovered ? SettingsColors.controlPressed : SettingsColors.surfaceVariant)
                )
        }
        .buttonStyle(PasteQueueHUDPillButtonStyle())
        .onHover { isUndoHovered = $0 }
        .reportHUDInteractiveRect(in: .ready)
        .help(NSLocalizedString("撤销上次粘贴", comment: "Undo last paste tooltip"))
        .accessibilityLabel(NSLocalizedString("撤销上次粘贴", comment: "Undo last paste tooltip"))
    }

    private var undoFooterChip: some View {
        Button {
            PasteQueueService.shared.undoLastPaste()
        } label: {
            HStack(spacing: 3) {
                Image(systemName: "arrow.uturn.backward")
                    .font(.system(size: 9, weight: .semibold))
                Text(NSLocalizedString("撤销", comment: "Undo"))
                    .font(.system(size: 10.5, weight: .medium))
                    .lineLimit(1)
                    .fixedSize()
            }
            .padding(.horizontal, 7)
            .frame(height: 20)
            .foregroundStyle(isUndoHovered ? SettingsColors.textPrimary : PasteStackColors.textSecondary)
            .background(
                Capsule()
                    .fill(isUndoHovered ? SettingsColors.controlPressed : SettingsColors.surfaceVariant)
            )
        }
        .buttonStyle(PasteQueueHUDPillButtonStyle())
        .onHover { isUndoHovered = $0 }
        .reportHUDInteractiveRect(in: .footer)
        .help(NSLocalizedString("撤销上次粘贴", comment: "Undo last paste tooltip"))
        .accessibilityLabel(NSLocalizedString("撤销上次粘贴", comment: "Undo last paste tooltip"))
    }

    private var pasteAllFooterChip: some View {
        Button {
            PasteQueueService.shared.pasteAllTextItems()
        } label: {
            Text(NSLocalizedString("全部粘贴", comment: "Paste All"))
                .font(.system(size: 10.5, weight: .medium))
                .lineLimit(1)
                .fixedSize()
                .foregroundStyle(isPasteAllHovered ? SettingsColors.textPrimary : PasteStackColors.textSecondary)
                .padding(.horizontal, 7)
                .frame(height: 20)
                .background(
                    Capsule()
                        .fill(isPasteAllHovered ? SettingsColors.controlPressed : SettingsColors.surfaceVariant)
                )
        }
        .buttonStyle(PasteQueueHUDPillButtonStyle())
        .onHover { isPasteAllHovered = $0 }
        .reportHUDInteractiveRect(in: .footer)
    }

    // MARK: - Right-Click Context Menu

    @ViewBuilder
    var hudContextMenuItems: some View {
        let closeTitle = viewModel.isCollectingCopies
            ? NSLocalizedString("关闭粘贴栈", comment: "Close Paste Stack")
            : NSLocalizedString("退出队列模式", comment: "Exit Queue Mode")

        if viewModel.entries.isEmpty {
            if viewModel.canUndoLastPaste {
                Button(NSLocalizedString("撤销上次粘贴", comment: "Undo last paste tooltip")) {
                    PasteQueueService.shared.undoLastPaste()
                }
                Divider()
            }

            Button(closeTitle) {
                PasteQueueService.shared.closeQueue(style: .earlyManual)
            }
        } else {
            if let touchedEntryID {
                Button(
                    viewModel.isCollectingCopies
                        ? NSLocalizedString("从粘贴栈移除", comment: "Remove from stack")
                        : NSLocalizedString("从队列移除", comment: "Remove from queue")
                ) {
                    rowActions.onRemove(touchedEntryID)
                }
                Divider()
            }

            if viewModel.canPasteAllText {
                Button(NSLocalizedString("全部粘贴", comment: "Paste All")) {
                    PasteQueueService.shared.pasteAllTextItems()
                }
            }

            if viewModel.canUndoLastPaste {
                Button(NSLocalizedString("撤销上次粘贴", comment: "Undo last paste tooltip")) {
                    PasteQueueService.shared.undoLastPaste()
                }
            }

            Button(NSLocalizedString("切换粘贴顺序", comment: "Reverse paste order tooltip")) {
                PasteQueueService.shared.toggleOrder()
            }

            Toggle(
                NSLocalizedString("纯文本模式", comment: "Plain text mode tooltip"),
                isOn: Binding(
                    get: { viewModel.forcePlainText },
                    set: { newValue in
                        if newValue != PasteQueueService.shared.forcePlainText {
                            PasteQueueService.shared.togglePlainText()
                        }
                    }
                )
            )

            Button(
                viewModel.isCollectingCopies
                    ? NSLocalizedString("清空粘贴栈", comment: "Clear Stack")
                    : NSLocalizedString("清空队列", comment: "Clear Queue")
            ) {
                PasteQueueService.shared.clearQueue(keepCollectingOpen: viewModel.isCollectingCopies)
            }

            Divider()

            Button(closeTitle) {
                PasteQueueService.shared.closeQueue(style: .earlyManual)
            }
        }
    }
}
