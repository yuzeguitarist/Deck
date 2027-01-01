// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#if DEBUG
import AppKit
import DeckSync
import os.lock
@preconcurrency import SQLite

extension MemOptBenchmark {
    @MainActor
    static func checkHistoryUndo(_ manager: DeckSQLManager, largeID: Int64, original: String) async throws {
        let store = DeckDataStore.shared
        let originalIDs = store.items.compactMap(\.id)
        guard let large = store.items.first(where: { $0.id == largeID }), large.listText != original,
              let small = store.items.first(where: { $0.id != largeID }), let smallID = small.id else {
            throw BenchError("undo needs a deferred row and a neighbour")
        }
        let request = DeckSQLManager.PanelDeletion(generation: manager.currentStorageGeneration,
                                                   identities: [largeID: large.uniqueId, smallID: small.uniqueId], paths: [])
        let limit = store.panelEdits.history.byteLimit
        let stale = DeckSQLManager.PanelDeletion(generation: request.generation,
                                                identities: [largeID: large.uniqueId, smallID: large.uniqueId], paths: [])
        let empty = DeckSQLManager.PanelDeletion(generation: request.generation, identities: [:], paths: [])
        guard await manager.deleteFromPanel(empty, budget: limit) == nil,
              await manager.deleteFromPanel(stale, budget: limit) == nil,
              case .needsPermanentConfirmation = await manager.deleteFromPanel(request, budget: 0),
              case .needsPermanentConfirmation = await manager.deleteFromPanel(request, budget: original.utf8.count),
              await manager.fetchBatch(ids: [largeID, smallID]).count == 2 else {
            throw BenchError("stale or oversized selection changed history")
        }
        try await manager.syncWork { db in
            try db.execute("""
                INSERT OR REPLACE INTO ClipboardHistory_embedding VALUES (\(largeID), 'saved', X'10203040');
                CREATE TEMP TRIGGER skip_one BEFORE DELETE ON main.ClipboardHistory WHEN OLD.id = \(smallID)
                    BEGIN SELECT RAISE(IGNORE); END;
                """)
        }
        guard await manager.deleteFromPanel(request, budget: limit) == nil,
              await manager.fetchBatch(ids: [largeID, smallID]).count == 2 else {
            throw BenchError("deletion committed a partial batch")
        }
        try await manager.syncWork { try $0.execute("DROP TRIGGER skip_one") }
        store.prepareInitialData()
        await store.preparedTask?.value
        store.deleteFromPanel([small, large], confirmPermanent: { false }, beforeRemoval: {})
        await store.panelEdits.tail?.value
        await store.preparedTask?.value
        guard let batch = store.panelEdits.history.last, batch.snapshot.bytes >= original.utf8.count,
              let prepared = store.preparedSnapshot, !prepared.items.contains(where: { $0.id == largeID || $0.id == smallID }),
              await manager.fetchBatch(ids: [largeID, smallID]).isEmpty,
              await manager.deleteFromPanel(request, budget: limit) == nil,
              await manager.restoreDeletion(batch.snapshot, canRestore: { false }) == nil else {
            throw BenchError("the batch was incomplete or survived session invalidation")
        }
        try await manager.syncWork { db in
            try db.execute("""
                CREATE TEMP TRIGGER skip_one BEFORE INSERT ON main.ClipboardHistory WHEN NEW.id = \(largeID)
                    BEGIN SELECT RAISE(IGNORE); END;
                """)
        }
        store.undoPanelDeletion { _ in }
        await store.panelEdits.tail?.value
        guard await manager.fetchBatch(ids: [largeID, smallID]).isEmpty, store.panelEdits.history.bytes == batch.snapshot.bytes else {
            throw BenchError("an incomplete restore committed or consumed undo")
        }
        try await manager.syncWork { try $0.execute("DROP TRIGGER skip_one") }
        var selection: [Int64] = []
        store.undoPanelDeletion { selection = $0 }
        await store.panelEdits.tail?.value
        await store.preparedTask?.value
        guard store.preparedSnapshot?.items.compactMap(\.id) == originalIDs else {
            throw BenchError("a prepared panel lost restored clips")
        }
        store.cancelPreparedSnapshot()
        let embedding = try await manager.syncWork { db in
            try db.scalar("SELECT hex(embedding) FROM ClipboardHistory_embedding WHERE id = ?", largeID) as? String
        }
        guard selection == [smallID, largeID], store.items.compactMap(\.id) == originalIDs,
              store.panelEdits.history.bytes == 0, embedding == "10203040",
              try await manager.historyPayload(large.uniqueId)?.data == Data(original.utf8),
              store.items.first(where: { $0.id == largeID })?.searchText == original else {
            throw BenchError("a retry changed the order, text, embedding or clipboard bytes")
        }
        store.deleteFromPanel([small, large], confirmPermanent: { false }, beforeRemoval: {})
        await store.panelEdits.tail?.value
        let newer = ClipboardItem(pasteboardType: .string, data: small.data, previewData: nil, timestamp: small.timestamp + 1,
                                  appPath: "", appName: "Later", customTitle: "Keep", searchText: small.searchText,
                                  contentLength: small.contentLength, uniqueId: small.uniqueId)
        let newID = await manager.insert(item: newer, scheduleSemanticEmbedding: false)
        store.undoPanelDeletion { selection = $0 }
        await store.panelEdits.tail?.value
        guard let kept = await manager.fetchRow(uniqueId: small.uniqueId), newID > 0, newID != smallID,
              try kept.get(Col.id) == newID, try kept.get(Col.customTitle) == "Keep",
              selection == [largeID], await manager.fetchBatch(ids: [smallID]).isEmpty else {
            throw BenchError("undo overwrote or duplicated a newer copy")
        }
        try await checkUndoFiles(manager)
        let previous = MemOptIsolation.isProtected
        defer { MemOptIsolation.isProtected = previous }
        for encrypted in [false, true] {
            MemOptIsolation.isProtected = encrypted
            try await checkUndoBlob(manager, encrypted: encrypted)
        }
        MemOptIsolation.isProtected = previous
        try await checkUndoBudget(manager)
        try await checkUndoBoundary(manager)
        try await checkUndoPages(manager)
        print("MEMOPT_UNDO_STORAGE deferred=\(original.utf8.count) bytes=\(batch.snapshot.bytes)")
    }

