// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI
import Foundation

extension HistoryListView {
    func makePreviewBinding(for id: ClipboardItem.ID?) -> Binding<Bool> {
        Binding(
            get: { isPreviewOpen && showPreviewId == id },
            set: { newValue in
                if newValue {
                    isPreviewOpen = true
                    updatePreviewNow(for: id)
                } else {
                    isPreviewOpen = false
                    cancelPreviewUpdateTask()
                    showPreviewId = nil
                }
            }
        )
    }

    func resetPreviewState() {
        isPreviewOpen = false
        showPreviewId = nil
        cancelPreviewUpdateTask()
        if PreviewWindowController.isInitialized {
            PreviewWindowController.shared.hide()
        }
    }

    func cancelPreviewUpdateTask() {
        interaction.previewUpdateTask?.cancel()
        interaction.previewUpdateTask = nil
        interaction.deferredPreviewSelectionId = nil
    }

    func updatePreviewNow(for id: ClipboardItem.ID?) {
        interaction.deferredPreviewSelectionId = nil
        interaction.lastPreviewCommitTime = Date().timeIntervalSinceReferenceDate
        showPreviewId = id
    }

    func schedulePreviewUpdate(for id: ClipboardItem.ID?, isRepeating: Bool) {
        guard isPreviewOpen else { return }

        let now = Date().timeIntervalSinceReferenceDate
        let elapsedSinceLastCommit = now - interaction.lastPreviewCommitTime

        if !isRepeating, elapsedSinceLastCommit >= previewUpdateInterval {
            cancelPreviewUpdateTask()
            updatePreviewNow(for: id)
            return
        }

        let delay = isRepeating
            ? previewUpdateInterval
            : max(0, previewUpdateInterval - elapsedSinceLastCommit)

        cancelPreviewUpdateTask()
        interaction.deferredPreviewSelectionId = id
        interaction.previewUpdateTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled, isPreviewOpen else { return }
            updatePreviewNow(for: id)
        }
    }
}
