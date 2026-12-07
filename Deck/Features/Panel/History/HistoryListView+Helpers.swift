// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI
import Foundation
import AppKit
import Carbon

extension HistoryListView {

    func hasSameItemOrder(_ lhs: [ClipboardItem], _ rhs: [ClipboardItem]) -> Bool {
        guard lhs.count == rhs.count else { return false }
        for idx in lhs.indices where lhs[idx].id != rhs[idx].id {
            return false
        }
        return true
    }
    
    func refreshDisplayItems(
        usePreAppContext: Bool = false,
        snapshotOverride: ContextAwareService.RankingSnapshot? = nil,
        allowSelectionRepair: Bool = true
    ) {
        let trimmedQuery = vm.query.trimmingCharacters(in: .whitespacesAndNewlines)
        let shouldLogSearch = log.isEnabled(.debug) && dataStore.lastChangeType == .search && !trimmedQuery.isEmpty
        if shouldLogSearch {
            let preview = dataStore.items.prefix(10).compactMap { $0.id }.map(String.init).joined(separator: ", ")
            if !preview.isEmpty {
                log.debug("UI input items (top10 ids): [\(preview)]")
            }
        }

        guard DeckUserDefaults.contextAwareEnabled else {
            // No reordering needed. Keep `orderedItems` empty to avoid sharing storage with
            // `dataStore.items` (prevents COW full-array copies during pagination appends).
            orderedItems = []
            contextSnapshot = nil
            if shouldLogSearch {
                let preview = dataStore.items.prefix(10).compactMap { $0.id }.map(String.init).joined(separator: ", ")
                if !preview.isEmpty {
                    log.debug("UI display items (top10 ids): [\(preview)]")
                }
            }
            return
        }

        if !trimmedQuery.isEmpty {
            // Searching: use DB order directly; avoid mirroring `dataStore.items`.
            orderedItems = []
            contextSnapshot = nil
            if shouldLogSearch {
                let preview = dataStore.items.prefix(10).compactMap { $0.id }.map(String.init).joined(separator: ", ")
                if !preview.isEmpty {
                    log.debug("UI display items (top10 ids): [\(preview)]")
                }
            }
            return
        }
        
        if pasteQueue.isQueueMode {
            // In queue mode context reordering is disabled to keep chronological order
            // Avoid mirroring `dataStore.items` to prevent COW full-array copies.
            orderedItems = []
            contextSnapshot = nil
            if shouldLogSearch {
                let preview = dataStore.items.prefix(10).compactMap { $0.id }.map(String.init).joined(separator: ", ")
                if !preview.isEmpty {
                    log.debug("UI display items (top10 ids): [\(preview)]")
                }
            }
            return
        }
        
        let previousCachedTypes = contextSnapshot?.preferredTypes.joined(separator: ",") ?? "nil"
        let snapshot: ContextAwareService.RankingSnapshot?
        if let snapshotOverride {
            snapshot = snapshotOverride
        } else if usePreAppContext,
                  let preApp = MainWindowController.shared.preApp,
                  preApp.bundleIdentifier != Bundle.main.bundleIdentifier {
            snapshot = ContextAwareService.shared.primedSnapshot(for: preApp)
                ?? ContextAwareService.shared.makeRankingSnapshot(for: preApp)
        } else if let cached = contextSnapshot {
            snapshot = cached
        } else {
            snapshot = ContextAwareService.shared.makeRankingSnapshot()
        }
        contextSnapshot = snapshot
        let contextTypes = snapshot?.preferredTypes

        if log.isEnabled(.debug) {
            let preAppBundle = MainWindowController.shared.preApp?.bundleIdentifier ?? "nil"
            let frontmostBundle = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "nil"
            let cachedTypes = previousCachedTypes
            let contextTypesText = contextTypes?.joined(separator: ",") ?? "nil"
            let topTypes = dataStore.items.prefix(9).map { $0.itemType.rawValue }.joined(separator: ",")
            log.debug("ContextAware refresh: preApp=\(preAppBundle) frontmost=\(frontmostBundle) cachedTypes=\(cachedTypes) contextTypes=\(contextTypesText) top9Types=\(topTypes)")
            #if DEBUG
            NSLog("ContextAware refresh: preApp=\(preAppBundle) frontmost=\(frontmostBundle) cachedTypes=\(cachedTypes) contextTypes=\(contextTypesText) top9Types=\(topTypes)")
            #endif
        }

        guard let snapshot else {
            // No mapping for current context: keep DB order.
            // IMPORTANT: Do not mirror dataStore.items here; it would share storage and trigger
            // expensive full-buffer Copy-on-Write when pagination appends new items.
            orderedItems = []

            if allowSelectionRepair,
               let current = selectedId,
               !dataStore.items.contains(where: { $0.id == current }) {
                selectedId = dataStore.items.first?.id
            }
            return
        }
        
        let reordered = ContextAwareService.shared.reorderItems(
            dataStore.items,
            snapshot: snapshot
        )
        
        if !hasSameItemOrder(orderedItems, reordered) {
            orderedItems = reordered
        }
        if log.isEnabled(.debug) {
            let topReordered = orderedItems.prefix(9).map { $0.itemType.rawValue }.joined(separator: ",")
            log.debug("ContextAware reordered top9 types: \(topReordered)")
            #if DEBUG
            NSLog("ContextAware reordered top9 types: \(topReordered)")
            #endif
        }
        if shouldLogSearch {
            let preview = orderedItems.prefix(10).compactMap { $0.id }.map(String.init).joined(separator: ", ")
            if !preview.isEmpty {
                log.debug("UI display items (top10 ids): [\(preview)]")
            }
        }
        
        if allowSelectionRepair,
           let current = selectedId,
           !reordered.contains(where: { $0.id == current }) {
            selectedId = reordered.first?.id
        }

    }

