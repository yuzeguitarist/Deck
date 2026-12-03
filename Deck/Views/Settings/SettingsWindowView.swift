// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Settings window skeleton: NavigationSplitView (Liquid Glass sidebar on macOS 26+),
// pinned sidebar search, gray selection state, forward/back navigation and page routing.

import AppKit
import Combine
import SwiftUI

// MARK: - Settings Tab

enum SettingsTab: String, CaseIterable, Identifiable {
    // General
    case general
    case keyboard
    case privacy
    case storage
    case about
    // Features
    case aiAssistant
    case smartRules
    case templateLibrary
    case cursorAssistant
    case contextAware
    case scriptPlugins
    case cliBridge
    case orbit
    // Connections
    case lanSharing
    case iosSync

    var id: String { rawValue }

    enum Group: CaseIterable {
        case basics
        case features
        case connections
    }

    var group: Group {
        switch self {
        case .general, .keyboard, .privacy, .storage, .about:
            return .basics
        case .aiAssistant, .smartRules, .templateLibrary, .cursorAssistant, .contextAware, .scriptPlugins, .cliBridge, .orbit:
            return .features
        case .lanSharing, .iosSync:
            return .connections
        }
    }

    static func tabs(in group: Group) -> [SettingsTab] {
        allCases.filter { $0.group == group }
    }

    var displayName: String {
        switch self {
        case .general: return NSLocalizedString("通用", comment: "Settings tab: General")
        case .keyboard: return NSLocalizedString("快捷键", comment: "Settings tab: Keyboard")
        case .privacy: return NSLocalizedString("隐私与安全", comment: "Settings tab: Privacy & Security")
        case .storage: return NSLocalizedString("存储", comment: "Settings tab: Storage")
        case .about: return NSLocalizedString("关于", comment: "Settings tab: About")
        case .aiAssistant: return NSLocalizedString("AI 助手", comment: "Settings tab: AI Assistant")
        case .smartRules: return NSLocalizedString("智能规则", comment: "Settings tab: Smart Rules")
        case .templateLibrary: return NSLocalizedString("模版库", comment: "Settings tab: Template Library")
        case .cursorAssistant: return NSLocalizedString("光标助手", comment: "Settings tab: Cursor Assistant")
        case .contextAware: return NSLocalizedString("上下文感知", comment: "Settings tab: Context Aware")
        case .scriptPlugins: return NSLocalizedString("脚本插件", comment: "Settings tab: Script Plugins")
        case .cliBridge: return NSLocalizedString("Deck CLI", comment: "Settings tab: Deck CLI")
        case .orbit: return NSLocalizedString("Orbit", comment: "Settings tab: Orbit")
        case .lanSharing: return NSLocalizedString("局域网", comment: "Settings tab: LAN Sharing")
        case .iosSync: return NSLocalizedString("iOS 同步", comment: "Settings tab: iOS Sync")
        }
    }

    var icon: String {
        switch self {
        case .general: return "gearshape.fill"
        case .keyboard: return "command"
        case .privacy: return "hand.raised.fill"
        case .storage: return "internaldrive.fill"
        case .about: return "info"
        case .aiAssistant: return "sparkles"
        case .smartRules: return "wand.and.stars"
        case .templateLibrary: return "square.on.square.fill"
        case .cursorAssistant: return "cursorarrow.rays"
        case .contextAware: return "square.stack.3d.up.fill"
        case .scriptPlugins: return "curlybraces"
        case .cliBridge: return "terminal.fill"
        case .orbit: return "circle.dashed"
        case .lanSharing: return "wifi"
        case .iosSync: return "iphone"
        }
    }

