// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import CryptoKit

@Observable
final class TemplateLibraryService {
    static let shared = TemplateLibraryService()

    private(set) var libraries: [TemplateLibrary] = []
    private(set) var items: [TemplateItem] = []
    /// Persisted indices whose payloads could not be hydrated (e.g. locked Keychain or interrupted migration),
    /// preserved across unrelated template edits so they are never orphaned.
    private(set) var unhydratedIndices: [TemplateItemIndex] = []

    private init() {
        loadAll()
    }

    /// For high-frequency UI menus reading the library list: when only library metadata is needed, do not trigger `shared` initialization,
    /// which would also hydrate every template item payload and cause disk churn on first open of the panel/context menu.
    static func libraryMenuSnapshot() -> [TemplateLibrary] {
        DeckUserDefaults.templateLibraries
    }

    // MARK: - Data Loading

    static func prepareLegacyStorageIfNeeded() {
        let store = TemplatePayloadStore.shared
        let encrypt = DeckUserDefaults.securityModeEnabled
        if !store.hasPendingMigration() {
            guard encrypt else { return }
            let indices = DeckUserDefaults.templateItemIndices
            let hasLegacyBlob = (DeckUserDefaults.templateItemsStorageVersion == 0 || indices.isEmpty)
                && DeckUserDefaults.legacyTemplateItemsBlob?.isEmpty == false
            guard hasLegacyBlob || !store.encryptedUpgradeCandidates(in: indices).isEmpty else { return }
        }
        _ = shared
    }

    func loadAll() {
        TemplatePayloadStore.shared.cleanupStaleArtifacts()
        libraries = DeckUserDefaults.templateLibraries
        guard !SecurityService.isHistoryLocked else {
            // The templates are encrypted as the history is. They follow when the person allows access.
            (items, unhydratedIndices) = ([], DeckUserDefaults.templateItemIndices)
            Task {
                _ = await SecurityService.historyKey.loadOnceAllowed()
                loadAll()
            }
            return
        }
        migrateLegacyTemplateItemsIfNeeded()
        repairTemplateItemsFromOrphanLegacyBlobIfNeeded()
        reconcilePendingMigrationIfNeeded()
        migrateLegacyEncryptedTemplatesIfNeeded()
        let hydrated = Self.hydrateItems(from: DeckUserDefaults.templateItemIndices)
        items = hydrated.items
        unhydratedIndices = hydrated.unhydrated
        log.debug("TemplateLibrary: Loaded \(self.libraries.count) libraries, \(self.items.count) items (\(self.unhydratedIndices.count) unhydrated)")
    }

    /// Reconciles an interrupted Security Mode template migration back to the authoritative
    /// `DeckUserDefaults.securityModeEnabled` state before hydrating templates.
    private func reconcilePendingMigrationIfNeeded() {
        guard TemplatePayloadStore.shared.hasPendingMigration() else { return }
        let targetEncrypt = DeckUserDefaults.securityModeEnabled
        let indices = DeckUserDefaults.templateItemIndices
        let key = SecurityService.historyKey.key

        if let key {
            if migrateEncryption(encrypt: targetEncrypt, using: key) {
                TemplatePayloadStore.shared.clearPendingMigrationMarker()
                log.info("TemplateLibrary: Reconciled interrupted template migration to encrypt=\(targetEncrypt)")
            } else {
                log.error("TemplateLibrary: Failed reconciling interrupted template migration; keeping pending marker")
            }
        } else if !targetEncrypt && TemplatePayloadStore.shared.allExistingFilesArePlaintext(for: indices) {
            TemplatePayloadStore.shared.clearPendingMigrationMarker()
            log.info("TemplateLibrary: Cleared pending template migration marker (all templates already plaintext)")
        } else {
            log.warn("TemplateLibrary: Encryption key unavailable to reconcile interrupted template migration")
        }
    }

