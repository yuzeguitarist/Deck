// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI
import Foundation

extension HistoryListView {
    @ViewBuilder
    var contentSection: some View {
        if shouldShowInitialLoadingState {
            initialLoadingView
        } else if SecurityService.shared.needsAccess {
            keyAccessView
        } else if dataStore.items.isEmpty {
            emptyStateView
        } else {
            scrollContent
        }
    }

    var emptyStateView: some View {
        let trimmedQuery = vm.query.trimmingCharacters(in: .whitespacesAndNewlines)
        let isSearching = !trimmedQuery.isEmpty
        let selectedTag = vm.selectedTag
        let isTagEmptyHint = !isSearching && (selectedTag?.isSystem == false || selectedTag?.isImportant == true)
        let titleKey: String
        let subtitleKey: String

        if isSearching {
            titleKey = "未找到结果"
            subtitleKey = "请尝试其他关键词"
        } else if isTagEmptyHint {
            titleKey = "该标签还没有记录"
            subtitleKey = "右键历史记录可将其添加到这个标签"
        } else {
            titleKey = "剪贴板为空"
            subtitleKey = "复制内容后将显示在这里"
        }

        return VStack(spacing: Const.space12) {
            Image(systemName: "doc.on.clipboard")
                .symbolRenderingMode(.hierarchical)
                .font(.system(size: 48))
                .foregroundStyle(.tertiary)

            Text(LocalizedStringKey(titleKey))
                .font(.headline)
                .foregroundStyle(.secondary)

            Text(LocalizedStringKey(subtitleKey))
                .font(.subheadline)
                .foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// Security mode is on, but Deck may not read its key.
    var keyAccessView: some View {
        VStack(spacing: Const.space12) {
            Image(systemName: "lock")
                .symbolRenderingMode(.hierarchical)
                .font(.system(size: 48))
                .foregroundStyle(.tertiary)

            Text("无法访问加密密钥")
                .font(.headline)
                .foregroundStyle(.primary)

            Text("若要读取历史记录并保存新复制的内容，请允许 Deck 访问钥匙串。")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            Button("允许访问…") {
                Task { _ = await SecurityService.requestKey() }
            }
            .buttonStyle(SettingsButtonStyle())
        }
        .padding(.horizontal, Const.space12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    var initialLoadingView: some View {
        VStack(spacing: 6) {
            Text(NSLocalizedString("正在载入最近记录", comment: "History loading title"))
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, Const.space12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    
    var verticalBottomOverlay: some View {
        ZStack(alignment: .bottom) {
            verticalBottomToolbarBackground
                .allowsHitTesting(false)

            if pasteQueue.isQueueMode {
                verticalQueueStatusBar
            } else if !vm.markedItemIDs.isEmpty {
                verticalSelectionStatusBar
                    .transition(.opacity)
            } else {
                verticalActionBar
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: verticalBottomOverlayHeight)
        .animation(.easeOut(duration: 0.16), value: vm.markedItemIDs.isEmpty)
    }

    var selectedCountText: String {
        String.localizedStringWithFormat(NSLocalizedString("%lld 项已选", comment: "Queue selected count"), Int64(vm.markedItemIDs.count))
    }

    /// What can be done with the selected items, where the queue shows its state.
    var selectionStatusBar: some View {
        HStack(spacing: Const.space12) {
            Text(selectedCountText)
                .fontWeight(.medium)
                .contentTransition(.numericText(value: Double(vm.markedItemIDs.count)))
                .animation(.snappy(duration: 0.18, extraBounce: 0), value: vm.markedItemIDs.count)
                .offset(x: 8)

            Spacer()

            HStack(spacing: Const.space12) {
                ForEach(selectionHints, id: \.self) { hint in
                    Text(hint)
                }
            }
            .font(.caption)
            .foregroundStyle(.tertiary)
            .offset(x: -8)
        }
        .font(.system(size: 12))
        .foregroundStyle(.secondary)
        .padding(.horizontal, Const.space12)
        .frame(height: Const.horizontalQueueBarHeight)
    }

    var selectionHints: [String] {
        [
            NSLocalizedString("↩ 粘贴", comment: "Hint under the list: Return pastes the selected items"),
            NSLocalizedString("⌘C 复制", comment: "Hint under the list: Command-C copies the selected items"),
            NSLocalizedString("⌥Q 加入队列", comment: "Hint under the list: Option-Q puts the selected items in the queue"),
            NSLocalizedString("⌫ 删除", comment: "Hint under the list: Delete removes the selected items"),
        ]
    }

    var verticalSelectionStatusBar: some View {
        HStack(spacing: Const.space8) {
            Text(selectedCountText)
                .fontWeight(.medium)
                .foregroundStyle(.secondary)
                .padding(.leading, Const.space12)

            Spacer(minLength: 0)

            HStack(spacing: Const.space4) {
                OverlayToolbarTextButton(title: NSLocalizedString("取消", comment: "Cancel")) {
                    clearMarks()
                }
                OverlayToolbarTextButton(title: NSLocalizedString("粘贴", comment: "Paste")) {
                    if let item = vm.markedItems.first { vm.pasteSelection(around: item) }
                }
            }
            .padding(.trailing, Const.space12)
        }
        .font(.system(size: 12))
        .padding(.horizontal, Const.space8)
        .frame(height: bottomBarHeight)
    }

    var verticalBottomToolbarBackground: some View {
        let toolbarTop = verticalBottomToolbarStartLocation

        // Single material pass + matching scrim gradient replaces 3 stacked live blur layers.
        return ZStack {
            Rectangle()
                .fill(.ultraThickMaterial)
                .mask {
                    LinearGradient(
                        stops: [
                            .init(color: .clear, location: 0.0),
                            .init(color: .black.opacity(0.08), location: toolbarTop * 0.65),
                            .init(color: .black.opacity(0.36), location: toolbarTop),
                            .init(color: .black.opacity(0.78), location: min(0.88, toolbarTop + 0.24)),
                            .init(color: .black, location: 1.0)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                }

            Rectangle()
                .fill(Const.panelOverlay.opacity(0.9))
                .mask {
                    LinearGradient(
                        stops: [
                            .init(color: .clear, location: 0.0),
                            .init(color: .clear, location: toolbarTop * 0.72),
                            .init(color: .black.opacity(0.12), location: toolbarTop + 0.04),
                            .init(color: .black.opacity(0.40), location: toolbarTop + 0.16),
                            .init(color: .black.opacity(0.72), location: min(0.9, toolbarTop + 0.3)),
                            .init(color: .black, location: 1.0)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                }
        }
        .frame(maxWidth: .infinity)
        .frame(height: verticalBottomOverlayHeight)
    }

    var verticalQueueStatusBar: some View {
        let isCollecting = pasteQueue.isCollectingCopies
        let modeTitle = isCollecting
            ? NSLocalizedString("粘贴栈", comment: "Paste Stack")
            : NSLocalizedString("队列", comment: "Queue compact HUD header")
        let countSuffix = pasteQueue.entries.isEmpty ? "" : " · \(pasteQueue.entries.count)"

        return HStack(spacing: Const.space8) {
            HStack(spacing: 6) {
                Image(systemName: isCollecting ? "square.stack.3d.up.fill" : "list.number")
                    .font(.system(size: 12, weight: .medium))
                Text(modeTitle + countSuffix)
                    .fontWeight(.medium)
                    .monospacedDigit()
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .foregroundStyle(PasteStackColors.accentInk)
            .padding(.leading, Const.space12)

            Spacer(minLength: 0)

            HStack(spacing: Const.space4) {
                CollectCopiesPillButton(isCollecting: isCollecting, compact: true) {
                    pasteQueue.setCollectingCopies(!isCollecting)
                }

                OverlayToolbarTextButton(title: NSLocalizedString("清空", comment: "Clear")) {
                    pasteQueue.clearQueue(keepCollectingOpen: isCollecting)
                }

                OverlayToolbarTextButton(title: NSLocalizedString("退出", comment: "Exit")) {
                    pasteQueue.toggleQueueMode()
                }
            }
            .padding(.trailing, Const.space12)
        }
        .font(.system(size: 12))
        .padding(.horizontal, Const.space8)
        .frame(height: bottomBarHeight)
    }

    var queueStatusBar: some View {
        let isCollecting = pasteQueue.isCollectingCopies

        return HStack(spacing: Const.space12) {
            HStack(spacing: Const.space8) {
                HStack(spacing: 6) {
                    Image(systemName: isCollecting ? "square.stack.3d.up.fill" : "list.number")
                    Text(isCollecting ? NSLocalizedString("粘贴栈", comment: "Paste Stack") : NSLocalizedString("队列模式", comment: "Queue mode"))
                        .fontWeight(.medium)
                }
                .foregroundStyle(PasteStackColors.accentInk)

                Divider()
                    .frame(height: 14)

                Text(queueBarStatusCountText)
                    .foregroundStyle(.secondary)

                CollectCopiesPillButton(isCollecting: isCollecting, compact: false) {
                    pasteQueue.setCollectingCopies(!isCollecting)
                }
            }
            .offset(x: 8)
            
            Spacer()
            
            HStack(spacing: Const.space12) {
                Text(queueQuickSelectBarHintText)
                    .font(.caption)
                    .foregroundStyle(.tertiary)

                let activePasteShortcut = pasteQueue.activePasteShortcutDisplayString
                if !activePasteShortcut.isEmpty {
                    Text(String(
                        format: NSLocalizedString("%@ 依次粘贴", comment: "Sequential paste hotkey hint"),
                        activePasteShortcut
                    ))
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                }

                Button {
                    pasteQueue.clearQueue(keepCollectingOpen: isCollecting)
                } label: {
                    Text(NSLocalizedString("清空", comment: "Clear"))
                        .font(.caption)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)

                Button {
                    pasteQueue.toggleQueueMode()
                } label: {
                    Text(NSLocalizedString("退出", comment: "Exit"))
                        .font(.caption)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
            }
            .offset(x: -8)
        }
        .font(.system(size: 12))
        .padding(.horizontal, Const.space12)
        .frame(height: Const.horizontalQueueBarHeight)
    }

    private var queueBarStatusCountText: String {
        if pasteQueue.isCollectingCopies {
            if pasteQueue.entries.isEmpty {
                return NSLocalizedString("待命", comment: "Paste Stack ready status")
            }
            return String.localizedStringWithFormat(
                NSLocalizedString("%lld 项", comment: "Stack item count"),
                Int64(pasteQueue.entries.count)
            )
        }
        return queueSelectedCountText
    }

    var verticalActionBar: some View {
        HStack {
            Spacer(minLength: 0)
            PanelActionStripView()
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Const.space12)
        .frame(height: bottomBarHeight)
    }
    
    var scrollContent: some View {
        ScrollViewReader { proxy in
            Group {
                if vm.layoutMode == .vertical {
                    verticalScrollContent()
                } else {
                    horizontalHistory()
                }
            }
            .onChange(of: selectionScrollUpdate, initial: true) { old, update in
                handleSelectionScrollUpdate(from: old, to: update, proxy: proxy)
            }
        }
    }
}

private struct CollectCopiesPillButton: View {
    let isCollecting: Bool
    let compact: Bool
    let action: () -> Void

    @Environment(\.colorSchemeContrast) private var contrast
    @State private var isHovered = false

    private var fillColor: Color {
        if isCollecting {
            return isHovered ? PasteStackColors.rowActiveHoverFill : PasteStackColors.rowActiveFill
        }
        return isHovered ? SettingsColors.controlPressed : SettingsColors.surfaceVariant
    }

    private var foregroundColor: Color {
        if isCollecting {
            return PasteStackColors.accentInk
        }
        return isHovered ? SettingsColors.textPrimary : Color.secondary
    }

    var body: some View {
        Button(action: action) {
            Group {
                if compact {
                    Image(systemName: isCollecting ? "square.stack.3d.up.fill" : "square.stack.3d.up")
                        .font(.system(size: 11, weight: .medium))
                        .frame(width: 26, height: 22)
                } else {
                    HStack(spacing: 4) {
                        Image(systemName: isCollecting ? "checkmark.circle.fill" : "plus.circle")
                            .font(.system(size: 10, weight: .medium))
                        Text(NSLocalizedString("收集复制", comment: "Collect copies toggle pill"))
                            .font(.system(size: 11, weight: .medium))
                            .lineLimit(1)
                            .fixedSize()
                    }
                    .padding(.horizontal, 8)
                    .frame(height: 22)
                }
            }
            .foregroundStyle(foregroundColor)
            .background(Capsule().fill(fillColor))
            .overlay {
                if isCollecting {
                    Capsule()
                        .strokeBorder(PasteStackColors.rowActiveStroke, lineWidth: contrast == .increased ? 1.0 : 0.5)
                } else if contrast == .increased {
                    Capsule()
                        .strokeBorder(PasteStackColors.outerHighContrastStroke, lineWidth: 1.0)
                }
            }
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(NSLocalizedString("自动收集复制的内容", comment: "Collect copies automatically tooltip"))
        .accessibilityLabel(NSLocalizedString("自动收集复制的内容", comment: "Collect copies automatically tooltip"))
        .accessibilityValue(isCollecting ? NSLocalizedString("已开启", comment: "Accessibility state On") : NSLocalizedString("已关闭", comment: "Accessibility state Off"))
    }
}
