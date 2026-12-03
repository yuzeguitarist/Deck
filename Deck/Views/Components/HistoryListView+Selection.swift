// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI
import Foundation
import AppKit
import Carbon

extension HistoryListView {
    
    func handleVimDKey() -> NSEvent? {
        guard vm.focusArea == .history else { return nil }
        
        let now = Date()
        
        if interaction.lastVimKeyCode == KeyCode.d,
           now.timeIntervalSince(interaction.lastVimKeyTime) < vimDoubleKeyInterval {
            interaction.lastVimKeyCode = 0
            interaction.lastVimKeyTime = .distantPast
            return deleteSelectedItems()
        }
        
        interaction.lastVimKeyCode = KeyCode.d
        interaction.lastVimKeyTime = now
        return nil
    }
    
    func deleteSelectedItems() -> NSEvent? {
        return deleteSelectedItem()
    }

    /// Vim 'y' - Copy item to clipboard and move to top (like yank)
    func copyAndMoveToTop() -> NSEvent? {
        guard let id = selectedId,
              let item = dataStore.items.first(where: { $0.id == id }) else {
            NSSound.beep()
            return nil
        }
        vm.copyItem(item)
        dataStore.moveItemToFirst(item)
        selectedId = item.id
        return nil
    }

    func scrollToItem(id: ClipboardItem.ID?, proxy: ScrollViewProxy) {
        guard let id = id else {
            interaction.lastSelectionWasRepeating = false
            return
        }
        let items = displayItems
        guard let first = items.first?.id,
              let last = items.last?.id,
              items.contains(where: { $0.id == id }) else {
            interaction.lastSelectionWasRepeating = false
            return
        }

        let anchor: UnitPoint
        let performScroll: () -> Void
        if vm.layoutMode == .vertical {
            if id == first {
                anchor = .top
                performScroll = {
                    proxy.scrollTo(verticalTopSpacerID, anchor: .top)
                }
            } else if id == last {
                anchor = UnitPoint(x: 0.5, y: 0.74)
                performScroll = {
                    proxy.scrollTo(id, anchor: anchor)
                }
            } else {
                anchor = .center
                performScroll = {
                    proxy.scrollTo(id, anchor: anchor)
                }
            }
        } else {
            if id == first {
                anchor = .trailing
            } else if id == last {
                anchor = .leading
            } else {
                anchor = .center
            }
            performScroll = {
                proxy.scrollTo(id, anchor: anchor)
            }
        }

        let shouldAnimate = !interaction.lastSelectionWasRepeating
        interaction.lastSelectionWasRepeating = false
        let scrollDelay = interaction.pendingSelectionScrollDelay
        interaction.pendingSelectionScrollDelay = nil

        interaction.scrollTask?.cancel()
        interaction.scrollTask = Task { @MainActor in
            await Task.yield()
            if let scrollDelay {
                try? await Task.sleep(nanoseconds: UInt64(scrollDelay * 1_000_000_000))
            }
            guard !Task.isCancelled, selectedId == id else { return }
            if shouldAnimate {
                withAnimation(.easeOut(duration: 0.2)) {
                    performScroll()
                }
            } else {
                performScroll()
            }
        }
    }

    func handleSelectionChange(to id: ClipboardItem.ID?, proxy: ScrollViewProxy) {
        if interaction.suppressNextSelectionScroll {
            interaction.suppressNextSelectionScroll = false
            interaction.lastSelectionWasRepeating = false
            interaction.pendingSelectionScrollDelay = nil
            interaction.scrollTask?.cancel()
        } else {
            scrollToItem(id: id, proxy: proxy)
        }
        syncPreviewWithSelection(id)
    }

    func requestScrollToSelection() {
        scrollRequestToken += 1
    }

    func syncPreviewWithSelection(_ id: ClipboardItem.ID?) {
        guard isPreviewOpen else { return }
        guard interaction.deferredPreviewSelectionId != id else { return }

        cancelPreviewUpdateTask()

        guard showPreviewId != id else { return }
        updatePreviewNow(for: id)
    }
}