    /// Deck 1.4.7 left existing split payloads untouched when users enabled Security Mode.
    private func migrateLegacyEncryptedTemplatesIfNeeded() {
        let store = TemplatePayloadStore.shared
        guard DeckUserDefaults.securityModeEnabled, !store.hasPendingMigration() else { return }
        let indices = DeckUserDefaults.templateItemIndices
        let candidates = store.encryptedUpgradeCandidates(in: indices)
        guard !candidates.isEmpty else { return }
        guard let key = SecurityService.historyKey.key else {
            log.warn("TemplateLibrary: encryption key unavailable for legacy template upgrade")
            return
        }
        guard let resolvedTexts = store.migrateAll(encrypt: true, using: key, indices: candidates) else {
            log.error("TemplateLibrary: legacy template upgrade failed; retaining existing indices")
            return
        }
        DeckUserDefaults.templateItemIndices = Self.migratedIndices(indices, resolvedTexts: resolvedTexts, encrypt: true)
        store.clearPendingMigrationMarker()
    }

    private static func hydrateItems(
        from indices: [TemplateItemIndex],
        decryptionKey: SymmetricKey? = nil,
        useSecurityModeDefault: Bool = true
    ) -> (items: [TemplateItem], unhydrated: [TemplateItemIndex]) {
        var hydrated: [TemplateItem] = []
        var unhydrated: [TemplateItemIndex] = []
        for idx in indices {
            guard let loaded = TemplatePayloadStore.shared.loadPayload(
                for: idx.id,
                fallbackSearchText: idx.searchText,
                decryptionKey: decryptionKey,
                useSecurityModeDefault: useSecurityModeDefault
            ) else {
                log.warn("TemplateLibrary: Missing or unreadable payload on disk for item \(idx.id)")
                unhydrated.append(idx)
                continue
            }
            hydrated.append(TemplateItem(index: idx, data: loaded.data, previewData: loaded.previewData, searchText: loaded.searchText))
        }
        return (hydrated, unhydrated)
    }

    /// Migrates all template files and UserDefaults searchText indices when Security Mode toggles (D09).
    func migrateEncryption(encrypt: Bool, using key: SymmetricKey) -> Bool {
        if encrypt, DeckUserDefaults.legacyTemplateItemsBlob?.isEmpty == false {
            log.error("TemplateLibrary: legacy template data is still unresolved; keeping current encryption mode")
            return false
        }
        let currentIndices = DeckUserDefaults.templateItemIndices
        guard let resolvedTexts = TemplatePayloadStore.shared.migrateAll(
            encrypt: encrypt,
            using: key,
            indices: currentIndices
        ) else {
            return false
        }
        let updatedIndices = Self.migratedIndices(currentIndices, resolvedTexts: resolvedTexts, encrypt: encrypt)
        DeckUserDefaults.templateItemIndices = updatedIndices
        let hydrated = Self.hydrateItems(
            from: updatedIndices,
            decryptionKey: encrypt ? key : nil,
            useSecurityModeDefault: false
        )
        items = hydrated.items
        unhydratedIndices = hydrated.unhydrated
        return true
    }

    private static func migratedIndices(
        _ indices: [TemplateItemIndex],
        resolvedTexts: [UUID: String],
        encrypt: Bool
    ) -> [TemplateItemIndex] {
        indices.map { idx in
            // An unavailable payload still needs its original fallback metadata for a later retry.
            guard let text = resolvedTexts[idx.id] else { return idx }
            return TemplateItemIndex(
                id: idx.id,
                libraryId: idx.libraryId,
                uniqueId: idx.uniqueId,
                pasteboardTypeRaw: idx.pasteboardTypeRaw,
                searchText: encrypt ? "" : text,
                contentLength: idx.contentLength,
                itemTypeRaw: idx.itemTypeRaw,
                addedAt: idx.addedAt,
                sortOrder: idx.sortOrder
            )
        }
    }

    private func decodeLegacyTemplateItems(from blob: Data, context: String) -> [TemplateItem]? {
        do {
            return try JSONDecoder().decode([TemplateItem].self, from: blob)
        } catch {
            log.error("TemplateLibrary: \(context) — 无法解码 templateItems: \(error.localizedDescription)")
            return nil
        }
    }

