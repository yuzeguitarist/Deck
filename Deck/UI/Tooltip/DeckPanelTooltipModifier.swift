// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI

struct DeckTooltipAnchorView: NSViewRepresentable {
    @Binding var anchorView: NSView?
    /// The control has moved or has another size, also in the middle of an animation.
    var onMove: () -> Void = {}

    final class AnchorView: NSView {
        var onMove: () -> Void = {}

        override func setFrameOrigin(_ origin: NSPoint) {
            super.setFrameOrigin(origin)
            onMove()
        }

        override func setFrameSize(_ size: NSSize) {
            super.setFrameSize(size)
            onMove()
        }
    }

    func makeNSView(context: Context) -> AnchorView {
        let view = AnchorView()
        DispatchQueue.main.async {
            anchorView = view
        }
        return view
    }

    func updateNSView(_ nsView: AnchorView, context: Context) {
        nsView.onMove = onMove
        if anchorView !== nsView {
            DispatchQueue.main.async {
                anchorView = nsView
            }
        }
    }
}

struct DeckPanelTooltipModifier: ViewModifier {
    @AppStorage(PrefKey.keepPanelAboveOtherApps.rawValue, store: DeckUserDefaults.storage) private var keepPanelAboveOtherApps = DeckUserDefaults.keepPanelAboveOtherApps

    let text: String
    let placement: DeckPanelTooltipPlacement

    @State private var anchorView: NSView?
    @State private var isHovering = false
    @State private var isTooltipVisible = false
    @State private var hoverRevealTask: Task<Void, Never>?
    @State private var tooltipOwnerID = UUID()

    func body(content: Content) -> some View {
        let baseContent = content
            .background(DeckTooltipAnchorView(anchorView: $anchorView, onMove: refreshTooltipIfNeeded))
            .onDisappear {
                resetTooltipState()
            }

        if keepPanelAboveOtherApps {
            baseContent
                .onHover { hovering in
                    updateTooltipHoverState(hovering)
                }
                .onChange(of: text) { _, _ in
                    refreshTooltipIfNeeded()
                }
                .onChange(of: anchorView) { _, _ in
                    refreshTooltipIfNeeded()
                }
                .onChange(of: keepPanelAboveOtherApps) { _, newValue in
                    if !newValue {
                        resetTooltipState()
                    }
                }
        } else {
            baseContent.help(text)
        }
    }

    private func updateTooltipHoverState(_ hovering: Bool) {
        isHovering = hovering
        hoverRevealTask?.cancel()
        hoverRevealTask = nil

        guard hovering, !text.isEmpty else {
            isTooltipVisible = false
            DeckPanelTooltipController.hideIfInitialized(ownerID: tooltipOwnerID)
            return
        }

        hoverRevealTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 550_000_000)
            guard !Task.isCancelled else { return }
            isTooltipVisible = true
            showTooltip()
        }
    }

    private func refreshTooltipIfNeeded() {
        guard isTooltipVisible, isHovering else { return }
        showTooltip()
    }

    private func showTooltip() {
        guard keepPanelAboveOtherApps, let anchorView, !text.isEmpty else { return }
        DeckPanelTooltipController.shared.show(
            text: text,
            placement: placement,
            ownerID: tooltipOwnerID,
            relativeTo: anchorView
        )
    }

    private func resetTooltipState() {
        isHovering = false
        hoverRevealTask?.cancel()
        hoverRevealTask = nil
        isTooltipVisible = false
        DeckPanelTooltipController.hideIfInitialized(ownerID: tooltipOwnerID)
    }
}

extension View {
    func deckPanelTooltip(_ text: String, placement: DeckPanelTooltipPlacement = .top) -> some View {
        modifier(DeckPanelTooltipModifier(text: text, placement: placement))
    }
}