    @MainActor
    private static func checkUndoPages(_ manager: DeckSQLManager) async throws {
        let store = DeckDataStore.shared
        let count = 1_003 // More than one SQLite bind batch, all at the same timestamp.
        try await manager.syncWork { db in
            try db.execute("""
                WITH RECURSIVE n(i) AS (VALUES(1) UNION ALL SELECT i+1 FROM n WHERE i < \(count))
                INSERT INTO ClipboardHistory (unique_id,type,item_type,data,timestamp,app_path,app_name,search_text,content_length)
                SELECT 'row' || i,'public.utf8-plain-text','text',CAST(i AS BLOB),100,'','App',CAST(i AS TEXT),length(i) FROM n
                """)
        }
        await store.loadInitialData()
        let all = await store.fetchRecent(count: count)
        let ids = all.compactMap(\.id)
        guard ids.count == count else { throw BenchError("missing bulk undo fixture") }
        store.deleteFromPanel(all, confirmPermanent: { false }, beforeRemoval: {})
        await store.panelEdits.tail?.value
        guard await manager.count() == 0 else { throw BenchError("a large selection was split") }
        var restored: [Int64] = []
        store.undoPanelDeletion { restored = $0 }
        await store.panelEdits.tail?.value
        guard restored == ids, await manager.count() == count else { throw BenchError("a large selection was partially restored") }
        await store.loadInitialData()
        store.deleteFromPanel([all[0]], confirmPermanent: { false }, beforeRemoval: {})
        await store.panelEdits.tail?.value
        guard await store.jumpToTrueListTail() else { throw BenchError("cannot jump to last page") }
        let tail = store.items
        store.undoPanelDeletion { _ in }
        await store.panelEdits.tail?.value
        guard store.items == tail, store.openingWindow?.items.first?.id == ids[0] else {
            throw BenchError("restoring a recent item spliced it onto the oldest page")
        }
        store.deleteFromPanel([tail[0]], confirmPermanent: { false }, beforeRemoval: {})
        await store.panelEdits.tail?.value
        store.undoPanelDeletion { _ in }
        await store.panelEdits.tail?.value
        guard store.items == tail else { throw BenchError("undo lost the newest boundary of the last page") }
        store.deleteFromPanel([tail[0]], confirmPermanent: { false }, beforeRemoval: {})
        await store.panelEdits.tail?.value
        guard await store.jumpToTrueListHead() else { throw BenchError("cannot jump to first page") }
        store.undoPanelDeletion { _ in }
        await store.panelEdits.tail?.value
        guard store.items == Array(all.prefix(Const.pageSize)), store.openingWindow?.items == store.items else {
            throw BenchError("restoring an old item spliced it onto the newest page")
        }
        while store.hasMoreData {
            let before = store.items.count
            store.loadNextPage()
            await store.paginationTask?.value
            guard store.items.count > before || !store.hasMoreData else { throw BenchError("paging stopped after undo") }
        }
        guard store.items.compactMap(\.id) == ids else { throw BenchError("paging repeated or skipped a restored row") }
        // A newly opened old history can already be visible before the writer fills in every identity.
        let legacyID = ids[3]
        try await manager.syncWork { db in
            _ = try db.run("UPDATE ClipboardHistory SET unique_id = '' WHERE id = ?", legacyID)
        }
        guard let legacy = await store.fetchItems(ids: [legacyID]).first, !legacy.uniqueId.isEmpty else {
            throw BenchError("no pending identity for the legacy clip")
        }
        store.deleteFromPanel([legacy], confirmPermanent: { false }, beforeRemoval: {})
        await store.panelEdits.tail?.value
        guard store.undoPanelDeletion(select: { _ in }) else { throw BenchError("could not undo a legacy clip") }
        await store.panelEdits.tail?.value
        guard try await manager.fetchRow(uniqueId: legacy.uniqueId)?.get(Col.id) == legacyID else {
            throw BenchError("undo lost the identity assigned when the clip was read")
        }
        let tag = DeckTag(id: 7, name: "Original", colorIndex: 1, isSystem: false)
        DeckUserDefaults.userTags = [tag]
        await store.updateItemTagById(id: ids[1], tagId: tag.id)
        store.deleteFromPanel([all[1]], confirmPermanent: { false }, beforeRemoval: {})
        await store.panelEdits.tail?.value
        DeckUserDefaults.userTags = []
        store.removeTagFromItems(tag.id)
        DeckUserDefaults.userTags = [DeckTag(id: tag.id, name: "Different", colorIndex: 2, isSystem: false)]
        store.undoPanelDeletion { _ in }
        await store.panelEdits.tail?.value
        guard await manager.fetchTagId(uniqueId: all[1].uniqueId) == -1 else { throw BenchError("undo reused a deleted tag's number") }
        store.deleteFromPanel([all[0]], confirmPermanent: { false }, beforeRemoval: {})
        store.deleteFromPanel([all[2]], confirmPermanent: { false }, beforeRemoval: {})
        await store.deleteItemById(id: ids[2], isUpkeep: true)
        await store.panelEdits.tail?.value
        store.undoPanelDeletion { _ in }
        await store.panelEdits.tail?.value
        guard await manager.fetchRow(uniqueId: all[2].uniqueId) == nil,
              await manager.fetchRow(uniqueId: all[0].uniqueId) != nil else {
            throw BenchError("auto-expiry was undone or displaced an unrelated undo")
        }
        let temporary = all[4]
        await manager.updateItemTemporary(id: ids[4], isTemporary: true)
        store.deleteFromPanel([temporary], confirmPermanent: { false }, beforeRemoval: {})
        await store.panelEdits.tail?.value
        guard store.canUndoPanelDeletion,
              !(await store.deleteItemByUniqueId(temporary.uniqueId, canBeginDeletion: { false })),
              store.canUndoPanelDeletion else { throw BenchError("a refused deletion consumed undo") }
        guard await store.deleteItemByUniqueId(temporary.uniqueId), !store.undoPanelDeletion(select: { _ in }) else {
            throw BenchError("undo could resurrect a consumed clip by its persistent identity")
        }
        store.deleteFromPanel([all[5]], confirmPermanent: { false }, beforeRemoval: {})
        await store.panelEdits.tail?.value
        store.deleteItem(all[5])
        guard await wait(5, { !store.canUndoPanelDeletion }), !store.undoPanelDeletion(select: { _ in }) else {
            throw BenchError("undo could resurrect a consumed clip by its row number")
        }
        // The panel can remove a clip between a paste or a timer and its delayed deletion.
        // What went into the undo copy governs whether that operation may consume it.
        var samples = all.dropFirst(6).makeIterator()
        for (paste, protected) in [(true, false), (false, false), (true, true), (false, true)] {
            guard let clip = samples.next(), let row = clip.historyRowID else { throw BenchError("missing undo owner") }
            if paste {
                guard await manager.updateItemTemporary(id: row.id, isTemporary: true) else {
                    throw BenchError("could not mark the undo fixture as Temporary")
                }
                clip.isTemporary = true
            }
            if protected {
                if paste { await manager.updateItemTemporary(id: row.id, isTemporary: false) }
                guard await manager.updateItemTags(ids: [row.id], tagId: DeckTag.importantTagId) == [row.id] else {
                    throw BenchError("could not promote the undo fixture")
                }
            }
            store.deleteFromPanel([clip], confirmPermanent: { false }, beforeRemoval: {})
            await store.panelEdits.tail?.value
            guard store.canUndoPanelDeletion else { throw BenchError("missing delayed deletion snapshot") }
            if paste {
                await store.deleteAfterPaste(row, item: clip)
            } else {
                await store.deleteForSmartRule(row)
            }
            let allowed = store.undoPanelDeletion { _ in }
            await store.panelEdits.tail?.value
            let restored = await manager.fetchRow(uniqueId: clip.uniqueId) != nil
            guard allowed == protected, restored == protected else {
                throw BenchError("delayed deletion and undo disagreed (paste=\(paste), protected=\(protected))")
            }
        }
        print("MEMOPT_UNDO_PAGES bulk=\(ids.count) page=\(Const.pageSize)")
    }

