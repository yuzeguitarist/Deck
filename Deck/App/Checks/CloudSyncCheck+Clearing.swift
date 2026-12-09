// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#if DEBUG
import DeckSync
import Foundation

// The person clears the history.
extension CloudSyncCheck {
    /// Clearing the history deletes every clip on the phone, also one that upkeep took from this Mac
    /// before, but not one that is copied afterwards, here or on the phone, also before this Mac
    /// hears of it.
    func clearing() async throws {
        // Whether the clip that the phone copies again outlives the deletes of the clearing depends on
        // their stamps, so here the clocks have to agree.
        try await waitForTimeOfDay()
        let removed = try await save("removed by upkeep before clearing", age: 1)
        try await save("copied again on the phone after clearing", age: 1)
        try await settle()
        await store.deleteItemById(id: try await row(removed)?.id ?? 0, isUpkeep: true)
        try await settle()
        try await expect(try await phoneClip(removed) != nil, "upkeep deleted a clip on the phone")

        _ = store.clearHistoryAndReset()
        try await save("copied after clearing", age: 0)
        _ = try await phoneCopies("copied on the phone after clearing", age: 0)
        // The clip of the phone reaches this Mac before the clearing is sent.
        try await exchange()
        // A few milliseconds later the phone copies an old clip again, and a few more later this Mac
        // sends the clearing before it hears of that.
        try await Task.sleep(for: .milliseconds(10))
        try await phoneCopies("copied again on the phone after clearing", age: 0)
        try await Task.sleep(for: .milliseconds(10))
        await runHistory()
        try await settle()
        let left: Set = ["copied after clearing", "copied on the phone after clearing", "copied again on the phone after clearing"]
        try await expect(try await phone.document(DocumentKey(.clip, removed))?.isAlive == false, "a clip that upkeep took is still on the phone after clearing")
        try await expect(try await phoneClips() == left, "the phone has \(try await phoneClips()) after clearing")
        try await expect(Set(try await historyTexts()) == left, "the history is \(try await historyTexts()) after clearing")
        try await expectQuiet("after clearing")
    }

    /// Which clips a clearing deletes does not depend on clocks: one that the phone stamped a minute
    /// ahead before the clearing goes too.
    func clearingWithAClockAhead() async throws {
        let text = "stamped ahead before clearing"
        let id = Self.id(text)
        try await phone.edit(at: Date().addingTimeInterval(60)) {
            try $0.write(
                Clip(id: id, content: .init(kind: .text, type: "public.utf8-plain-text", text: text, device: "phone"), used: Date()),
                copied: true)
        }
        try await settle()
        await store.deleteItemById(id: try await row(id)?.id ?? 0, isUpkeep: true)
        try await settle()
        try await expect(try await phoneClip(id) != nil, "upkeep deleted a clip on the phone")

        _ = store.clearHistoryAndReset()
        try await settle()
        try await expect(try await phone.document(DocumentKey(.clip, id))?.isAlive == false, "a clip stamped ahead is still on the phone after clearing")
        try await expectQuiet("after clearing with a clock ahead")
    }

    /// The deletes of a clearing are those of the clearing alone. A clip that the phone copies again
    /// after the clearing stays, also when this Mac has the copy before it sends the clearing. A clip
    /// that this Mac sent before the clearing and had not read back goes, and a delete after the
    /// clearing reaches the phone.
    func clearingWhileTheReplicaMovesOn() async throws {
        let again = try await save("copied again on the phone before this Mac sends the clearing", age: 1)
        try await settle()
        // The history sends a clip and is cleared before it reads it back from the replica.
        let unread = try await save("sent but not read back before clearing", age: 1)
        try await history.sendOutbox()
        try await exchange()
        try await expect(try await phoneClip(unread) != nil, "a clip that this Mac sent did not reach the phone")

        _ = store.clearHistoryAndReset()
        try await Task.sleep(for: .milliseconds(10))
        try await phoneCopies("copied again on the phone before this Mac sends the clearing", age: 0)
        let deleted = try await phoneCopies("copied on both after clearing and deleted here", age: 0)
        try await exchange()
        try await save("copied on both after clearing and deleted here", age: 0)
        await store.deleteItemById(id: try await row(deleted)?.id ?? 0)
        try await settle()
        try await expect(try await phoneClip(again) != nil, "a clip that the phone copied again after clearing is gone from the phone")
        try await expect(try await row(again) != nil, "a clip that the phone copied again after clearing is not in the history")
        try await expect(try await phone.document(DocumentKey(.clip, unread))?.isAlive == false, "a clip that was sent before clearing is still on the phone")
        try await expect(try await row(unread) == nil, "a clip that was sent before clearing came back")
        try await expect(try await phone.document(DocumentKey(.clip, deleted))?.isAlive == false, "a delete after clearing did not reach the phone")
        try await expectQuiet("after clearing while the replica moves on")
    }

    /// A history that is cleared after sync was switched on and before it met the replica clears the
    /// phone too, of everything that the replica has when the history meets it. What is copied after
    /// the clearing stays.
    func clearingBeforeJoining() async throws {
        database.stopSyncRecording()
        database.startSyncRecording {}
        try await phoneCopies("on the phone before clearing", age: 1)
        try await exchange()
        try await save("on this Mac before clearing", age: 1)
        _ = store.clearHistoryAndReset()
        try await save("copied after clearing before joining", age: 0)
        try await history.join()
        try await settle()
        try await phoneCopies("copied on the phone after joining", age: 0)
        try await settle()
        let left: Set = ["copied after clearing before joining", "copied on the phone after joining"]
        try await expect(try await phoneClips() == left, "the phone has \(try await phoneClips()) after clearing before joining")
        try await expect(Set(try await historyTexts()) == left, "the history is \(try await historyTexts()) after clearing before joining")
        try await expectQuiet("after clearing before joining")
    }
}
#endif