    /// Sidebar icon tile: neutral gray/white for General, colored gradient for Features/Connections (Raycast style).
    var tile: SettingsTabTile {
        switch self {
        case .general, .keyboard, .privacy, .storage:
            return .neutral
        case .about:
            return .appIcon
        case .aiAssistant: return .gradient(top: "FF7A6B", bottom: "E8384F")
        case .smartRules: return .gradient(top: "B98BFF", bottom: "8B4CF0")
        case .templateLibrary: return .gradient(top: "FFB84D", bottom: "FF8A00")
        case .cursorAssistant: return .gradient(top: "FF80BF", bottom: "E8489A")
        case .contextAware: return .gradient(top: "8A93FF", bottom: "5A5FE6")
        case .scriptPlugins: return .gradient(top: "FFD45C", bottom: "F2A900")
        case .cliBridge: return .gradient(top: "62626A", bottom: "2E2E33")
        case .orbit: return .gradient(top: "5ED8EE", bottom: "14A3C7")
        case .lanSharing: return .gradient(top: "56B8FF", bottom: "0A7AF0")
        case .iosSync: return .gradient(top: "5EDB7E", bottom: "26B04A")
        }
    }
}

enum SettingsTabTile {
    case neutral
    case appIcon
    case gradient(top: String, bottom: String)
}

// MARK: - Navigation State

struct SettingsAnchorRequest: Equatable {
    let tab: SettingsTab
    let anchor: String
    let token = UUID()
}

enum SettingsSearchItem: Hashable {
    case page(SettingsTab)
    case entry(SettingsSearchEntry)

    var tab: SettingsTab {
        switch self {
        case .page(let tab): return tab
        case .entry(let entry): return entry.tab
        }
    }
}

final class SettingsNavigationState: ObservableObject {
    static let shared = SettingsNavigationState()

    @Published var selectedTab: SettingsTab = .general {
        didSet {
            guard oldValue != selectedTab, !isTraversingHistory else { return }
            backStack.append(oldValue)
            forwardStack.removeAll()
            updateHistoryFlags()
        }
    }

    /// Anchor waiting to be consumed by the target page after a search jump
    @Published var pendingAnchor: SettingsAnchorRequest?

    @Published var searchQuery = "" {
        didSet {
            guard oldValue != searchQuery else { return }
            searchResults = SettingsSearchIndex.search(searchQuery)
            highlightedResultIndex = 0
        }
    }

    @Published private(set) var searchResults: [SettingsSearchGroup] = []
    /// Incrementing requests the search field to resign focus
    @Published private(set) var searchBlurRequest = 0
    @Published var highlightedResultIndex = 0
    @Published private(set) var canGoBack = false
    @Published private(set) var canGoForward = false

    private var backStack: [SettingsTab] = []
    private var forwardStack: [SettingsTab] = []
    private var isTraversingHistory = false

