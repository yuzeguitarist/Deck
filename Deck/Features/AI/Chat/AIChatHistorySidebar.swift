// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Conversation history sidebar panel.

import SwiftUI

struct AIChatHistorySidebar: View {
    @ObservedObject var viewModel: AIChatViewModel
    @Environment(\.colorScheme) private var colorScheme
    @FocusState private var isSearchFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)

                TextField("搜索对话", text: $viewModel.sidebarSearchText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .focused($isSearchFocused)
                    .onChange(of: viewModel.sidebarSearchText) {
                        viewModel.scheduleSidebarSearch()
                    }

                if !viewModel.sidebarSearchText.isEmpty {
                    Button {
                        viewModel.sidebarSearchText = ""
                        viewModel.loadConversations(reset: true)
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.primary.opacity(colorScheme == .dark ? 0.1 : 0.05))
            )
            .padding(.horizontal, 10)
            .padding(.top, 10)
            .padding(.bottom, 6)

            Divider()
                .padding(.horizontal, 10)

            // Conversation list — tapping empty space dismisses search focus
            Group {
                if viewModel.conversations.isEmpty {
                    VStack(spacing: 8) {
                        Spacer()
                        if viewModel.isSidebarLoading {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Text("暂无对话")
                                .font(.system(size: 12))
                                .foregroundStyle(.tertiary)
                        }
                        Spacer()
                    }
                } else {
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(viewModel.conversations) { conv in
                                AIChatHistoryRow(
                                    conversation: conv,
                                    isSelected: viewModel.conversation?.id == conv.id,
                                    onSelect: {
                                        isSearchFocused = false
                                        viewModel.selectConversation(conv)
                                    },
                                    onDelete: {
                                        viewModel.deleteConversation(conv)
                                    },
                                    onRename: { newTitle in
                                        viewModel.renameConversation(conv, newTitle: newTitle)
                                    }
                                )
                                .onAppear {
                                    viewModel.loadMoreConversationsIfNeeded(current: conv)
                                }
                            }

                            if viewModel.isSidebarLoading {
                                HStack {
                                    Spacer()
                                    ProgressView()
                                        .controlSize(.small)
                                    Spacer()
                                }
                                .padding(.vertical, 6)
                            }
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 6)
                    }
                }
            }
            .contentShape(Rectangle())
            .onTapGesture {
                isSearchFocused = false
            }
        }
        .frame(width: 240)
        .background(Color.primary.opacity(colorScheme == .dark ? 0.06 : 0.03))
        .overlay(alignment: .trailing) {
            Rectangle()
                .fill(Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.08))
                .frame(width: 0.5)
        }
        .clipShape(
            UnevenRoundedRectangle(
                topLeadingRadius: 0,
                bottomLeadingRadius: 0,
                bottomTrailingRadius: 14,
                topTrailingRadius: 14,
                style: .continuous
            )
        )
        .shadow(
            color: colorScheme == .dark
                ? Color.black.opacity(0.35)
                : Color.black.opacity(0.16),
            radius: 14,
            x: 6,
            y: 0
        )
        .onReceive(NotificationCenter.default.publisher(for: .aiChatDismissSidebarSearch)) { _ in
            dismissSearch()
        }
        .onChange(of: isSearchFocused) { _, focused in
            viewModel.isSidebarSearchFocused = focused
            AIChatSidebarSearchState.shared.isFocused = focused
        }
        .onChange(of: viewModel.isSidebarSearchFocused) { _, focused in
            // Allow external code (e.g. main content tap) to dismiss focus
            if !focused, isSearchFocused {
                isSearchFocused = false
            }
        }
    }

    private func dismissSearch() {
        // Tier 1: If text is present, clear it first
        if !viewModel.sidebarSearchText.isEmpty {
            viewModel.sidebarSearchText = ""
            viewModel.loadConversations(reset: true)
            return
        }
        // Tier 2: Unfocus search
        isSearchFocused = false
    }
}

// MARK: - Single Conversation Row

private struct AIChatHistoryRow: View {
    let conversation: AIConversationSummary
    let isSelected: Bool
    let onSelect: () -> Void
    let onDelete: () -> Void
    let onRename: (String) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovering = false

    var body: some View {
        Button(action: onSelect) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(conversation.title)
                        .font(.system(size: 12, weight: isSelected ? .medium : .regular))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    Text(relativeTimeString(for: conversation.updatedAt))
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                }

                Spacer()
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .contentShape(Rectangle())
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(backgroundColor)
            )
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovering = hovering
        }
        .contextMenu {
            Button {
                let pasteboard = NSPasteboard.general
                pasteboard.clearContents()
                pasteboard.setString(conversation.title, forType: .string)
            } label: {
                Label("复制标题", systemImage: "doc.on.doc")
            }

            Button(role: .destructive) {
                onDelete()
            } label: {
                Label("删除对话", systemImage: "trash")
            }
        }
    }

    private var backgroundColor: Color {
        if isSelected {
            return Color.primary.opacity(colorScheme == .dark ? 0.15 : 0.1)
        }
        if isHovering {
            return Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.05)
        }
        return .clear
    }

    private func relativeTimeString(for date: Date) -> String {
        let interval = Date().timeIntervalSince(date)
        if interval < 60 {
            return "刚刚"
        } else if interval < 3600 {
            return "\(Int(interval / 60)) 分钟前"
        } else if interval < 86400 {
            return "\(Int(interval / 3600)) 小时前"
        } else if interval < 604800 {
            return "\(Int(interval / 86400)) 天前"
        } else {
            return Self.shortDateFormatter.string(from: date)
        }
    }

    private static let shortDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "MM/dd"
        return formatter
    }()
}