    @MainActor
    private static func checkUndoBoundary(_ manager: DeckSQLManager) async throws {
        let store = DeckDataStore.shared
        let service = SecurityService.shared
        guard store.items.count > 3 else { throw BenchError("need history for session boundaries") }
        let targets = Array(store.items.prefix(3))
        store.deleteFromPanel([targets[0]], confirmPermanent: { false }, beforeRemoval: {})
        await store.panelEdits.tail?.value
        guard store.panelEdits.history.bytes > 0 else { throw BenchError("missing undo before lock") }
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        guard await wait(5, { store.panelEdits.history.bytes == 0 }), !store.undoPanelDeletion(select: { _ in }) else {
            throw BenchError("a lock kept an undo copy")
        }
        withExtendedLifetime(service) {}
        store.deleteFromPanel([targets[1]], confirmPermanent: { false }, beforeRemoval: {})
        await store.panelEdits.tail?.value
        guard let old = store.panelEdits.history.last, let third = targets[2].id else { throw BenchError("missing undo before reopen") }
        manager.reinitialize()
        let stale = DeckSQLManager.PanelDeletion(generation: old.snapshot.generation, identities: [third: targets[2].uniqueId], paths: [])
        guard await manager.deleteFromPanel(stale, budget: store.panelEdits.history.byteLimit) == nil,
              await manager.restoreDeletion(old.snapshot, canRestore: { true }) == nil,
              !store.undoPanelDeletion(select: { _ in }), store.panelEdits.history.bytes == 0 else {
            throw BenchError("undo crossed a database generation")
        }
        store.deleteFromPanel([targets[2]], confirmPermanent: { false }, beforeRemoval: {})
        await store.panelEdits.tail?.value
        guard await manager.fetchRow(uniqueId: targets[2].uniqueId) != nil else { throw BenchError("deletion crossed histories") }
        await store.loadInitialData()
        guard let closing = store.items.first else { throw BenchError("no clip before closing") }
        store.deleteFromPanel([closing], confirmPermanent: { false }, beforeRemoval: {})
        store.undoPanelDeletion { _ in }
        store.setPanelActive(false)
        await store.panelEdits.tail?.value
        guard await manager.fetchRow(uniqueId: closing.uniqueId) == nil, !store.canUndoPanelDeletion else {
            throw BenchError("close lost an accepted deletion or let a queued undo through")
        }
        store.setPanelActive(true)
        await store.loadInitialData()
        guard let target = store.items.first else { throw BenchError("no clip before clear") }
        store.deleteFromPanel([target], confirmPermanent: { false }, beforeRemoval: {})
        await store.panelEdits.tail?.value
        guard let deleted = store.panelEdits.history.last, store.clearHistoryAndReset() != nil,
              !store.undoPanelDeletion(select: { _ in }), await manager.restoreDeletion(deleted.snapshot, canRestore: { true }) == nil,
              await manager.count() == 0 else { throw BenchError("undo resurrected cleared history") }
    }

