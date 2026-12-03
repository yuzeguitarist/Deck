// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI
import Foundation
import AppKit
import Carbon

extension HistoryListView {
    @ViewBuilder
    var contentSection: some View {
        if shouldShowInitialLoadingState {
            initialLoadingView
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
            } else {
                verticalActionBar
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: verticalBottomOverlayHeight)
    }

    var verticalBottomToolbarBackground: some View {
        let toolbarTop = verticalBottomToolbarStartLocation

        return ZStack {
            Rectangle()
                .fill(.regularMaterial)
                .mask {
                    LinearGradient(
                        stops: [
                            .init(color: .clear, location: 0.0),
                            .init(color: .black.opacity(0.012), location: toolbarTop * 0.22),
                            .init(color: .black.opacity(0.06), location: toolbarTop * 0.58),
                            .init(color: .black.opacity(0.22), location: toolbarTop),
                            .init(color: .black.opacity(0.58), location: min(0.86, toolbarTop + 0.22)),
                            .init(color: .black.opacity(0.82), location: 1.0)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                }

            Rectangle()
                .fill(.thickMaterial)
                .mask {
                    LinearGradient(
                        stops: [
                            .init(color: .clear, location: 0.0),
                            .init(color: .clear, location: toolbarTop * 0.34),
                            .init(color: .black.opacity(0.05), location: toolbarTop * 0.72),
                            .init(color: .black.opacity(0.22), location: toolbarTop + 0.02),
                            .init(color: .black.opacity(0.64), location: min(0.88, toolbarTop + 0.24)),
                            .init(color: .black.opacity(0.96), location: 1.0)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                }

            Rectangle()
                .fill(.ultraThickMaterial)
                .mask {
                    LinearGradient(
                        stops: [
                            .init(color: .clear, location: 0.0),
                            .init(color: .clear, location: toolbarTop * 0.68),
                            .init(color: .black.opacity(0.06), location: toolbarTop * 0.92),
                            .init(color: .black.opacity(0.22), location: toolbarTop + 0.08),
                            .init(color: .black.opacity(0.62), location: min(0.9, toolbarTop + 0.26)),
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
                            .init(color: .clear, location: toolbarTop * 0.76),
                            .init(color: .black.opacity(0.08), location: toolbarTop + 0.04),
                            .init(color: .black.opacity(0.3), location: toolbarTop + 0.16),
                            .init(color: .black.opacity(0.66), location: min(0.9, toolbarTop + 0.3)),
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
        HStack(spacing: Const.space8) {
            HStack(spacing: 6) {
                Image(systemName: "list.number")
                Text(NSLocalizedString("队列模式", comment: "Queue mode"))
                    .fontWeight(.medium)
            }
            .foregroundStyle(.orange)
            .padding(.leading, Const.space12)

            Spacer(minLength: 0)

            HStack(spacing: Const.space4) {
                OverlayToolbarTextButton(title: NSLocalizedString("清空", comment: "Clear")) {
                    pasteQueue.clearQueue()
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
        HStack(spacing: Const.space12) {
            HStack(spacing: Const.space12) {
                HStack(spacing: 6) {
                    Image(systemName: "list.number")
                    Text(NSLocalizedString("队列模式", comment: "Queue mode"))
                        .fontWeight(.medium)
                }
                .foregroundStyle(.orange)

                Divider()
                    .frame(height: 14)

                Text(queueSelectedCountText)
                    .foregroundStyle(.secondary)
            }
            .offset(x: 8)
            
            Spacer()
            
            HStack(spacing: Const.space12) {
                Text(queueQuickSelectBarHintText)
                    .font(.caption)
                    .foregroundStyle(.tertiary)

                let queuePasteShortcut = DeckUserDefaults.queuePasteShortcut
                if !queuePasteShortcut.isEmpty {
                    Text(String(
                        format: NSLocalizedString("%@ 依次粘贴", comment: "Sequential paste hotkey hint"),
                        queuePasteShortcut.displayString
                    ))
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                }

                Button {
                    pasteQueue.clearQueue()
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
            if vm.layoutMode == .vertical {
                verticalScrollContent(proxy: proxy)
            } else {
                horizontalScrollContent(proxy: proxy)
            }
        }
        .onChange(of: showPreviewId) { _, newId in
            if let id = newId,
               let item = dataStore.items.first(where: { $0.id == id }) {
                PreviewWindowController.shared.show(
                    item: item,
                    relativeTo: MainWindowController.shared.window
                )
            } else {
                PreviewWindowController.shared.hide()
            }
        }
    }
}
