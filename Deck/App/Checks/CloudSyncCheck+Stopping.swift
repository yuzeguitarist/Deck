// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#if DEBUG
import DeckSync
import Foundation
import os

// A link stops while it writes, as when the history moves to another folder.
extension CloudSyncCheck {
    func removeWhileNearbyIsOff(_ phone: NearbyLink) async throws {
        let service = CloudSyncService.shared
        service.showCode()
        try await eventually("a second pairing code") { service.pairingCode != nil }
        guard let code = service.pairingCode else { return }
        _ = try await phone.join(code)
        try await eventually("the phone joins again") { service.nearbyDevices["phone"] != nil }

        // Keep the replica open as in iCloud-only mode, without signing in to iCloud.
        service.show(.off, devices: service.devices, isCloudOn: true)
        service.setNearbyOn(false)
        await service.settle()
        try await expect(service.debugNearby == nil && service.isPaired, "the offline pairing is missing")
        try await expect(await service.isPaired(with: "phone"), "the removal warning missed the offline pairing")
        try await service.remove("phone")
        try await expect(try !NearbyLink.hasPairing(in: DeviceSecrets.store), "the offline pairing was left on disk")
        service.setNearbyOn(true)
        await service.settle()
        service.show(.off, devices: service.devices, isCloudOn: false)
        try await expect(try await service.debugNearby?.isPaired == false, "the removed pairing came back")
    }

    /// A link that is stopped while it writes into its replica records nothing of it as done: it removes nothing
    /// from the outbox, does not mark the history as read, and does not forget a tag that the person removed. The
    /// link after it does all of that.
    func stoppingWhileWriting() async throws {
        // The link to stop while the replica stores its next change.
        let stopping = OSAllocatedUnfairLock<HistoryLink?>(initialState: nil)
        let replica = try Replica(path: ":memory:", device: 1, committed: { _ in
            guard let link = stopping.withLock({ link in defer { link = nil }; return link }) else { return }
            let stopped = DispatchSemaphore(value: 0)
            Task {
                await link.stop()
                stopped.signal()
            }
            stopped.wait()
        })
        let identity = try await ReplicaFile.identity(of: replica)
        func link(stoppedWhileWriting: Bool) -> HistoryLink {
            let link = HistoryLink(replica: replica, identity: identity, device: "mac")
            if stoppedWhileWriting { stopping.withLock { $0 = link } }
            return link
        }

        try await link(stoppedWhileWriting: false).join()
        _ = try? await link(stoppedWhileWriting: true).readHistory()
        try await expect(try await !database.syncPlace().isComplete, "a link that was stopped while it wrote marked the history as read")

        let id = try await save("sent while the link stops", age: 0)
        try? await link(stoppedWhileWriting: true).sendOutbox()
        try await expect(try await outbox().contains { $0.uniqueId == id }, "a link that was stopped while it wrote emptied the outbox")

        DeckViewModel.shared.addTag(name: "Removed while the link stops", color: DeckTag.colorPalette[3])
        try await link(stoppedWhileWriting: false).reconcileTags()
        guard let tag = DeckUserDefaults.userTags.first(where: { $0.name == "Removed while the link stops" }),
              let global = DeckUserDefaults.tagIdentities.global(for: tag.id) else { throw Failure(description: "a tag is missing") }
        DeckViewModel.shared.removeTag(tag)
        try? await link(stoppedWhileWriting: true).reconcileTags()
        try await expect(DeckUserDefaults.tagIdentities.removed.contains(global), "a link that was stopped while it wrote forgot a removed tag")

        await link(stoppedWhileWriting: false).run()
        try await expect(try await database.syncPlace().isComplete, "the next link did not read the history")
        try await expect(try await outbox().isEmpty, "the next link left the outbox")
        try await expect(try await replica.document(DocumentKey(.clip, id))?.isAlive == true, "the next link did not send a clip")
        try await expect(try await replica.document(DocumentKey(.tag, global))?.isAlive == false, "the next link did not delete a tag")
    }
}
#endif