    @MainActor
    private static func checkUndoBudget(_ manager: DeckSQLManager) async throws {
        let store = DeckDataStore.shared
        let limit = store.panelEdits.history.byteLimit
        let data = Data(repeating: 72, count: limit + 1)
        let image = ClipboardItem(pasteboardType: .png, data: data, previewData: Data([1]), timestamp: 100,
                                  appPath: "", appName: "Large", searchText: "", contentLength: data.count)
        let id = await manager.insert(item: image, scheduleSemanticEmbedding: false)
        let request = DeckSQLManager.PanelDeletion(generation: manager.currentStorageGeneration, identities: [id: image.uniqueId], paths: [])
        guard let saved = await store.fetchItems(ids: [id]).first, let old = saved.blobPath,
              case .needsPermanentConfirmation = await manager.deleteFromPanel(request, budget: limit / 2),
              case let .deleted(snapshot?, _) = await manager.deleteFromPanel(request, budget: limit + limit / 2),
              snapshot.bytes > limit, await manager.restoreDeletion(snapshot, canRestore: { true }) == [id],
              try await manager.fetchRow(uniqueId: image.uniqueId)?.get(Col.blobPath) == old,
              let other = store.items.first else { throw BenchError("undo did not follow its byte budget") }
        store.deleteFromPanel([other], confirmPermanent: { false }, beforeRemoval: {})
        await store.panelEdits.tail?.value
        let previous = store.panelEdits.history.bytes
        var asked = 0
        store.deleteFromPanel([saved], confirmPermanent: { asked += 1; return false }, beforeRemoval: {})
        await store.panelEdits.tail?.value
        guard previous > 0, store.panelEdits.history.bytes == previous, asked == 1,
              await manager.fetchRow(uniqueId: image.uniqueId) != nil else { throw BenchError("cancel lost history or undo") }
        store.deleteFromPanel([saved], confirmPermanent: { asked += 1; return true }, beforeRemoval: {})
        await store.panelEdits.tail?.value
        guard asked == 2, !store.undoPanelDeletion(select: { _ in }), await manager.fetchRow(uniqueId: image.uniqueId) == nil,
              await wait(5, { !FileManager.default.fileExists(atPath: old) }) else {
            throw BenchError("permanent deletion kept undo or the large image")
        }
    }