    var isSearching: Bool {
        !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var flattenedSearchItems: [SettingsSearchItem] {
        searchResults.flatMap { group in
            [SettingsSearchItem.page(group.tab)] + group.entries.map { .entry($0) }
        }
    }

    func requestSearchBlur() {
        searchBlurRequest += 1
    }

    /// Config changes may alter visible search results even when the query is unchanged.
    func refreshSearchResults() {
        searchResults = SettingsSearchIndex.search(searchQuery)
        highlightedResultIndex = min(max(highlightedResultIndex, 0), max(flattenedSearchItems.count - 1, 0))
    }

    func open(_ tab: SettingsTab, anchor: String? = nil) {
        selectedTab = tab
        pendingAnchor = anchor.map { SettingsAnchorRequest(tab: tab, anchor: $0) }
    }

    func activate(_ item: SettingsSearchItem) {
        if let index = flattenedSearchItems.firstIndex(of: item) {
            highlightedResultIndex = index
        }
        switch item {
        case .page(let tab):
            open(tab)
        case .entry(let entry):
            open(entry.tab, anchor: entry.title)
        }
    }

    func moveSearchHighlight(by offset: Int) {
        let count = flattenedSearchItems.count
        guard count > 0 else { return }
        highlightedResultIndex = min(max(highlightedResultIndex + offset, 0), count - 1)
    }

    func activateHighlightedResult() {
        let items = flattenedSearchItems
        guard items.indices.contains(highlightedResultIndex) else { return }
        activate(items[highlightedResultIndex])
    }

    func goBack() {
        guard let target = backStack.popLast() else { return }
        forwardStack.append(selectedTab)
        traverse(to: target)
    }

    func goForward() {
        guard let target = forwardStack.popLast() else { return }
        backStack.append(selectedTab)
        traverse(to: target)
    }

    func cycleTab(forward: Bool) {
        let tabs = SettingsTab.allCases
        guard let index = tabs.firstIndex(of: selectedTab) else { return }
        let step = forward ? 1 : -1
        open(tabs[(index + step + tabs.count) % tabs.count])
    }

    private func traverse(to tab: SettingsTab) {
        isTraversingHistory = true
        selectedTab = tab
        isTraversingHistory = false
        updateHistoryFlags()
    }

    private func updateHistoryFlags() {
        canGoBack = !backStack.isEmpty
        canGoForward = !forwardStack.isEmpty
    }
}

private struct SettingsCurrentPageTabKey: EnvironmentKey {
    static let defaultValue: SettingsTab? = nil
}

extension EnvironmentValues {
    /// Tab that owns the current page, so a page only consumes its own search anchors
    var settingsCurrentPageTab: SettingsTab? {
        get { self[SettingsCurrentPageTabKey.self] }
        set { self[SettingsCurrentPageTabKey.self] = newValue }
    }
}

// MARK: - Settings View

struct SettingsView: View {
    @EnvironmentObject private var navigation: SettingsNavigationState

    var body: some View {
        NavigationSplitView(columnVisibility: .constant(.all)) {
            LegacySettingsSidebar()
                .toolbar(removing: .sidebarToggle)
                .navigationSplitViewColumnWidth(
                    min: SettingsMetrics.sidebarWidth,
                    ideal: SettingsMetrics.sidebarWidth,
                    max: SettingsMetrics.sidebarWidth
                )
        } detail: {
            SettingsDetailView()
                .toolbar {
                    ToolbarItemGroup(placement: .navigation) {
                        Button {
                            navigation.goBack()
                        } label: {
                            Image(systemName: "chevron.left")
                        }
                        .disabled(!navigation.canGoBack)
                        .keyboardShortcut("[", modifiers: .command)
                        .help(NSLocalizedString("返回", comment: "Settings: navigate back"))

                        Button {
                            navigation.goForward()
                        } label: {
                            Image(systemName: "chevron.right")
                        }
                        .disabled(!navigation.canGoForward)
                        .keyboardShortcut("]", modifiers: .command)
                        .help(NSLocalizedString("前进", comment: "Settings: navigate forward"))
                    }
                }
        }
        .scrollIndicators(.never)
        .settingsHidingToolbarTitle()
        .onAppear {
            installKeyboardHandler()
        }
        .onDisappear {
            removeKeyboardHandler()
        }
    }

    private func installKeyboardHandler() {
        EventDispatcher.shared.registerHandler(
            matching: .keyDown,
            key: "settingsTabNavigation",
            priority: 120
        ) { event in
            return handleKeyEvent(event)
        }
    }

    private func removeKeyboardHandler() {
        EventDispatcher.shared.unregisterHandler("settingsTabNavigation")
    }