    private func persistLegacyTemplateItems(_ legacy: [TemplateItem], failurePrefix: String) -> Bool {
        for item in legacy {
            do {
                try TemplatePayloadStore.shared.savePayload(for: item.id, data: item.data, previewData: item.previewData, searchText: item.searchText)
            } catch {
                log.error("\(failurePrefix) failed for item \(item.id): \(error.localizedDescription)")
                return false
            }
        }
        DeckUserDefaults.templateItemIndices = legacy.map { $0.toIndex() }
        return true
    }

    /// Migrates from the legacy "whole JSON in UserDefaults" to "index + Application Support files"
    /// - Important: Only set `templateItemsStorageVersion` to 1 after a successful read and write to disk.
    ///   The old implementation set it to 1 regardless of decode success, so a decode failure or empty branch could never migrate again, showing up as "only library shells, no entries".
    private func migrateLegacyTemplateItemsIfNeeded() {
        guard DeckUserDefaults.templateItemsStorageVersion == 0 else { return }

        guard let blob = DeckUserDefaults.legacyTemplateItemsBlob, !blob.isEmpty else {
            DeckUserDefaults.templateItemsStorageVersion = 1
            return
        }

        guard let legacy = decodeLegacyTemplateItems(
            from: blob,
            context: "迁移旧版数据"
        ) else {
            log.error("TemplateLibrary: 保留 UserDefaults 数据且不升级版本，下次启动将重试。")
            return
        }

        if legacy.isEmpty {
            DeckUserDefaults.clearLegacyTemplateItemsBlob()
            DeckUserDefaults.templateItemsStorageVersion = 1
            return
        }

        guard persistLegacyTemplateItems(legacy, failurePrefix: "TemplateLibrary: Migration") else {
            return
        }
        DeckUserDefaults.clearLegacyTemplateItemsBlob()
        DeckUserDefaults.templateItemsStorageVersion = 1
        log.info("TemplateLibrary: Migrated \(legacy.count) items from UserDefaults to disk")
    }

    /// Fix: historically `templateItemsStorageVersion` was wrongly set to 1 for users whose index was never written / who still have the old JSON.
    private func repairTemplateItemsFromOrphanLegacyBlobIfNeeded() {
        guard DeckUserDefaults.templateItemsStorageVersion >= 1 else { return }
        guard DeckUserDefaults.templateItemIndices.isEmpty else { return }
        guard let blob = DeckUserDefaults.legacyTemplateItemsBlob, !blob.isEmpty else { return }

        guard let legacy = decodeLegacyTemplateItems(
            from: blob,
            context: "修复遗留数据"
        ) else {
            return
        }
        guard !legacy.isEmpty else {
            DeckUserDefaults.clearLegacyTemplateItemsBlob()
            return
        }

        guard persistLegacyTemplateItems(legacy, failurePrefix: "TemplateLibrary: Repair") else {
            return
        }
        DeckUserDefaults.clearLegacyTemplateItemsBlob()
        log.info("TemplateLibrary: Repaired \(legacy.count) template items from orphan legacy UserDefaults blob")
    }

    @discardableResult
    func createLibrary(name: String, colorIndex: Int = 1) -> TemplateLibrary {
        let library = TemplateLibrary(name: name, colorIndex: colorIndex)
        libraries.append(library)
        saveLibraries()
        log.info("TemplateLibrary: Created library '\(name)' with id \(library.id)")
        return library
    }

    func updateLibrary(_ library: TemplateLibrary, name: String? = nil, colorIndex: Int? = nil) {
        guard let index = libraries.firstIndex(where: { $0.id == library.id }) else { return }

        if let name = name {
            libraries[index].name = name
        }
        if let colorIndex = colorIndex {
            libraries[index].colorIndex = colorIndex
        }
        libraries[index].updatedAt = Int64(Date().timeIntervalSince1970)
        saveLibraries()
        log.debug("TemplateLibrary: Updated library '\(libraries[index].name)'")
    }