    func observeFrontmostAppChanges() {
        guard workspaceObserver == nil else { return }
        let deckBundleIdentifier = Bundle.main.bundleIdentifier

        workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { notification in
            guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else {
                return
            }
            let appBundleIdentifier = app.bundleIdentifier
            if appBundleIdentifier == deckBundleIdentifier {
                return
            }
            MainActor.assumeIsolated {
                guard dataStore.isPanelVisibleOrPresenting, DeckUserDefaults.contextAwareEnabled else { return }
                let snapshot = ContextAwareService.shared.makeRankingSnapshot(for: app)
                refreshDisplayItems(snapshotOverride: snapshot)
                resetInitialSelection(force: true)
            }
        }
    }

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

    func handleTap(on item: ClipboardItem) {
        allowPagingForCurrentPublication()
        if vm.focusArea != .history {
            vm.focusArea = .history
        }

        let now = ProcessInfo.processInfo.systemUptime
        let isDoubleTap = interaction.lastTapId == item.id &&
            now - interaction.lastTapTime <= doubleTapInterval

        if isDoubleTap {
            interaction.scrollTask?.cancel()
            interaction.pendingSelectionScrollDelay = nil
            vm.pasteItem(item)
            interaction.lastTapId = nil
            interaction.lastTapTime = 0
            return
        }

        interaction.pendingSelectionScrollDelay = doubleTapInterval
        
        if selectedId != item.id {
            selectedId = item.id
        } else {
            requestScrollToSelection()
        }

        if isPreviewOpen, selectedId == item.id {
            updatePreviewNow(for: item.id)
        }

        interaction.lastTapId = item.id
        interaction.lastTapTime = now
    }
    
    func shouldLoadMore(at index: Int) -> Bool {
        guard dataStore.hasMoreData, dataStore.items.indices.contains(index) else { return false }
        let triggerIndex = dataStore.items.count - 5
        return index >= triggerIndex
    }
    
    func resetInitialSelection(force: Bool = false) {
        if !force, selectedId != nil {
            return
        }

        if let firstId = displayItems.first?.id {
            if selectedId != firstId {
                selectedId = firstId
            } else if force {
                requestScrollToSelection()
            }
            return
        }

        if force {
            selectedId = nil
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            guard let firstId = displayItems.first?.id else { return }
            if force || selectedId == nil {
                if selectedId != firstId {
                    selectedId = firstId
                } else if force {
                    requestScrollToSelection()
                }
            }
        }
    }

    func resetPreviewState() {
        isPreviewOpen = false
        showPreviewId = nil
        cancelPreviewUpdateTask()
        PreviewWindowController.shared.hide()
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
