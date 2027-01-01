// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

extension DeckDataStore {
    /// Receives a group shared over the LAN
    func receiveGroup(_ group: LANSharedTag, items receivedItems: [ClipboardItem]) async {
        let targetTag = DeckViewModel.shared.tagForReceivedItem(group)
        let receivingSearchSerial = searchSerial
        let generation = sqlManager.currentStorageGeneration
        let resetSerial = historyResetSerial

        for item in receivedItems {
            item.tagId = targetTag.id
            item.receivedFromLAN = true
            item.id = await sqlManager.insert(item: item, expectedStorageGeneration: generation)
            guard sqlManager.currentStorageGeneration == generation, historyResetSerial == resetSerial else { return }
        }

        // A group can span pages and include copies of existing rows. Read the resulting
        // window and its cursor together in database order.
        captureCountRequestSerial &+= 1
        applyHistoryCount(await readHistoryCount())
        if searchSerial == receivingSearchSerial, !isBrowsingFilteredHistory {
            if isPanelPresenting || isPreparingInitialPresentation || preparedSnapshot != nil {
                retryPreparedPresentation()
            } else {
                await loadInitialData()
            }
        }

        await log.info("Received group '\(group.name)' with \(receivedItems.count) items")
    }
}