    /// Deletes a library (including all its items and related trigger bindings).
    @discardableResult
    func deleteLibrary(_ library: TemplateLibrary) -> Bool {
        guard !DeckSQLManager.shared.encryptionMigrationInProgress else {
            log.warn("TemplateLibrary: refused deleteLibrary while encryption migration is in progress")
            return false
        }
        var deletedItemIDs = Set<UUID>()
        var failedCount = 0
        let targetItemIDs = Set(
            items.filter { $0.libraryId == library.id }.map(\.id)
                + unhydratedIndices.filter { $0.libraryId == library.id }.map(\.id)
        )
        for id in targetItemIDs {
            if TemplatePayloadStore.shared.deletePayload(for: id) {
                deletedItemIDs.insert(id)
            } else {
                failedCount += 1
            }
        }
        if !deletedItemIDs.isEmpty || failedCount == 0 {
            items.removeAll { deletedItemIDs.contains($0.id) || (failedCount == 0 && $0.libraryId == library.id) }
            unhydratedIndices.removeAll { deletedItemIDs.contains($0.id) || (failedCount == 0 && $0.libraryId == library.id) }
            persistItemIndicesOnly()
        }
        guard failedCount == 0 else {
            log.error("TemplateLibrary: refused to remove library '\(library.name)' because \(failedCount) item payload(s) could not be deleted")
            return false
        }

        libraries.removeAll { $0.id == library.id }
        saveLibraries()

        var bindings = DeckUserDefaults.cursorAssistantTemplateBindings
        bindings = bindings.filter { $0.value != library.id.uuidString }
        DeckUserDefaults.cursorAssistantTemplateBindings = bindings

        log.info("TemplateLibrary: Deleted library '\(library.name)' and its items")
        return true
    }

    // MARK: - Item Management

    @discardableResult
    func addItem(_ clipboardItem: ClipboardItem, to library: TemplateLibrary) -> Bool {
        guard !DeckSQLManager.shared.encryptionMigrationInProgress else {
            log.warn("TemplateLibrary: refused addItem while encryption migration is in progress")
            return false
        }
        if items.contains(where: { $0.libraryId == library.id && $0.uniqueId == clipboardItem.uniqueId }) {
            log.info("TemplateLibrary: Item already exists in library '\(library.name)'")
            return true
        }

        let matchingUnhydratedIndex = unhydratedIndices.firstIndex(where: {
            $0.libraryId == library.id && $0.uniqueId == clipboardItem.uniqueId
        })
        if let matchingUnhydratedIndex {
            let existing = unhydratedIndices[matchingUnhydratedIndex]
            if TemplatePayloadStore.shared.hasPayloadOnDisk(for: existing.id) {
                // Existing payload file is present but currently unreadable (e.g. locked Keychain):
                // refuse instead of reporting false success for an invisible entry.
                log.warn("TemplateLibrary: refused addItem because an unreadable payload already exists for \(existing.id)")
                return false
            }
        }

        let reusedIndex = matchingUnhydratedIndex.map { unhydratedIndices[$0] }
        let itemID = reusedIndex?.id ?? UUID()
        let sortOrder = reusedIndex?.sortOrder
            ?? (items.filter { $0.libraryId == library.id }.count
                + unhydratedIndices.filter { $0.libraryId == library.id }.count)

        let fullData = clipboardItem.resolvedData() ?? clipboardItem.data

        // B3: after a fileURL image is materialized to bytes, set the pasteboard type to the concrete image type so type and payload agree
        var pasteboardTypeRaw = clipboardItem.pasteboardType.rawValue
        if clipboardItem.pasteboardType == .fileURL,
           clipboardItem.itemType == .image,
           fullData != clipboardItem.data {
            pasteboardTypeRaw = clipboardItem.imagePasteboardType.rawValue
        }

        let templateItem = TemplateItem(
            id: itemID,
            libraryId: library.id,
            uniqueId: clipboardItem.uniqueId,
            pasteboardTypeRaw: pasteboardTypeRaw,
            data: fullData,
            previewData: clipboardItem.previewData,
            searchText: clipboardItem.searchText,
            contentLength: clipboardItem.contentLength,
            itemTypeRaw: clipboardItem.itemType.rawValue,
            addedAt: reusedIndex?.addedAt ?? Int64(Date().timeIntervalSince1970),
            sortOrder: sortOrder
        )
        if let matchingUnhydratedIndex {
            unhydratedIndices.remove(at: matchingUnhydratedIndex)
        }
        items.append(templateItem)
        guard persistPayloadAndIndices(for: templateItem) else {
            items.removeAll { $0.id == templateItem.id }
            if let reusedIndex {
                unhydratedIndices.append(reusedIndex)
            } else {
                TemplatePayloadStore.shared.deletePayload(for: templateItem.id)
            }
            return false
        }

        if let index = libraries.firstIndex(where: { $0.id == library.id }) {
            libraries[index].updatedAt = Int64(Date().timeIntervalSince1970)
            saveLibraries()
        }

        log.debug("TemplateLibrary: Added item to library '\(library.name)'")
        return true
    }

