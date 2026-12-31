// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

extension DeckDataStore {
    var canUndoPanelDeletion: Bool {
        panelEdits.history.last?.snapshot.generation == sqlManager.currentStorageGeneration
    }

    private var historyWindow: HistoryWindow<ClipboardItem> {
        HistoryWindow(items: items, hasNewer: hasNewerDataBeforeCurrentWindow, hasOlder: hasMoreData) { item in
            .init(timestamp: item.timestamp, id: item.id ?? 0)
        }
    }

    func deleteFromPanel(
        _ selected: [ClipboardItem],
        confirmPermanent: @escaping () -> Bool,
        beforeRemoval: @escaping () async -> Void
    ) {
        let generation = sqlManager.currentStorageGeneration
        panelEdits.prepare(for: generation)
        let storage = sqlManager.getStorageDirectory()
        let ids = selected.compactMap(\.id)
        let removed = Set(ids)
        guard !ids.isEmpty, ids.count == selected.count, removed.count == ids.count,
              selected.allSatisfy({ $0.storageBinding?.storageGeneration == generation }) else { return }
        let selection = Array(zip(ids, selected.map(\.uniqueId)))
        let request = DeckSQLManager.PanelDeletion(
            generation: generation,
            identities: Dictionary(uniqueKeysWithValues: selection),
            paths: selected.filter { $0.pasteboardType == .fileURL }.flatMap(\.normalizedFilePaths)
        )
        let edges = isBrowsingFilteredHistory ? nil : historyWindow.edges(removing: removed)
        panelEdits.submit { [self] isCurrent in
            var result = await sqlManager.deleteFromPanel(request, budget: panelEdits.history.byteLimit)
            if case .needsPermanentConfirmation = result {
                guard isCurrent(), confirmPermanent(), isCurrent() else { return }
                result = await sqlManager.deleteFromPanel(request, budget: nil)
            }
            guard case let .deleted(snapshot, deletion) = result else { return }
            if let directory = deletion.storageDirectory {
                Task(priority: .utility) {
                    _ = await BlobStorage.shared.removeUnreferenced(paths: deletion.blobPaths, in: directory)
                }
            }
            if snapshot == nil, !request.paths.isEmpty {
                await Task.detached(priority: .utility) {
                    LANReceivedCleanup.removeArtifactsForDeletedClipboardItem(paths: request.paths, storagePath: storage)
                }.value
            }
            let count = await readHistoryCount()
            if isCurrent(), sqlManager.currentStorageGeneration == generation {
                if let snapshot {
                    panelEdits.history.record(.init(snapshot: snapshot, selection: selection, window: edges), bytes: snapshot.bytes)
                } else {
                    panelEdits.history.clear()
                }
                await beforeRemoval()
            }
            guard sqlManager.currentStorageGeneration == generation else { return }
            applyHistoryCount(count)
            removeFromHistory(removed, localChange: hasNewerDataBeforeCurrentWindow ? .loadPrevious : .update)
            if preparedSnapshot != nil || isPreparingInitialPresentation { retryPreparedPresentation() }
        }
    }

    @discardableResult
    func undoPanelDeletion(select: @escaping ([Int64]) -> Void) -> Bool {
        panelEdits.prepare(for: sqlManager.currentStorageGeneration)
        guard panelEdits.tail != nil || canUndoPanelDeletion else { return false }
        panelEdits.submit { [self] isCurrent in
            guard isCurrent(), let batch = panelEdits.history.last,
                  let restored = await sqlManager.restoreDeletion(batch.snapshot, canRestore: isCurrent),
                  isCurrent() else { return }
            panelEdits.history.didRestore()
            guard !restored.isEmpty else { return }
            let saved = await fetchItems(ids: restored)
            let count = await readHistoryCount()
            guard batch.snapshot.generation == sqlManager.currentStorageGeneration else { return }
            applyHistoryCount(count)
            if preparedSnapshot != nil || isPreparingInitialPresentation { retryPreparedPresentation() }
            if isPanelActive && !isBrowsingFilteredHistory {
                var window = historyWindow
                window.restore(saved, at: batch.window)
                lastChangeType = hasNewerDataBeforeCurrentWindow ? .loadPrevious : .update
                items = window.items
                if !hasNewerDataBeforeCurrentWindow { cacheRecentItems(items) }
            }
            if !isPanelActive || isBrowsingFilteredHistory || hasNewerDataBeforeCurrentWindow {
                cacheRecentItems(merging(saved, into: recentItemsCache, hasNewer: false, hasOlder: totalCount > recentItemsCache.count + saved.count))
            }
            guard isCurrent(), isPanelActive else { return }
            let returned = Set(restored)
            select(batch.selection.map(\.id).filter(returned.contains))
        }
        return true
    }
}
