// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import Testing

@testable import DeckSync

/// The properties of Spec/Relay.tla on the real ledger and track, with messages that come twice, late
/// and in any order, a Mac that crashes, and a phone whose app the system ends.
struct RelayTests {
    @Test func effortTravelsWithTheQuestion() throws {
        var model = RelayModel(provider: "p", model: "m", name: "M", providerName: "P")
        for value in [nil, "", "high"] as [String?] {
            model.requestedEffort = value
            let question = RelayQuestion(text: "?", model: model)
            let data = try JSONEncoder().encode(question)
            let decoded = try JSONDecoder().decode(RelayQuestion.self, from: data)
            #expect(decoded.model?.requestedEffort == value)
        }
    }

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

    /// Whoever receives a message says when it was sent. A clock of the phone that is ahead does not
    /// count, and one that is behind makes a request older, never younger.
    @Test(arguments: [-3600.0, -660, 660, 3600])
    func aWrongClockOnThePhoneNeverMakesARequestYounger(error: TimeInterval) {
        let now = Date()
        var ledger = RelayLedger()
        let fresh = RelayMessage(id: "fresh", from: "phone", to: "mac", sent: now + error, body: .stop(request: "")).received(at: now)
        let late = RelayMessage(id: "late", from: "phone", to: "mac", sent: now + error, body: .stop(request: "")).received(at: now - 900)
        let (first, second) = (ledger.accept(fresh.id, sent: fresh.sent, now: now), ledger.accept(late.id, sent: late.sent, now: now))
        #expect(first == (error > 0 ? .start : .end(.expired)))
        #expect(second == .end(.expired))
    }

    /// Relay-bug-channel-dates: Try Again sends the request again nine minutes after the person asked,
    /// and the channel dates that copy by when it left. It is as old as the request all the same, so a
    /// Mac that wakes up two minutes later does not start it.
    @Test func aRequestThatIsTriedAgainIsAsOldAsWhenThePersonAsked() {
        let asked = Date()
        var (track, ledger) = (RelayTrack(), RelayLedger())
        let request = RelayMessage(id: "r", from: "phone", to: "mac", sent: asked, body: .ask(RelayQuestion(text: "?")))
        track.ask(request.id, to: "mac", in: nil, sent: request.sent)
        track.couldNotSend(request.id)
        track.ask(request.id, to: "mac", in: nil, sent: request.sent)
        track.sent(request.id)
        let copy = request.received(at: asked + 540)
        #expect(copy.sent == asked && track.runs["r"]?.sent == asked)
        #expect(ledger.accept(copy.id, sent: copy.sent, now: asked + 660) == .end(.expired))
        // In iCloud the copy that Try Again sends finds the first one, and does not save it again.
        #expect(CloudRelay.savePolicy(of: request) == .ifServerRecordUnchanged)
        let report = RelayMessage(from: "mac", to: "phone", body: .report(RelayReport(request: "r")))
        #expect(CloudRelay.savePolicy(of: report) == .allKeys)
    }
}
