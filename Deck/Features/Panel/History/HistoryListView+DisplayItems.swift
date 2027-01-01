// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import AppKit

extension HistoryListView {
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

        guard DeckUserDefaults.contextAwareEnabled, trimmedQuery.isEmpty, !pasteQueue.isQueueMode else {
            rankedHistory = nil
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
            rankedHistory = nil
            if allowSelectionRepair,
               let current = selectedId,
               !dataStore.items.contains(where: { $0.id == current }) {
                selectedId = openingItem?.id
            }
            return
        }
        
        let orderedItems = ContextAwareService.shared.reorderItems(dataStore.items, from: dataStore.listWindow.historyStart, snapshot: snapshot)
        rankedHistory = .init(searchPublication: dataStore.searchPublicationSerial, items: orderedItems)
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
           !orderedItems.contains(where: { $0.id == current }) {
            selectedId = openingItem?.id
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
                // The items of a pinned panel stay where they are while other apps come to the front.
                guard dataStore.isPanelVisibleOrPresenting, DeckUserDefaults.contextAwareEnabled, !vm.isPanelPinned else { return }
                let snapshot = ContextAwareService.shared.makeRankingSnapshot(for: app)
                refreshDisplayItems(snapshotOverride: snapshot)
                resetInitialSelection(force: true)
            }
        }
    }
}
