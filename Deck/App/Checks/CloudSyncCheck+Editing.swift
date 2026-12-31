// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#if DEBUG
import DeckSync
import Foundation

// Editing a synced text replaces its content id and deletes the previous clip on other devices.
extension CloudSyncCheck {
    func editingText(tag work: DeckTag) async throws {
        let originalText = try await save("before text edit", age: 9, title: "Editable", tagId: work.id)
        try await settle()
        await store.loadInitialData()
        guard let editable = store.items.first(where: { $0.uniqueId == originalText }) else {
            throw Failure(description: "editable clip is missing")
        }
        try await expect(await store.replaceText(of: editable, with: "after text edit") != nil, "text edit was not stored")
        let editedText = Self.id("after text edit")
        try await eventually("text edit records new copy and old delete") {
            let rows = try await self.outbox()
            return rows.contains { $0.uniqueId == editedText && $0.operation == .copy }
                && rows.contains { $0.uniqueId == originalText && $0.operation == .delete }
        }
        try await settle()
        try await expect(try await phone.document(DocumentKey(.clip, originalText))?.isAlive == false, "previous text survived an edit on the phone")
        try await expect(try await phoneClip(editedText)?.content.text == "after text edit", "edited text did not reach the phone")
        try await expect(try await phoneClip(editedText)?.title == "Editable", "title was lost after text edit")
        try await expect(try await phoneClip(editedText)?.tag == "work", "tag was lost after text edit")

        // Saving the same text does not delete the clip.
        await store.loadInitialData()
        guard let unchanged = store.items.first(where: { $0.uniqueId == editedText }) else {
            throw Failure(description: "edited clip is missing")
        }
        try await expect(await store.replaceText(of: unchanged, with: "after text edit") != nil, "unchanged text edit failed")
        try await settle()
        try await expect(try await phoneClip(editedText)?.content.text == "after text edit", "unchanged text edit deleted the clip")

        // Editing into an existing clip merges into it and removes the old one on other devices.
        let existingTarget = try await save("existing target text", age: 11)
        try await settle()
        await store.loadInitialData()
        guard let toMerge = store.items.first(where: { $0.uniqueId == editedText }) else {
            throw Failure(description: "clip to merge is missing")
        }
        try await expect(await store.replaceText(of: toMerge, with: "existing target text") != nil, "merge text edit failed")
        try await settle()
        try await expect(try await phone.document(DocumentKey(.clip, editedText))?.isAlive == false, "merged-away text survived on the phone")
        try await expect(try await phoneClip(existingTarget)?.content.text == "existing target text", "existing target disappeared after merge edit")

        // Editing a temporary clip records no delete and stays on this Mac.
        let tempText = try await save("temporary before edit", age: 7, isTemporary: true)
        try await settle()
        await store.loadInitialData()
        guard let tempItem = store.items.first(where: { $0.uniqueId == tempText }) else {
            throw Failure(description: "temporary clip is missing")
        }
        try await expect(await store.replaceText(of: tempItem, with: "temporary after edit") != nil, "temporary text edit failed")
        try await expect(try await !outbox().contains { $0.uniqueId == tempText && $0.operation == .delete }, "temporary edit recorded a delete")
        try await settle()
        let oldTemp = try await phoneClip(tempText)
        let newTemp = try await phoneClip(Self.id("temporary after edit"))
        try await expect(oldTemp == nil && newTemp == nil, "temporary edit reached the phone")
    }
}
#endif
