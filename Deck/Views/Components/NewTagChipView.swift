// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Combine
import SwiftUI

struct NewTagChipView: View {
    let scrollEdges: TagScrollEdges
    @State private var vm = DeckViewModel.shared
    @FocusState private var isFocused: Bool
    @State private var anchorView: NSView?
    @State private var leftClickMonitor: Any?
    @State private var rightClickMonitor: Any?
    
    var body: some View {
        HStack(spacing: TagChipMetrics.textSpacing) {
            Button {
                vm.newTagColorIndex = (vm.newTagColorIndex + 1) % DeckTag.colorPalette.count
                if vm.newTagColorIndex == 0 { vm.newTagColorIndex = 1 }
            } label: {
                Circle()
                    .fill(vm.newTagColor)
                    .frame(width: TagChipMetrics.dotSize, height: TagChipMetrics.dotSize)
            }
            .buttonStyle(.plain)
            
            TextField("标签名", text: $vm.newTagName)
                .textFieldStyle(.plain)
                .font(.system(size: 12, weight: .medium))
                .fixedSize(horizontal: true, vertical: false)
                .frame(minWidth: TagChipMetrics.minTextWidth, alignment: .leading)
                .focused($isFocused)
                .onSubmit {
                    vm.commitNewTag()
                }
        }
        .padding(.horizontal, TagChipMetrics.horizontalPadding)
        .padding(.vertical, TagChipMetrics.verticalPadding)
        .background(TagChipAnchorView(anchorView: $anchorView))
        .background {
            Capsule()
                .fill(Const.adaptiveGray(0.15, darkOpacity: 0.2))
                .overlay(
                    Capsule()
                        .strokeBorder(Color.blue.opacity(0.5), lineWidth: 1)
                )
                .modifier(TagScrollEdgeLabelBlur(edges: scrollEdges))
        }
        .onAppear {
            installOutsideClickMonitorsIfNeeded()
            // A short delay ensures focus is set after the search field blurs; default to selecting all of the "New Tag" text
            DispatchQueue.main.async {
                isFocused = true
                // Select all: get the field editor via the firstResponder chain and selectAll
                DispatchQueue.main.async {
                    if let window = NSApp.keyWindow,
                       let editor = window.firstResponder as? NSTextView {
                        editor.selectAll(nil)
                    }
                }
            }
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
    }

    private func handleOutsideClick(_ event: NSEvent) -> NSEvent? {
        guard vm.isCreatingTag,
              let anchorView,
              let window = anchorView.window,
              event.window === window else {
            return event
        }

        let safeZone = anchorView.convert(anchorView.bounds, to: nil).insetBy(dx: -4, dy: -4)
        if !safeZone.contains(event.locationInWindow) {
            vm.commitNewTag()
        }
        return event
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
    }
}
