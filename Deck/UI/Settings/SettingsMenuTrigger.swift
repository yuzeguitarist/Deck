// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Menus in the settings window: pickers, "···" actions and add menus, and cards of information.
// A menu is drawn inside the view that hosts its button (`settingsMenuHost()`),
// on Liquid Glass where the system has it. It appears and goes away at once,
// is as wide as its longest line and never leaves the host's bounds.

import SwiftUI

/// Turns its label into the button of a settings menu. `label` is told whether the menu is open.
struct SettingsMenuTrigger<Label: View>: View {
    var alignment: SettingsMenuLayout.Alignment = .leading
    /// Moves the menu so its text lines up with the label's text (see `SettingsMenuMetrics.textInset`).
    var offset: CGFloat = 0
    var minimumWidth: CGFloat = 0
    /// The menu is at least as wide as the label.
    var matchesWidth = false
    var searchable: Bool?
    let entries: () -> [SettingsMenuEntry]
    @ViewBuilder let label: (_ isOpen: Bool) -> Label

    @Environment(\.settingsMenuHost) private var host
    @Environment(\.isEnabled) private var isEnabled
    @State private var owner = UUID()
    @State private var frame = CGRect.zero

    var body: some View {
        SettingsMenuTriggerBody(host: host, owner: owner) { isOpen in
            Button {
                open()
            } label: {
                label(isOpen)
            }
            .buttonStyle(.plain)
        }
        .background(SettingsMenuHold(host: host, owner: owner, open: open))
        .onGeometryChange(for: CGRect.self) { proxy in
            proxy.frame(in: .named(SettingsMenuHostState.coordinateSpace))
        } action: { newFrame in
            frame = newFrame
            #if DEBUG
            host?.debugRegister(owner, frame: newFrame) { open() }
            #endif
        }
        .onDisappear {
            if host?.isOpen(owner) == true { host?.dismiss() }
            #if DEBUG
            host?.debugUnregister(owner)
            #endif
        }
    }

    private func open() {
        guard isEnabled else { return }
        guard let host else {
            assertionFailure("Settings menus need settingsMenuHost() on an enclosing view")
            return
        }
        host.toggle(
            owner: owner,
            anchor: frame,
            alignment: alignment,
            offset: offset,
            minimumWidth: max(minimumWidth, matchesWidth ? frame.width : 0),
            searchable: searchable,
            entries: entries()
        )
    }
}

/// Turns its label into a button that opens a card of information, placed and closed like a menu.
struct SettingsCardTrigger<Label: View, Card: View>: View {
    var alignment: SettingsMenuLayout.Alignment = .trailing
    let card: () -> Card
    @ViewBuilder let label: (_ isOpen: Bool) -> Label

    @Environment(\.settingsMenuHost) private var host
    @State private var owner = UUID()
    @State private var frame = CGRect.zero

    var body: some View {
        SettingsMenuTriggerBody(host: host, owner: owner) { isOpen in
            Button {
                open()
            } label: {
                label(isOpen)
            }
            .buttonStyle(.plain)
        }
        .background(SettingsMenuHold(host: host, owner: owner, open: open))
        .onGeometryChange(for: CGRect.self) { proxy in
            proxy.frame(in: .named(SettingsMenuHostState.coordinateSpace))
        } action: { newFrame in
            frame = newFrame
            #if DEBUG
            host?.debugRegister(owner, frame: newFrame) { open() }
            #endif
        }
        .onDisappear {
            if host?.isOpen(owner) == true { host?.dismiss() }
            #if DEBUG
            host?.debugUnregister(owner)
            #endif
        }
    }

    private func open() {
        guard let host else {
            assertionFailure("Settings cards need settingsMenuHost() on an enclosing view")
            return
        }
        host.toggleCard(owner: owner, anchor: frame, alignment: alignment, card: card())
    }
}

/// Opens the menu of a button for a finger that rests on it, and hands the finger on to the menu.
private struct SettingsMenuHold: View {
    let host: SettingsMenuHostState?
    let owner: UUID
    let open: () -> Void

    var body: some View {
        // The open menu may lie over this button.
        TouchHoldArea(rest: SettingsMenuMetrics.holdDuration, accepts: { host?.covers($0) != true }) { phase, finger in
            host?.follow(phase, at: finger.placeOnScreen, from: owner, open: open)
        }
    }
}

private struct SettingsMenuTriggerBody<Content: View>: View {
    let host: SettingsMenuHostState?
    let owner: UUID
    @ViewBuilder let content: (_ isOpen: Bool) -> Content

    var body: some View {
        if let host {
            SettingsMenuObservedTrigger(host: host, owner: owner, content: content)
        } else {
            content(false)
        }
    }
}

private struct SettingsMenuObservedTrigger<Content: View>: View {
    @ObservedObject var host: SettingsMenuHostState
    let owner: UUID
    @ViewBuilder let content: (_ isOpen: Bool) -> Content

    var body: some View {
        content(host.isOpen(owner))
    }
}
