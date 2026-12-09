// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import Testing

@testable import DeckSync

/// The properties of Spec/Relay.tla on the real ledger and track, with messages that come twice, late
/// and in any order, a Mac that crashes, and a phone whose app the system ends.
struct RelayTests {
    @Test func requestsRunAtMostOnceAndAlwaysEnd() {
        for seed in 0..<3000 {
            var dice = Dice(seed)
            var ledger = RelayLedger()
            var now = Date(timeIntervalSince1970: 1_000_000)
            let sent = now
            var runs = 0
            var isRunning = false
            var question: String?
            var asked = 0
            var allowed: Set<String> = []
            var ends: [RelayReport.State] = []
            for _ in 0..<40 {
                switch dice.roll(8) {
                case 0, 1:
                    switch ledger.accept("r", sent: sent, now: now) {
                    case .start:
                        #expect(now.timeIntervalSince(sent) <= RelayLedger.patience)
                        runs += 1
                        isRunning = true
                    case .end(let state): ends.append(state)
                    case .ignore: break
                    }
                case 2: now += Double(dice.roll(400))
                case 3 where isRunning && question == nil:
                    asked += 1
                    question = "q\(asked)"
                    ledger.ask("q\(asked)", in: "r")
                case 4:
                    let id = "q\(1 + dice.roll(max(asked, 1)))"
                    if ledger.permits(RelayPermit(request: "r", question: id, answer: .allow)) {
                        #expect(isRunning && id == question && !allowed.contains(id))
                        allowed.insert(id)
                        question = nil
                    }
                case 5 where dice.chance(30):
                    if case .end(let state) = ledger.stop("r", now: now) {
                        ends.append(state)
                        ledger.finish("r", state, now: now)
                        isRunning = false
                        question = nil
                    }
                case 6 where isRunning && question == nil:
                    ledger.finish("r", .done, now: now)
                    ends.append(.done)
                    isRunning = false
                case 7 where dice.chance(20):
                    let copy = try! JSONDecoder().decode(RelayLedger.self, from: JSONEncoder().encode(ledger))
                    ledger = copy
                    let interrupted = ledger.recover(now: now)
                    #expect(interrupted == (isRunning ? ["r"] : []))
                    if isRunning { ends.append(.failed) }
                    isRunning = false
                    question = nil
                default: break
                }
            }
            #expect(runs <= 1, "seed \(seed)")
            #expect(ends.count <= 1, "seed \(seed): \(ends)")
            #expect(isRunning || runs == 0 || ends.count == 1, "seed \(seed)")
        }
    }

    @Test func thePhoneShowsTheNewestReportAndKeepsTheEnd() {
        var view = RelayView()
        func expect(_ result: Bool, _ wanted: Bool) { #expect(result == wanted) }
        expect(view.see(RelayReport(request: "r", revision: 2)), true)
        expect(view.see(RelayReport(request: "r", revision: 1)), false)
        expect(view.see(RelayReport(request: "r", revision: 3, state: .done)), true)
        expect(view.see(RelayReport(request: "r", revision: 4, state: .running)), false)
        #expect(view.report?.state == .done)
    }

    @Test func messagesSurviveTheWayAndComeOnce() throws {
        let report = RelayReport(
            request: "r", revision: 1, entries: [RelayEntry(id: "1", role: .assistant, text: "你好")],
            question: RelayApproval(id: "q", title: "Delete", lines: [.init(kind: .removed, text: "a")], destroys: true))
        let message = RelayMessage(from: "mac", to: "phone", body: .report(report))
        #expect(try JSONDecoder().decode(RelayMessage.self, from: JSONEncoder().encode(message)) == message)
        var filter = RelayFilter()
        let first = filter.isNew(message)
        let second = filter.isNew(RelayMessage(from: "mac", to: "phone", body: .report(report)))
        #expect(first && !second)
    }

    /// iCloud could give an old message a new date. By then the ledger must still know the request.
    @Test func theLedgerRemembersLongerThanADateCanLie() {
        #expect(CloudRelay.dateTolerance + RelayLedger.patience < RelayLedger.memory)
    }

    /// Whoever receives a message says when it was sent. The clock of the phone does not count.
    @Test(arguments: [-3600.0, -660, 660, 3600])
    func aWrongClockOnThePhoneDecidesNothing(error: TimeInterval) {
        let now = Date()
        var ledger = RelayLedger()
        let fresh = RelayMessage(id: "fresh", from: "phone", to: "mac", sent: now + error, body: .stop(request: "")).sent(at: now)
        let late = RelayMessage(id: "late", from: "phone", to: "mac", sent: now + error, body: .stop(request: "")).sent(at: now - 900)
        let (first, second) = (ledger.accept(fresh.id, sent: fresh.sent, now: now), ledger.accept(late.id, sent: late.sent, now: now))
        #expect(first == .start)
        #expect(second == .end(.expired))
    }
}
