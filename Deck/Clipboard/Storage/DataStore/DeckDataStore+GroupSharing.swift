// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

extension DeckDataStore {
    /// Receives a group shared over the LAN
    func receiveGroup(name groupName: String, colorHex: String, items receivedItems: [ClipboardItem]) async {
        // 1. Find or create the group on the main thread (cheap)
        let targetTag = ensureTagExists(name: groupName, colorHex: colorHex)
        let receivingSearchSerial = searchSerial
        let shouldUpdateMemory = !isFiltered && !DeckViewModel.shared.isSearching
        let tagId = targetTag.id

        // 2. Set tagId on the main thread (ClipboardItem is MainActor-isolated)
        for item in receivedItems {
            item.tagId = tagId
            item.receivedFromLAN = true
        }

        // 3. Insert into the database off the main thread (does not block the UI)
        // Returns a (uniqueId, insertedId) mapping
        var idMap: [String: Int64] = [:]
        idMap.reserveCapacity(receivedItems.count)

        for item in receivedItems {
            let itemId = await sqlManager.insert(item: item)
            idMap[item.uniqueId] = itemId
        }

        // 4. Set ids and update the in-memory list in one main-thread pass (O(n) rather than O(n^2))
        for item in receivedItems {
            item.id = idMap[item.uniqueId]
        }

        applyHistoryCount(await readHistoryCount())

        if shouldUpdateMemory, searchSerial == receivingSearchSerial {
            let newIds = Set(receivedItems.map(\.uniqueId))
            var merged = self.items.filter { !newIds.contains($0.uniqueId) }
            merged.insert(contentsOf: receivedItems, at: 0)
            if merged.count > Const.pageSize {
                merged = Array(merged.prefix(Const.pageSize))
            }
            self.items = merged
            hasMoreData = merged.count >= Const.pageSize
            hasNewerDataBeforeCurrentWindow = false
            lastChangeType = .reset
        }

        await log.info("Received group '\(groupName)' with \(receivedItems.count) items")
    }

    /// Finds or creates the tag with the given name
    /// - Returns: the found or newly created tag
    private func ensureTagExists(name: String, colorHex: String) -> DeckTag {
        var existingTags = DeckUserDefaults.userTags

        if let existing = existingTags.first(where: { $0.name == name }) {
            log.debug("receiveGroup: Using existing tag '\(name)' with id \(existing.id)")
            return existing
        }

        let maxId = (existingTags.map { $0.id }.max() ?? 4) + 1
        let colorIndex = DeckTag.colorIndex(from: colorHex)
        let newTag = DeckTag(
            id: maxId,
            name: name,
            colorIndex: colorIndex,
            isSystem: false
        )
        existingTags.append(newTag)
        DeckUserDefaults.userTags = existingTags

        log.info("receiveGroup: Created new tag '\(name)' with id \(maxId), colorIndex \(colorIndex)")

        DeckViewModel.shared.reloadTags()

        return newTag
    }

    func makeTransformedItem(from item: ClipboardItem, newText: String) -> ClipboardItem {
        let attributed = NSAttributedString(string: newText)
        let previewAttr = attributed.length > 250
            ? attributed.attributedSubstring(from: NSMakeRange(0, 250))
            : attributed
        let previewData = previewAttr.toData(with: item.pasteboardType)
        
        return ClipboardItem(
            pasteboardType: item.pasteboardType,
            data: newText.data(using: .utf8) ?? item.data,
            previewData: previewData,
            timestamp: item.timestamp,
            appPath: item.appPath,
            appName: item.appName,
            sourceAnchor: item.sourceAnchor,
            searchText: newText,
            contentLength: attributed.length,
            tagId: item.tagId,
            isTemporary: item.isTemporary,
            receivedFromLAN: item.receivedFromLAN,
            id: item.id,
            uniqueId: nil,
            blobPath: nil
        )
    }
}