    private func handleKeyEvent(_ event: NSEvent) -> NSEvent? {
        guard let window = SettingsWindowController.shared.window,
              event.window === window else {
            return event
        }

        let modifiers = event.modifierFlags.intersection([.command, .control, .option])
        if event.keyCode == KeyCode.tab, modifiers.isEmpty {
            navigation.cycleTab(forward: !event.modifierFlags.contains(.shift))
            return nil
        }

        let editor = window.firstResponder as? NSTextView
        let isEditingSearch = editor.map { $0.delegate is NSSearchField } ?? false

        // While the search field is focused: up/down moves through results, return opens
        if isEditingSearch, navigation.isSearching, modifiers.isEmpty {
            switch event.keyCode {
            case KeyCode.downArrow:
                navigation.moveSearchHighlight(by: 1)
                return nil
            case KeyCode.upArrow:
                navigation.moveSearchHighlight(by: -1)
                return nil
            case KeyCode.return, KeyCode.keypadEnter:
                navigation.activateHighlightedResult()
                return nil
            default:
                break
            }
        }

        return event
    }
}

private extension View {
    /// Title is hidden by the window; on macOS 15+ the toolbar title item is also removed to avoid a placeholder.
    @ViewBuilder
    func settingsHidingToolbarTitle() -> some View {
        if #available(macOS 15.0, *) {
            toolbar(removing: .title)
        } else {
            self
        }
    }
}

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
            VStack(alignment: .leading, spacing: 1) {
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

/// Sidebar row: neutral gray selection and light gray hover (Raycast style); does not use the system accent color.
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
            .frame(minHeight: SettingsMetrics.sidebarRowHeight)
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

/// Sidebar icon: rounded-square tile + SF Symbol.
struct SettingsTabIcon: View {
    let tab: SettingsTab
    let size: CGFloat

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
        switch tab.tile {
        case .appIcon:
            AppIconView(size: size + 2)
                .frame(width: size, height: size)
        case .neutral:
            shape
                .fill(LinearGradient(
                    colors: [Color(light: "FFFFFF", dark: "6A6A70"), Color(light: "E6E6E9", dark: "48484D")],
                    startPoint: .top,
                    endPoint: .bottom
                ))
                .overlay {
                    shape.strokeBorder(Color(lightOpacity: 0.10, darkOpacity: 0.10), lineWidth: 0.5)
                }
                .overlay {
                    Image(systemName: tab.icon)
                        .font(.system(size: size * 0.52, weight: .semibold))
                        .foregroundStyle(Color(light: "48484D", dark: "F2F2F7"))
                }
                .frame(width: size, height: size)
        case .gradient(let top, let bottom):
            shape
                .fill(LinearGradient(colors: [Color(hex: top), Color(hex: bottom)], startPoint: .top, endPoint: .bottom))
                .overlay {
                    shape.strokeBorder(Color.black.opacity(0.08), lineWidth: 0.5)
                }
                .overlay {
                    Image(systemName: tab.icon)
                        .font(.system(size: size * 0.52, weight: .semibold))
                        .foregroundStyle(.white)
                }
                .frame(width: size, height: size)
        }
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
                        VStack(alignment: .leading, spacing: 1) {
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

// MARK: - Detail

struct SettingsDetailView: View {
    @EnvironmentObject private var navigation: SettingsNavigationState

    var body: some View {
        ZStack {
            SettingsPageRouter(tab: navigation.selectedTab)
                .environment(\.settingsCurrentPageTab, navigation.selectedTab)
                .id(navigation.selectedTab)
                .transition(.identity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct SettingsPageRouter: View {
    let tab: SettingsTab

    var body: some View {
        switch tab {
        case .general:
            GeneralSettingsView()
        case .keyboard:
            KeyboardSettingsView()
        case .privacy:
            SettingsScrollPage {
                PrivacySettingsView()
                SecuritySettingsView()
            }
        case .storage:
            SettingsScrollPage {
                StorageSettingsView()
                StatisticsView()
            }
        case .about:
            AboutSettingsView()
        case .aiAssistant:
            AISettingsView()
        case .smartRules:
            SmartRulesView()
        case .templateLibrary:
            TemplateLibrarySettingsView()
        case .cursorAssistant:
            CursorAssistantSettingsView()
        case .contextAware:
            ContextAwareSettingsView()
        case .scriptPlugins:
            ScriptPluginsSettingsView()
        case .cliBridge:
            CLIBridgeSettingsView()
        case .orbit:
            OrbitSettingsView()
        case .lanSharing:
            LANSharingSettingsView()
        case .iosSync:
            IOSSyncSettingsView()
        }
    }
}
