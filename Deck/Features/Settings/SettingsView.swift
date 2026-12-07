// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Settings window skeleton: NavigationSplitView (Liquid Glass sidebar on macOS 26+),
// pinned sidebar search, gray selection state, forward/back navigation and page routing.

import AppKit
import SwiftUI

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

#Preview {
    SettingsView()
        .environmentObject(SettingsNavigationState.shared)
        .frame(width: 780, height: 560)
}