    @MainActor
    private static func checkUndoBlob(_ manager: DeckSQLManager, encrypted: Bool) async throws {
        let data = Data(repeating: encrypted ? 91 : 39, count: Const.largeBlobThreshold + 1)
        let preview = Data([1, 2, 3])
        let archive = Data([9, 8, 7])
        let image = ClipboardItem(pasteboardType: .png, data: data, previewData: preview, timestamp: 100,
                                  appPath: "/sample", appName: "Source", customTitle: "Title", searchText: "Recognized",
                                  contentLength: data.count, tagId: 7, receivedFromLAN: true, representationData: archive)
        let id = await manager.insert(item: image, scheduleSemanticEmbedding: false)
        let store = DeckDataStore.shared
        let request = DeckSQLManager.PanelDeletion(generation: manager.currentStorageGeneration, identities: [id: image.uniqueId], paths: [])
        guard let row = await manager.fetchRow(uniqueId: image.uniqueId), let old = try row.get(Col.blobPath),
              try row.get(Col.isEncrypted) == encrypted,
              case let .deleted(snapshot?, deletion) = await manager.deleteFromPanel(request, budget: store.panelEdits.history.byteLimit),
              let directory = deletion.storageDirectory, let blob = snapshot.blobs[id],
              blob.data == (try Data(contentsOf: URL(fileURLWithPath: old))), (blob.data != data) == encrypted,
              snapshot.bytes == snapshot.rows.count + blob.data.count else {
            throw BenchError("external image was not retained intact, encrypted=\(encrypted)")
        }
        _ = await BlobStorage.shared.removeUnreferenced(paths: deletion.blobPaths, in: directory)
        let files = FileManager.default
        let original = URL(fileURLWithPath: old)
        let folder = original.deletingLastPathComponent()
        guard !files.fileExists(atPath: old) else { throw BenchError("deleted blob retained on disk") }
        let unrelated = Data("another image".utf8)
        try unrelated.write(to: original, options: .withoutOverwriting)
        guard await manager.restoreDeletion(snapshot, canRestore: { true }) == [id],
              try Data(contentsOf: original) == unrelated,
              let restored = await manager.fetchRow(uniqueId: image.uniqueId),
              try restored.get(Col.blobPath) != old, try restored.get(Col.isEncrypted) == encrypted,
              try restored.get(Col.tagId) == 7, try restored.get(Col.receivedFromLan),
              try restored.get(Col.previewData) == row.get(Col.previewData), try restored.get(Col.customTitle) == row.get(Col.customTitle),
              let payload = try await manager.historyPayload(image.uniqueId), payload.data == data, payload.archive == archive else {
            throw BenchError("image or representations changed when restored, encrypted=\(encrypted)")
        }
        try files.removeItem(at: original)
        guard case .needsPermanentConfirmation = await manager.deleteFromPanel(request, budget: snapshot.bytes - 1),
              await manager.fetchRow(uniqueId: image.uniqueId) != nil,
              case let .deleted(exact?, removed) = await manager.deleteFromPanel(request, budget: snapshot.bytes),
              exact.bytes == snapshot.bytes else { throw BenchError("the exact blob budget was not enforced") }
        await store.removeDeletedAttachments(removed)
        let before = try Set(files.contentsOfDirectory(atPath: folder.path))
        try await manager.syncWork { db in
            try db.execute("""
                CREATE TEMP TRIGGER fail_blob BEFORE INSERT ON main.ClipboardHistory WHEN NEW.id = \(id)
                    BEGIN SELECT RAISE(IGNORE); END;
                """)
        }
        guard await manager.restoreDeletion(exact, canRestore: { true }) == nil,
              try Set(files.contentsOfDirectory(atPath: folder.path)) == before else {
            throw BenchError("rollback leaked an attachment")
        }
        try await manager.syncWork { try $0.execute("DROP TRIGGER fail_blob") }
        try await manager.syncWork { db in
            try db.execute("""
                CREATE TEMP TRIGGER abort_blob AFTER INSERT ON main.ClipboardHistory WHEN NEW.id = \(id)
                    BEGIN SELECT RAISE(ABORT, 'undo rollback test'); END;
                """)
        }
        guard await manager.restoreDeletion(exact, canRestore: { true }) == nil,
              await manager.fetchRow(uniqueId: image.uniqueId) == nil,
              try Set(files.contentsOfDirectory(atPath: folder.path)) == before else {
            throw BenchError("SQLite abort retained a row or attachment")
        }
        try await manager.syncWork { try $0.execute("DROP TRIGGER abort_blob") }
        let session = OSAllocatedUnfairLock(initialState: true)
        let interrupted = await manager.restoreDeletion(exact) {
            session.withLock { active in
                defer { active = false }
                return active
            }
        }
        guard interrupted == nil, await manager.fetchRow(uniqueId: image.uniqueId) == nil,
              try Set(files.contentsOfDirectory(atPath: folder.path)) == before else {
            throw BenchError("closing during a restore left a row or attachment")
        }
        guard await manager.restoreDeletion(exact, canRestore: { true }) == [id],
              await manager.insert(item: image, scheduleSemanticEmbedding: false) == id,
              try Set(files.contentsOfDirectory(atPath: folder.path)) == before.union([original.lastPathComponent]) else {
            throw BenchError("copying the restored image retained another blob")
        }
        guard case let .deleted(_, cleanup) = await manager.deleteFromPanel(request, budget: snapshot.bytes) else {
            throw BenchError("could not delete the copied image")
        }
        await store.removeDeletedAttachments(cleanup)
    }

