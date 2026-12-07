// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

/// A settings page: an optional header over its sections, with uniform margins and width.
/// Scrolls to and highlights the row a settings search jumped to.
struct SettingsPage<Header: View, Content: View>: View {
    @ObservedObject private var navigation = SettingsNavigationState.shared
    @Environment(\.settingsCurrentPageTab) private var pageTab
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var flashAnchor: String?
    @State private var flashTask: Task<Void, Never>?
    private let header: Header
    private let content: Content

    init(@ViewBuilder header: () -> Header, @ViewBuilder content: () -> Content) {
        self.header = header()
        self.content = content()
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: SettingsMetrics.sectionSpacing) {
                    header
                    content
                }
                .environment(\.settingsFlashAnchor, flashAnchor)
                .frame(maxWidth: SettingsMetrics.contentMaxWidth)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, SettingsMetrics.contentHorizontalPadding)
                .padding(.top, 8)
                .padding(.bottom, 32)
            }
            .onAppear {
                consumePendingAnchor(proxy: proxy, delayed: true)
            }
            .onChange(of: navigation.pendingAnchor) { _, _ in
                consumePendingAnchor(proxy: proxy, delayed: false)
            }
            .onDisappear {
                flashTask?.cancel()
            }
        }
    }

    private func consumePendingAnchor(proxy: ScrollViewProxy, delayed: Bool) {
        guard let request = navigation.pendingAnchor,
              request.tab == (pageTab ?? navigation.selectedTab) else { return }
        navigation.pendingAnchor = nil

        flashTask?.cancel()
        flashTask = Task { @MainActor in
            // A page that just appeared waits one frame for layout before scrolling
            if delayed {
                try? await Task.sleep(for: .milliseconds(60))
            }
            guard !Task.isCancelled else { return }
            withAnimation(reduceMotion ? nil : SettingsMotion.reposition) {
                proxy.scrollTo(SettingsSearchAnchor.id(request.anchor), anchor: UnitPoint(x: 0.5, y: 0.3))
            }
            try? await Task.sleep(for: .milliseconds(reduceMotion ? 0 : 280))
            guard !Task.isCancelled else { return }
            flashAnchor = request.anchor
            try? await Task.sleep(for: .milliseconds(1400))
            guard !Task.isCancelled else { return }
            flashAnchor = nil
        }
    }
}

extension SettingsPage where Header == EmptyView {
    init(@ViewBuilder content: () -> Content) {
        self.init(header: { EmptyView() }, content: content)
    }
}

/// Header of a feature page: its icon, name and what it does, centered over the sections.
struct SettingsPageHeader<Icon: View>: View {
    let title: String
    let subtitle: String?
    let icon: Icon

    init(title: String, subtitle: String? = nil, @ViewBuilder icon: () -> Icon) {
        self.title = title
        self.subtitle = subtitle
        self.icon = icon()
    }

    var body: some View {
        VStack(spacing: 0) {
            icon
                .frame(width: SettingsMetrics.headerIconSize, height: SettingsMetrics.headerIconSize)
                .shadow(color: .black.opacity(0.10), radius: 6, y: 3)
            Text(title)
                .font(.system(size: 22, weight: .bold))
                .foregroundStyle(SettingsColors.textPrimary)
                .padding(.top, 14)
            if let subtitle {
                Text(subtitle)
                    .font(.system(size: 13))
                    .foregroundStyle(SettingsColors.textSecondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 5)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 18)
        .padding(.bottom, 6)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

extension SettingsPageHeader where Icon == SettingsTabIcon {
    /// The header of a sidebar page, with its sidebar icon.
    init(tab: SettingsTab, subtitle: String? = nil) {
        self.init(title: tab.displayName, subtitle: subtitle) {
            SettingsTabIcon(tab: tab, size: SettingsMetrics.headerIconSize)
        }
    }
}
