// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import Testing

@testable import DeckSync

/// Deferral.tla over authenticated peers. No CloudKit entitlement or live account.
struct UploadDelayTests {
    private let room = Room()
    private let key = VaultKey()

    @Test func aQueuedUploadIsNotASaveAndDoesNotMaskProblems() {
        func status(previous: CloudStatus = .starting, documents: Int = 0, moving: Int = 0, waiting: Int = 0, full: Bool = false) -> CloudStatus {
            CloudLink.status(
                documents: documents, bytes: (moving, waiting), resealing: nil, documentsHaveNoRoom: full,
                originalsHaveNoRoom: false, queued: 2, previous: previous)
        }
        #expect(status() == .queued(2))
        #expect(status(moving: 400, waiting: 100) == .sending(0, bytes: 400, waiting: 100))
        #expect(status(waiting: 100) == .sending(0, waiting: 100))
        #expect(status(documents: 2) == .sending(2))
        #expect(status(full: true) == .problem(.storageFull))
        #expect(status(previous: .problem(.accountChanged)) == .problem(.accountChanged))
    }

    private func pair(_ path: CloudOriginals.Network, roster: [String] = ["mac", "phone"]) async throws -> (Device, Device) {
        let mac = try Device("mac", 1, in: room, ways: [.network], paired: key)
        let phone = try Device("phone", 2, in: room, model: .phone, ways: [.network], paired: key)
        try await mac.replica.adopt(Sealer(key: key))
        try await mac.replica.edit { editor in
            for id in roster { try editor.write(DeviceProfile(id: id, name: id, model: .mac, seen: Date())) }
        }
        for name in try await mac.replica.unsentNames(.now) {
            if let sent = try await mac.replica.outgoing(name) { try await mac.replica.confirm(sent, base: Data([1])) }
        }
        await mac.link.setCloudNetwork(path)
        try await mac.link.start()
        try await phone.link.start()
        try #require(try await eventually { try await phone.replica.documents(.device).count == roster.count })
        try #require(try await eventually { await (mac.link.isCaughtUp, phone.link.isCaughtUp) == (true, true) })
        return (mac, phone)
    }

    @Test(arguments: [CloudOriginals.Network.expensive, .constrained])
    func onlyThisVersionCanWaitAndNewCopiesDoNotExtendTheDeadline(_ path: CloudOriginals.Network) async throws {
        let (mac, phone) = try await pair(path)
        let before = ContinuousClock.now
        try await mac.copy(["first"])
        try #require(try await eventually { await mac.link.uploadDelay() != nil })
        let first = try #require(await mac.link.uploadDelay())
        #expect(first.count == 1)
        #expect(first.until > before && first.until <= .now + .seconds(30))
        try await mac.copy(["second"])
        try #require(try await eventually { await mac.link.uploadDelay()?.count == 2 })
        #expect(await mac.link.uploadDelay()?.until == first.until)
        #expect(await mac.link.uploadDelay(now: first.until) == nil)
        #expect(try await mac.replica.unsentNames(.now).count == 2)
        await room.pause(.network, true)
        try await mac.copy(["first"])
        #expect(await mac.link.uploadDelay() == nil)
        await room.pause(.network, false)
        try #require(try await eventually { await mac.link.uploadDelay() != nil })
        try await mac.delete("second")
        #expect(await mac.link.uploadDelay() == nil)
        await mac.link.stop()
        await phone.link.stop()
    }

    @Test func anUnreachableThirdDeviceNeedsTheCloud() async throws {
        let (mac, phone) = try await pair(.expensive, roster: ["mac", "phone", "tablet"])
        try await mac.copy(["text"])
        try #require(try await eventually { try await phone.texts.contains("text") })
        #expect(await mac.link.uploadDelay() == nil)
        // Make the Mac the tablet's only source, so both receipts come back to it.
        await room.setReach("phone", "tablet", .network, false)
        let tablet = try Device("tablet", 3, in: room, model: .tablet, ways: [.network], paired: key)
        try await tablet.link.start()
        try #require(try await eventually { await mac.link.uploadDelay() != nil })
        await phone.link.stop()
        try #require(try await eventually { await mac.link.peers["phone"] == nil })
        #expect(await mac.link.uploadDelay() == nil)
        await tablet.link.stop()
        await mac.link.stop()
    }

    @Test func cheapOrUnknownPathsAndOldReceiptsDoNotWait() async throws {
        let (mac, phone) = try await pair(.constrained)
        try await mac.copy(["text"])
        try #require(try await eventually { await mac.link.uploadDelay() != nil })
        for path: CloudOriginals.Network? in [.standard, nil, .offline, .expensive] {
            await mac.link.setCloudNetwork(path)
            #expect(await mac.link.uploadDelay() == nil)
        }
        await mac.link.stop()
        await phone.link.stop()
    }

    @Test(arguments: [true, false])
    func anOriginalNeedsVerificationAndAnAppCommit(hasDigest: Bool) async throws {
        let (mac, phone) = try await pair(.expensive)
        defer { try? FileManager.default.removeItem(at: phone.partials) }
        let bytes = Data(repeating: 3, count: 32_000)
        let layout = Clip.Blob(size: bytes.count, digest: hasDigest ? try Original.data(bytes).digest() : nil)
        let content = Clip.Content(kind: .image, type: "public.png", text: "", blob: layout)
        await mac.log.put(bytes, for: "picture")
        try await mac.replica.edit { try $0.write(Clip(id: "picture", content: content, used: .now), copied: true) }
        await mac.link.push()
        try #require(try await eventually { try await phone.replica.blob(of: "picture") != nil })
        #expect(await mac.link.uploadDelay() == nil)
        let file = try #require(try await phone.link.blob("picture"))
        #expect(try Data(contentsOf: file) == bytes)
        #expect(await mac.link.uploadDelay() == nil)
        await phone.link.originalStored("picture")
        if hasDigest {
            #expect(try await eventually { await mac.link.uploadDelay() != nil })
        } else {
            try await Task.sleep(for: .milliseconds(50))
            #expect(await mac.link.uploadDelay() == nil)
        }
        #expect(try await mac.replica.blobTasks().first?.done == 0)
        await mac.link.stop()
        await phone.link.stop()
    }
}