    @MainActor
    private static func checkUndoFiles(_ manager: DeckSQLManager) async throws {
        let storage = manager.getStorageDirectory()
        let store = DeckDataStore.shared
        let fm = FileManager.default
        for folder in ["Finder"] + ReceivedFiles.folderNames {
            let id = UUID().uuidString
            let directory = URL(fileURLWithPath: storage).appendingPathComponent(folder).appendingPathComponent(ReceivedFiles.folderName(of: id))
            let file = directory.appendingPathComponent("file")
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            let data = Data(file.path.utf8)
            try data.write(to: file)
            let item = ClipboardItem(pasteboardType: .fileURL, data: data, previewData: nil, timestamp: 11,
                                     appPath: "", appName: "Files", searchText: file.path, contentLength: data.count, uniqueId: id)
            let rowID = await manager.insert(item: item, scheduleSemanticEmbedding: false)
            guard let saved = await store.fetchItems(ids: [rowID]).first else { throw BenchError("file not stored") }
            var asked = false
            store.deleteFromPanel([saved], confirmPermanent: { asked = true; return false }, beforeRemoval: {})
            await store.panelEdits.tail?.value
            if folder == "Finder" {
                guard !asked, await manager.fetchRow(uniqueId: id) == nil, fm.fileExists(atPath: file.path),
                      store.undoPanelDeletion(select: { _ in }) else { throw BenchError("a local file was removed or cannot be restored") }
                await store.panelEdits.tail?.value
                guard try await manager.historyPayload(id)?.data == data else { throw BenchError("the file path did not come back") }
            } else {
                guard asked, await manager.fetchRow(uniqueId: id) != nil, fm.fileExists(atPath: file.path) else {
                    throw BenchError("deletion of a received file was not cancelled")
                }
                store.deleteFromPanel([saved], confirmPermanent: { true }, beforeRemoval: {})
                await store.panelEdits.tail?.value
                guard await manager.fetchRow(uniqueId: id) == nil, !fm.fileExists(atPath: file.path),
                      !store.undoPanelDeletion(select: { _ in }) else { throw BenchError("permanent deletion kept a file or undo") }
            }
        }
    }
}
#endif
