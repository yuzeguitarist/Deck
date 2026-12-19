// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import Testing

@testable import DeckSync

struct LiveCopiesTests {
    private func copies() async throws -> [Replica.Change] {
        let replica = try Replica(path: ":memory:", device: 1)
        return try await replica.edit { editor in
            for n in 0..<24 {
                let text = n == 0 ? String(repeating: "x", count: 3600) : "copy"
                let content = Clip.Content(kind: .text, type: "public.utf8-plain-text", text: text)
                try editor.write(Clip(id: "\(n)", content: content, used: .now), copied: true)
            }
        }
    }

    @Test func aHealthyRouteLearnsWithoutSendingAnythingExtra() async throws {
        let changes = try await copies()
        var live = LiveCopies()
        let now = ContinuousClock.now
        let small = changes[1]
        let version = Replica.digest(small.key, small.after)
        for i in 0..<5 {
            live.watch([small], now: now)
            let due = try #require(live.next)
            if i == 0 { #expect(due == now + .milliseconds(650)) }
            live.received([version], now: now + .milliseconds(20))
            #expect(live.next == nil)
        }
        live.watch([changes[0]], now: now)
        let largeDue = try #require(live.next)
        live.watch([small], now: now + .milliseconds(1))
        let smallDue = try #require(live.next)
        #expect(smallDue >= now + .milliseconds(180) && smallDue < now + .milliseconds(300))
        #expect(smallDue < largeDue)
        #expect(live.takeDue(at: smallDue).map(\.0) == [small.key])
        #expect(live.takeDue(at: largeDue).map(\.0) == [changes[0].key])
        #expect(live.takeDue(at: largeDue).isEmpty)
    }

    @Test func jitterGivesMoreTimeButRepeatedMissesFavorTheBackup() async throws {
        let changes = try await copies()
        var live = LiveCopies()
        let start = ContinuousClock.now
        for (i, ms) in [120, 400, 180, 540, 350].enumerated() {
            let change = changes[i + 1]
            let sent = start + .seconds(2 * i)
            let arrival = sent + .milliseconds(ms)
            live.watch([change], now: sent)
            _ = live.takeDue(at: arrival)
            live.received([Replica.digest(change.key, change.after)], now: arrival)
        }
        let slow = live.patience(bytes: 159)
        #expect(slow > .milliseconds(650))
        #expect(slow <= .milliseconds(1400))
        for i in 5..<10 {
            let sent = start + .seconds(2 * i)
            live.watch([changes[i + 1]], now: sent)
            #expect(live.takeDue(at: sent + .seconds(2)).count == 1)
        }
        let afterMisses = live.patience(bytes: 159)
        #expect(afterMisses < slow)
        live.received([Replica.digest(changes[10].key, changes[10].after)], now: start + .seconds(21))
        #expect(live.patience(bytes: 159) == afterMisses)
    }

    @Test func aSlowerReturnPathDoesNotNeedBluetoothForEveryCopy() async throws {
        let changes = try await copies()
        var link = LiveCopies()
        let start = ContinuousClock.now
        var backups = 0
        for i in 1...13 {
            let change = changes[i]
            let sent = start + .seconds(2 * i)
            let arrival = sent + .milliseconds(i <= 5 ? 20 : 320)
            link.watch([change], now: sent)
            let due = try #require(link.next)
            if due < arrival {
                backups += link.takeDue(at: due).count
                #expect(link.next == nil)
                #expect(link.takeDue(at: arrival).isEmpty)
            }
            link.received([Replica.digest(change.key, change.after)], now: arrival)
        }
        #expect(backups == 1)
    }

    @Test func burstsAreBoundedAndStaleReceiptsDoNotPostponeDelivery() async throws {
        let changes = try await copies()
        var live = LiveCopies()
        let now = ContinuousClock.now
        live.watch(changes, now: now)
        let due = try #require(live.next)
        live.received([Replica.digest(changes[0].key, changes[0].after)], now: now + .milliseconds(100))
        #expect(live.next == due)
        #expect(live.takeDue(at: now + .seconds(2)).count == LiveCopies.limit)
    }
}
