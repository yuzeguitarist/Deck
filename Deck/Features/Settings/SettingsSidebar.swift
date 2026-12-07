// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

// MARK: - Sidebar

struct SettingsSidebar: View {
    @EnvironmentObject private var navigation: SettingsNavigationState

    var body: some View {
        ZStack {
            if navigation.isSearching {
                SettingsSearchResultsList()
                    .transition(.opacity.animation(SettingsMotion.select))
            } else {
                SettingsTabList()
                    .transition(.opacity.animation(SettingsMotion.select))
            }
        }
    }
}

private struct SettingsTabList: View {
    @EnvironmentObject private var navigation: SettingsNavigationState

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: SettingsMetrics.sidebarRowSpacing) {
                ForEach(Array(SettingsTab.Group.allCases.enumerated()), id: \.element) { index, group in
                    if index > 0 {
                        Color.clear.frame(height: SettingsMetrics.sidebarGroupGap)
                    }
                    ForEach(SettingsTab.tabs(in: group)) { tab in
                        SettingsSidebarRow(isSelected: navigation.selectedTab == tab) {
                            navigation.open(tab)
                        } label: {
                            SettingsTabIcon(tab: tab, size: SettingsMetrics.sidebarIconSize)
                            Text(tab.displayName)
                                .font(.system(size: 13))
                                .foregroundStyle(SettingsColors.textPrimary)
                                .lineLimit(1)
                        }
                        .accessibilityAddTraits(navigation.selectedTab == tab ? .isSelected : [])
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.top, 4)
            .padding(.bottom, 12)
            .modifier(LegacySidebarContentBlur())
        }
        .scrollIndicators(.never)
    }
}

/// Sidebar row: neutral gray selection and light gray hover; does not use the system accent color.
private struct SettingsSidebarRow<Label: View>: View {
    let isSelected: Bool
    let action: () -> Void
    @ViewBuilder let label: () -> Label
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                label()
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 7)
            .frame(height: SettingsMetrics.sidebarRowHeight)
            .background {
                RoundedRectangle(cornerRadius: SettingsMetrics.sidebarRowRadius, style: .continuous)
                    .fill(isSelected ? SettingsColors.sidebarSelected : (isHovered ? SettingsColors.sidebarHover : .clear))
            }
            .contentShape(RoundedRectangle(cornerRadius: SettingsMetrics.sidebarRowRadius, style: .continuous))
        }
        .buttonStyle(SettingsSidebarButtonStyle())
        .onHover { isHovered = $0 }
    }
}

/// Sidebar shows only selected and hover states; text, icon and background brightness stay constant while the mouse is pressed.
private struct SettingsSidebarButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
    }
}

// MARK: - Search Results

private struct SettingsSearchResultsList: View {
    @EnvironmentObject private var navigation: SettingsNavigationState

    var body: some View {
        let items = navigation.flattenedSearchItems
        Group {
            if items.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 22, weight: .regular))
                        .foregroundStyle(SettingsColors.textTertiary)
                    Text(NSLocalizedString("没有找到相关设置", comment: "Settings search: no results"))
                        .font(.system(size: 12))
                        .foregroundStyle(SettingsColors.textSecondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.bottom, 60)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: SettingsMetrics.sidebarRowSpacing) {
                            ForEach(Array(navigation.searchResults.enumerated()), id: \.element.id) { groupIndex, group in
                                if groupIndex > 0 {
                                    Color.clear.frame(height: 8)
                                }
                                resultRow(.page(group.tab), items: items)
                                ForEach(group.entries) { entry in
                                    resultRow(.entry(entry), items: items)
                                }
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.top, 4)
                        .padding(.bottom, 12)
                        .modifier(LegacySidebarContentBlur())
                    }
                    .scrollIndicators(.never)
                    .onChange(of: navigation.highlightedResultIndex) { _, index in
                        guard items.indices.contains(index) else { return }
                        proxy.scrollTo(items[index], anchor: nil)
                    }
                }
            }
        }
    }

    private func resultRow(_ item: SettingsSearchItem, items: [SettingsSearchItem]) -> some View {
        let isHighlighted = items.indices.contains(navigation.highlightedResultIndex)
            && items[navigation.highlightedResultIndex] == item
        return SettingsSidebarRow(isSelected: isHighlighted) {
            navigation.activate(item)
        } label: {
            switch item {
            case .page(let tab):
                SettingsTabIcon(tab: tab, size: SettingsMetrics.sidebarIconSize)
                Text(highlighted(tab.displayName, size: 13))
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(SettingsColors.textPrimary)
                    .lineLimit(1)
            case .entry(let entry):
                Color.clear.frame(width: SettingsMetrics.sidebarIconSize, height: 1)
                Text(highlighted(entry.title, size: 12.5))
                    .font(.system(size: 12.5))
                    .foregroundStyle(SettingsColors.textPrimary)
                    .lineLimit(1)
            }
        }
        .id(item)
    }

    private func highlighted(_ text: String, size: CGFloat) -> AttributedString {
        var attributed = AttributedString(text)
        if let range = SettingsSearchIndex.highlightRange(in: text, query: navigation.searchQuery),
           let attributedRange = Range(range, in: attributed) {
            attributed[attributedRange].font = .system(size: size, weight: .bold)
        }
        return attributed
    }
}
