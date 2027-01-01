// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI

struct EditingTagChipView: View {
    let tag: DeckTag
    @State private var vm = DeckViewModel.shared
    @State private var anchorView: NSView?
    @State private var leftClickMonitor: Any?
    @State private var rightClickMonitor: Any?
    @State private var tapMonitor: TouchMonitor?

    var body: some View {
        HStack(spacing: TagChipMetrics.textSpacing) {
            Button {
                vm.cycleEditingTagColor()
            } label: {
                Circle()
                    .fill(vm.editingTagColor)
                    .frame(width: TagChipMetrics.dotSize, height: TagChipMetrics.dotSize)
            }
            .buttonStyle(.plain)

            TagNameField(text: $vm.editingTagName) {
                vm.commitEditingTag()
            }
        }
        .padding(.horizontal, TagChipMetrics.horizontalPadding)
        .padding(.vertical, TagChipMetrics.verticalPadding)
        .background(TagChipAnchorView(anchorView: $anchorView))
        .background { TagEditingCapsule() }
        .onAppear {
            installOutsideClickMonitorsIfNeeded()
        }
        .onChange(of: anchorView) { _, _ in
            installOutsideClickMonitorsIfNeeded()
        }
        .onDisappear {
            uninstallOutsideClickMonitors()
        }
    }

    private func installOutsideClickMonitorsIfNeeded() {
        guard anchorView != nil else { return }

        if leftClickMonitor == nil {
            leftClickMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { event in
                handleOutsideClick(event)
            }
        }

        if rightClickMonitor == nil {
            rightClickMonitor = NSEvent.addLocalMonitorForEvents(matching: .rightMouseDown) { event in
                handleOutsideClick(event)
            }
        }

        if tapMonitor == nil {
            tapMonitor = MainWindowController.existing?.window?.contentView.map { TouchMonitor.taps(on: $0, finishEditing) }
        }
    }

    private func handleOutsideClick(_ event: NSEvent) -> NSEvent? {
        if let window = anchorView?.window, event.window === window { finishEditing(unlessAt: event.locationInWindow) }
        return event
    }

    private func finishEditing(unlessAt place: NSPoint) {
        guard vm.editingTagId == tag.id, let anchorView else { return }
        let safeZone = anchorView.convert(anchorView.bounds, to: nil).insetBy(dx: -4, dy: -4)
        if !safeZone.contains(place) { vm.commitEditingTag() }
    }

    private func uninstallOutsideClickMonitors() {
        if let leftClickMonitor {
            NSEvent.removeMonitor(leftClickMonitor)
            self.leftClickMonitor = nil
        }

        if let rightClickMonitor {
            NSEvent.removeMonitor(rightClickMonitor)
            self.rightClickMonitor = nil
        }

        tapMonitor = nil
    }
}