    @discardableResult
    func addTextItem(_ text: String, to library: TemplateLibrary) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return addItem(makeTextItem(text), to: library)
    }

    private func makeTextItem(_ text: String) -> ClipboardItem {
        let attributed = NSAttributedString(string: text)
        let previewAttr = attributed.length > 250
            ? attributed.attributedSubstring(from: NSMakeRange(0, 250))
            : attributed
        let previewData = previewAttr.toData(with: .string)

        return ClipboardItem(
            pasteboardType: .string,
            data: text.data(using: .utf8) ?? Data(),
            previewData: previewData,
            timestamp: Int64(Date().timeIntervalSince1970),
            appPath: "",
            appName: NSLocalizedString("模版库", comment: "Template Library"),
            searchText: text,
            contentLength: attributed.length,
            tagId: -1
        )
    }

    /// Replaces the text of a phrase, which stays where it is.
    @discardableResult
    func updateTextItem(_ item: TemplateItem, text: String) -> Bool {
        guard !DeckSQLManager.shared.encryptionMigrationInProgress else {
            log.warn("TemplateLibrary: refused updateTextItem while encryption migration is in progress")
            return false
        }
        guard let index = items.firstIndex(where: { $0.id == item.id }),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        let edited = makeTextItem(text)
        let previous = items[index]
        let updated = TemplateItem(
            id: item.id,
            libraryId: item.libraryId,
            uniqueId: edited.uniqueId,
            pasteboardTypeRaw: edited.pasteboardType.rawValue,
            data: edited.data,
            previewData: edited.previewData,
            searchText: edited.searchText,
            contentLength: edited.contentLength,
            itemTypeRaw: edited.itemType.rawValue,
            addedAt: item.addedAt,
            sortOrder: previous.sortOrder
        )
        items[index] = updated
        guard persistPayloadAndIndices(for: updated) else {
            items[index] = previous
            return false
        }
        return true
    }

    /// Moves an item up or down in its library.
    func moveItem(_ item: TemplateItem, by offset: Int) {
        guard !DeckSQLManager.shared.encryptionMigrationInProgress else {
            log.warn("TemplateLibrary: refused moveItem while encryption migration is in progress")
            return
        }
        var order = items.filter { $0.libraryId == item.libraryId }.sorted { $0.sortOrder < $1.sortOrder }.map(\.id)
        guard let index = order.firstIndex(of: item.id), order.indices.contains(index + offset) else { return }
        order.swapAt(index, index + offset)
        for (position, id) in order.enumerated() {
            guard let target = items.firstIndex(where: { $0.id == id }) else { continue }
            items[target].sortOrder = position
        }
        persistItemIndicesOnly()
    }

    @discardableResult
    func removeItem(_ item: TemplateItem) -> Bool {
        guard !DeckSQLManager.shared.encryptionMigrationInProgress else {
            log.warn("TemplateLibrary: refused removeItem while encryption migration is in progress")
            return false
        }
        guard TemplatePayloadStore.shared.deletePayload(for: item.id) else {
            log.error("TemplateLibrary: failed to remove payload on disk for item \(item.id); keeping index intact")
            return false
        }
        items.removeAll { $0.id == item.id }
        persistItemIndicesOnly()
        log.debug("TemplateLibrary: Removed item from library")
        return true
    }

    func moveItem(_ item: TemplateItem, to library: TemplateLibrary) {
        guard !DeckSQLManager.shared.encryptionMigrationInProgress else {
            log.warn("TemplateLibrary: refused moveItem(to:) while encryption migration is in progress")
            return
        }
        guard let index = items.firstIndex(where: { $0.id == item.id }) else { return }

        let newItem = TemplateItem(
            id: item.id,
            libraryId: library.id,
            uniqueId: item.uniqueId,
            pasteboardTypeRaw: item.pasteboardTypeRaw,
            data: item.data,
            previewData: item.previewData,
            searchText: item.searchText,
            contentLength: item.contentLength,
            itemTypeRaw: item.itemTypeRaw,
            addedAt: item.addedAt,
            sortOrder: getItemCount(for: library)
        )
        items[index] = newItem
        persistItemIndicesOnly()
        log.debug("TemplateLibrary: Moved item to library '\(library.name)'")
    }

    func getItems(for library: TemplateLibrary) -> [TemplateItem] {
        items.filter { $0.libraryId == library.id }
            .sorted { $0.sortOrder < $1.sortOrder }
    }

    func getLibrary(byId id: UUID) -> TemplateLibrary? {
        libraries.first { $0.id == id }
    }

    func getLibrary(byName name: String) -> TemplateLibrary? {
        libraries.first { $0.name.lowercased() == name.lowercased() }
    }

    func getItemCount(for library: TemplateLibrary) -> Int {
        items.filter { $0.libraryId == library.id }.count
            + unhydratedIndices.filter { $0.libraryId == library.id }.count
    }

    func getUnhydratedItemCount(for library: TemplateLibrary) -> Int {
        unhydratedIndices.filter { $0.libraryId == library.id }.count
    }

    // MARK: - Persistence

    private func saveLibraries() {
        DeckUserDefaults.templateLibraries = libraries
    }

    /// Syncs only the `UserDefaults` index; payload files on disk are unchanged (for metadata changes such as delete/move/reorder).
    /// Retains any unhydrated indices so temporarily unreadable payloads are never orphaned by unrelated edits.
    private func persistItemIndicesOnly() {
        guard !DeckSQLManager.shared.encryptionMigrationInProgress else {
            log.warn("TemplateLibrary: skipped index write while encryption migration is in progress")
            return
        }
        DeckUserDefaults.templateItemIndices = items.map { $0.toIndex() } + unhydratedIndices
        DeckUserDefaults.templateItemsStorageVersion = 1
    }

    /// Writes a single item's payload (on add or content change) and refreshes the index.
    private func persistPayloadAndIndices(for item: TemplateItem) -> Bool {
        guard !DeckSQLManager.shared.encryptionMigrationInProgress else {
            log.warn("TemplateLibrary: skipped payload write while encryption migration is in progress")
            return false
        }
        do {
            try TemplatePayloadStore.shared.savePayload(for: item.id, data: item.data, previewData: item.previewData, searchText: item.searchText)
            persistItemIndicesOnly()
            return true
        } catch {
            log.error("TemplateLibrary: persistPayloadAndIndices failed for \(item.id): \(error.localizedDescription)")
            return false
        }
    }
}

// MARK: - TemplateItem Extension for re-initialization

extension TemplateItem {
    /// Used to recreate an item when moving it (keeps attributes but changes libraryId)
    init(id: UUID, libraryId: UUID, uniqueId: String, pasteboardTypeRaw: String, data: Data, previewData: Data?, searchText: String, contentLength: Int, itemTypeRaw: String, addedAt: Int64, sortOrder: Int) {
        self.id = id
        self.libraryId = libraryId
        self.uniqueId = uniqueId
        self.pasteboardTypeRaw = pasteboardTypeRaw
        self.data = data
        self.previewData = previewData
        self.searchText = searchText
        self.contentLength = contentLength
        self.itemTypeRaw = itemTypeRaw
        self.addedAt = addedAt
        self.sortOrder = sortOrder
    }
}
