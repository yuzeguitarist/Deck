// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

@Observable
final class TemplateLibraryService {
    static let shared = TemplateLibraryService()

    private(set) var libraries: [TemplateLibrary] = []
    private(set) var items: [TemplateItem] = []

    private init() {
        loadAll()
    }

    /// For high-frequency UI menus reading the library list: when only library metadata is needed, do not trigger `shared` initialization,
    /// which would also hydrate every template item payload and cause disk churn on first open of the panel/context menu.
    static func libraryMenuSnapshot() -> [TemplateLibrary] {
        DeckUserDefaults.templateLibraries
    }

    // MARK: - Data Loading

    func loadAll() {
        libraries = DeckUserDefaults.templateLibraries
        migrateLegacyTemplateItemsIfNeeded()
        repairTemplateItemsFromOrphanLegacyBlobIfNeeded()
        items = Self.hydrateItems(from: DeckUserDefaults.templateItemIndices)
        log.debug("TemplateLibrary: Loaded \(self.libraries.count) libraries, \(self.items.count) items")
    }

    private static func hydrateItems(from indices: [TemplateItemIndex]) -> [TemplateItem] {
        indices.compactMap { idx -> TemplateItem? in
            guard let loaded = TemplatePayloadStore.shared.loadPayload(for: idx.id) else {
                log.warn("TemplateLibrary: Missing payload on disk for item \(idx.id)")
                return nil
            }
            return TemplateItem(index: idx, data: loaded.data, previewData: loaded.previewData)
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
                try TemplatePayloadStore.shared.savePayload(for: item.id, data: item.data, previewData: item.previewData)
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

    /// Deletes a library (including all its items and related trigger bindings)
    func deleteLibrary(_ library: TemplateLibrary) {
        for item in items where item.libraryId == library.id {
            TemplatePayloadStore.shared.deletePayload(for: item.id)
        }
        items.removeAll { $0.libraryId == library.id }
        persistItemIndicesOnly()

        libraries.removeAll { $0.id == library.id }
        saveLibraries()

        var bindings = DeckUserDefaults.cursorAssistantTemplateBindings
        bindings = bindings.filter { $0.value != library.id.uuidString }
        DeckUserDefaults.cursorAssistantTemplateBindings = bindings

        log.info("TemplateLibrary: Deleted library '\(library.name)' and its items")
    }

    // MARK: - Item Management

    func addItem(_ clipboardItem: ClipboardItem, to library: TemplateLibrary) {
        if items.contains(where: { $0.libraryId == library.id && $0.uniqueId == clipboardItem.uniqueId }) {
            log.info("TemplateLibrary: Item already exists in library '\(library.name)'")
            return
        }

        let sortOrder = items.filter { $0.libraryId == library.id }.count

        let fullData = clipboardItem.resolvedData() ?? clipboardItem.data

        // B3: after a fileURL image is materialized to bytes, set the pasteboard type to the concrete image type so type and payload agree
        var pasteboardTypeRaw = clipboardItem.pasteboardType.rawValue
        if clipboardItem.pasteboardType == .fileURL,
           clipboardItem.itemType == .image,
           fullData != clipboardItem.data {
            pasteboardTypeRaw = clipboardItem.imagePasteboardType.rawValue
        }

        let templateItem = TemplateItem(
            id: UUID(),
            libraryId: library.id,
            uniqueId: clipboardItem.uniqueId,
            pasteboardTypeRaw: pasteboardTypeRaw,
            data: fullData,
            previewData: clipboardItem.previewData,
            searchText: clipboardItem.searchText,
            contentLength: clipboardItem.contentLength,
            itemTypeRaw: clipboardItem.itemType.rawValue,
            addedAt: Int64(Date().timeIntervalSince1970),
            sortOrder: sortOrder
        )
        items.append(templateItem)
        persistPayloadAndIndices(for: templateItem)

        if let index = libraries.firstIndex(where: { $0.id == library.id }) {
            libraries[index].updatedAt = Int64(Date().timeIntervalSince1970)
            saveLibraries()
        }

        log.debug("TemplateLibrary: Added item to library '\(library.name)'")
    }

    func addTextItem(_ text: String, to library: TemplateLibrary) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        addItem(makeTextItem(text), to: library)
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
    func updateTextItem(_ item: TemplateItem, text: String) {
        guard let index = items.firstIndex(where: { $0.id == item.id }),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let edited = makeTextItem(text)
        items[index] = TemplateItem(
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
            sortOrder: items[index].sortOrder
        )
        persistPayloadAndIndices(for: items[index])
    }

    /// Moves an item up or down in its library.
    func moveItem(_ item: TemplateItem, by offset: Int) {
        var order = items.filter { $0.libraryId == item.libraryId }.sorted { $0.sortOrder < $1.sortOrder }.map(\.id)
        guard let index = order.firstIndex(of: item.id), order.indices.contains(index + offset) else { return }
        order.swapAt(index, index + offset)
        for (position, id) in order.enumerated() {
            guard let target = items.firstIndex(where: { $0.id == id }) else { continue }
            items[target].sortOrder = position
        }
        persistItemIndicesOnly()
    }

    func removeItem(_ item: TemplateItem) {
        TemplatePayloadStore.shared.deletePayload(for: item.id)
        items.removeAll { $0.id == item.id }
        persistItemIndicesOnly()
        log.debug("TemplateLibrary: Removed item from library")
    }

    func moveItem(_ item: TemplateItem, to library: TemplateLibrary) {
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
            sortOrder: items.filter { $0.libraryId == library.id }.count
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
    }

    // MARK: - Persistence

    private func saveLibraries() {
        DeckUserDefaults.templateLibraries = libraries
    }

    /// Syncs only the `UserDefaults` index; payload files on disk are unchanged (for metadata changes such as delete/move/reorder)
    private func persistItemIndicesOnly() {
        DeckUserDefaults.templateItemIndices = items.map { $0.toIndex() }
        DeckUserDefaults.templateItemsStorageVersion = 1
    }

    /// Writes a single item's payload (on add or content change) and refreshes the index
    private func persistPayloadAndIndices(for item: TemplateItem) {
        do {
            try TemplatePayloadStore.shared.savePayload(for: item.id, data: item.data, previewData: item.previewData)
            persistItemIndicesOnly()
        } catch {
            log.error("TemplateLibrary: persistPayloadAndIndices failed for \(item.id): \(error.localizedDescription)")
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
