// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import Testing

@testable import DeckSync

/// The phone of Spec/Relay.tla: several requests at once, an app that the system ends at any time, and
/// a person who comes and goes.
extension RelayTests {
    @Test func everyRequestThatLeftEndsOnThePhone() throws {
        for seed in 0..<2000 {
            var walk = try Walk(seed)
            for _ in 0..<100 { try walk.step() }
            try walk.settle()
        }
    }

    @Test func aLaunchBringsBackTheOpenRunsAndTellsNothingAgain() throws {
        var track = RelayTrack()
        track.ask("r", to: "mac", in: nil, sent: Date())
        let question = RelayApproval(id: "q", title: "Delete 3 Clips")
        let report = RelayReport(request: "r", revision: 5, chat: "c", question: question)
        let first = try hear(report, in: &track)
        #expect(first.question == question && first.isChanged)
        #expect(track.hear(report, from: "other", now: Date()) == nil)

        var again = try JSONDecoder().decode(RelayTrack.self, from: JSONEncoder().encode(track))
        #expect(again == track)
        #expect(again.runs["r"]?.card == "q" && again.runs["r"]?.chat == "c" && again.hasOpenRuns)
        let copy = try hear(report, in: &again)
        #expect(copy.isShown && copy.question == nil && !copy.isChanged)
        #expect(try !hear(RelayReport(request: "r", revision: 4), in: &again).isShown)
    }

    @Test func aStoppedRunKeepsItsEndAndHearsTheEndOfTheMac() throws {
        var track = RelayTrack()
        let now = Date()
        track.ask("r", to: "mac", in: "c", sent: now)
        _ = try hear(RelayReport(request: "r", revision: 1, question: RelayApproval(id: "q", title: "Delete")), in: &track)
        let stop = track.stop("r", from: "phone", now: now)
        #expect(stop?.body == .stop(request: "r") && stop?.to == "mac")
        #expect(track.runs["r"]?.state == .ended(.stopped) && track.runs["r"]?.isSettled == false)
        #expect(track.answer("r", .allow, from: "phone", now: now) == nil)
        #expect(track.stop("r", from: "phone", now: now) == nil)

        let words = try hear(RelayReport(request: "r", revision: 2), in: &track)
        #expect(words.isShown && words.end == nil && !words.isSettled)
        let end = try hear(RelayReport(request: "r", revision: 3, state: .done), in: &track)
        #expect(end.isSettled && end.end == nil && end.isChanged)
        #expect(track.runs["r"]?.state == .ended(.stopped) && track.outbox.isEmpty)
    }

    @Test func aRequestThatNeverLeftHasNoEndToWaitFor() {
        var track = RelayTrack()
        let now = Date()
        track.ask("r", to: "mac", in: nil, sent: now)
        track.couldNotSend("r")
        #expect(track.runs["r"]?.state == .unsent)
        track.ask("r", to: "mac", in: nil, sent: now)
        #expect(track.runs["r"]?.state == .waiting)
        track.couldNotSend("r")
        _ = track.stop("r", from: "phone", now: now)
        #expect(track.runs["r"]?.isSettled == true)
    }

    @Test func anAnswerCountsOnceAndOnlyWhileItsQuestionIsOpen() throws {
        var track = RelayTrack()
        let now = Date()
        track.ask("r", to: "mac", in: nil, sent: now)
        _ = try hear(RelayReport(request: "r", revision: 1, question: RelayApproval(id: "q1", title: "Delete")), in: &track)
        let answer = track.answer("r", .allowInChat, from: "phone", now: now)
        let permit = try #require(answer)
        #expect(permit.body == .permit(RelayPermit(request: "r", question: "q1", answer: .allowInChat)))
        #expect(track.runs["r"]?.card == nil && track.answer("r", .deny, from: "phone", now: now) == nil)
        #expect(track.pending(now: now) == [permit])
        #expect(track.pending(now: now + RelayLedger.patience + 1).isEmpty)

        // A report from before the answer arrived still shows the question.
        let before = try hear(RelayReport(request: "r", revision: 2, question: RelayApproval(id: "q1", title: "Delete")), in: &track)
        #expect(!before.isQuestionClosed && track.outbox == [permit])
        let next = try hear(RelayReport(request: "r", revision: 3, question: RelayApproval(id: "q2", title: "Move")), in: &track)
        #expect(next.isQuestionClosed && next.question?.id == "q2" && track.outbox.isEmpty)
        #expect(track.runs["r"]?.card == "q2")
        let end = try hear(RelayReport(request: "r", revision: 4, state: .failed, question: RelayApproval(id: "q2", title: "Move")), in: &track)
        #expect(end.isQuestionClosed && end.end == .failed && end.isSettled && track.runs["r"]?.card == nil)
        #expect(track.runs["r"]?.isUnread == true)
        track.markRead("r")
        #expect(track.runs["r"]?.isUnread == false)
    }

    @Test func presenceGoesToTheMacsThatAnswerAndItsNumberOnlyGrows() throws {
        var track = RelayTrack()
        let now = Date()
        track.ask("a", to: "mac1", in: nil, sent: now)
        track.ask("b", to: "mac2", in: nil, sent: now)
        track.ask("c", to: "mac2", in: nil, sent: now)
        _ = try hear(RelayReport(request: "a", revision: 1, state: .done), in: &track, from: "mac1")
        let away = track.presence(.away, from: "phone", now: now)
        #expect(away.map(\.to) == ["mac2"] && away.allSatisfy { $0.from == "phone" })

        // The clock went back, and the app was launched again.
        var again = try JSONDecoder().decode(RelayTrack.self, from: JSONEncoder().encode(track))
        let looking = again.presence(.looking, from: "phone", now: now - 3600)
        guard case .presence(let first) = away.first?.body, case .presence(let second) = looking.first?.body else {
            Issue.record("no presence")
            return
        }
        #expect(first.state == .away && second.state == .looking)
        #expect(second.isNewer(than: first) && !first.isNewer(than: second) && first.isNewer(than: nil))
        let message = try #require(looking.first)
        #expect(try JSONDecoder().decode(RelayMessage.self, from: JSONEncoder().encode(message)) == message)
    }

    @Test func runsWithoutNewsAreForgottenAfterADay() throws {
        var track = RelayTrack()
        let now = Date()
        track.ask("open", to: "mac", in: nil, sent: now)
        track.ask("over", to: "mac", in: nil, sent: now)
        track.ask("late", to: "mac", in: nil, sent: now)
        _ = try hear(RelayReport(request: "over", revision: 1, state: .done), in: &track)
        _ = track.stop("late", from: "phone", now: now)
        _ = track.hear(RelayReport(request: "late", revision: 1), from: "mac", now: now + 3600)
        #expect(track.sweep(now: now + RelayTrack.memory + 1) == ["open"])
        #expect(Set(track.runs.keys) == ["late"] && track.outbox.isEmpty)
        track.forget("late")
        #expect(track.runs.isEmpty && !track.hasOpenRuns)
    }

    private func hear(_ report: RelayReport, in track: inout RelayTrack, from mac: String = "mac") throws -> RelayTrack.Hearing {
        let hearing = track.hear(report, from: mac, now: Date())
        return try #require(hearing)
    }
}

/// A phone and a Mac that take the steps of Spec/Relay.tla in random order: the real track on the
/// phone and the real ledger on the Mac, and everything in between as messages that are never used up.
private struct Walk {
    static let (phone, mac) = ("phone", "mac")

    private struct Turn {
        var question: String?
        var asks = 0
    }

    private var dice: Dice
    private var now = Date(timeIntervalSince1970: 1_000_000)
    /// Every message that a channel took. Any of them can come again, at any time.
    private var box: [RelayMessage] = []

    // The phone
    private var track = RelayTrack()
    /// What is in the file of the app.
    private var file: Data
    /// Requests written down that no channel has taken yet. In memory only.
    private var outgoing: [RelayMessage] = []
    private var asked = 0
    /// Requests that a channel took.
    private var left: Set<String> = []
    private var forgotten: Set<String> = []
    /// Stopped before any channel took them. Nothing waits for their end.
    private var stoppedUnsent: Set<String> = []
    /// How often the person was told of each question.
    private var told: [String: Int] = [:]
    private var looking = true
    private var leaves = 0
    private var newestSaid: [String: RelayPresence] = [:]
    private var launches = 0

    // The Mac
    private var ledger = RelayLedger()
    private var turns: [String: Turn] = [:]
    private var starts: [String: Int] = [:]
    private var presence: RelayPresence?
    private var revision = 0

    init(_ seed: Int) throws {
        dice = Dice(seed)
        file = try JSONEncoder().encode(track)
    }

    mutating func step() throws {
        let (before, launchesBefore) = (track.runs, launches)
        switch dice.roll(17) {
        case 0 where asked < 3: try ask()
        case 1, 2: try send()
        case 3 where dice.chance(40): try stop()
        case 4: try answer()
        case 5: try postPending()
        case 6: try comeAndGo()
        case 7, 8, 9: try hearAny()
        case 10, 11: try macReceivesAny()
        case 12, 13: macWorks()
        case 14 where dice.chance(40): try restartPhone()
        case 15 where dice.chance(15): try restartMac()
        case 16: now += Double(dice.roll(400))
        default: break
        }
        for (request, run) in before {
            if case .ended = run.state { #expect(track.runs[request]?.state == run.state, "an end changed") }
            // The file has the revision of the last change only.
            if launches == launchesBefore, let now = track.runs[request] {
                #expect(now.revision ?? 0 >= run.revision ?? 0, "an older report counted")
            }
        }
        for (request, run) in track.runs where run.isSettled && turns[request] != nil {
            #expect(stoppedUnsent.contains(request), "\(request) counts as over while the Mac answers it")
        }
    }

    /// Everything arrives, and the Mac finishes what runs.
    mutating func settle() throws {
        try postPending()
        for message in box.shuffled(using: &dice) + box.shuffled(using: &dice) where message.to == Self.mac {
            try macReceives(message)
        }
        for request in turns.keys.sorted() {
            if let question = turns[request]?.question {
                _ = ledger.permits(RelayPermit(request: request, question: question, answer: .deny))
            }
            finish(request, .done)
        }
        for message in box.shuffled(using: &dice) where message.to == Self.phone { try hear(message) }

        for request in left.subtracting(forgotten) {
            let run = track.runs[request]
            #expect(run?.isOpen == false && run?.isSettled == true, "\(request) has no end on the phone: \(String(describing: run))")
        }
        #expect(starts.values.allSatisfy { $0 <= 1 }, "a request ran twice")
        if let said = newestSaid[Self.mac] { #expect(presence == said, "the Mac does not know the newest") }
        let swept = track.sweep(now: now + RelayTrack.memory + RelayLedger.patience + 1)
        #expect(Set(swept).isDisjoint(with: left.subtracting(forgotten)) && !track.hasOpenRuns)
    }

    // MARK: - The phone

    private mutating func save() throws { file = try JSONEncoder().encode(track) }

    private mutating func ask() throws {
        asked += 1
        let message = RelayMessage(id: "r\(asked)", from: Self.phone, to: Self.mac, sent: now, body: .ask(RelayQuestion(text: "?")))
        track.ask(message.id, to: Self.mac, in: nil, sent: now)
        try save()
        outgoing.append(message)
    }

    /// Both channels fail now and then, and iCloud may have saved the message all the same.
    private mutating func send() throws {
        guard !outgoing.isEmpty else { return }
        let index = dice.roll(outgoing.count)
        let message = outgoing[index]
        if track.runs[message.id]?.state == .unsent {
            guard now.timeIntervalSince(message.sent) <= RelayLedger.patience else {
                // Try Again makes a new request.
                track.forget(message.id)
                forgotten.insert(message.id)
                outgoing.remove(at: index)
                return try save()
            }
            track.ask(message.id, to: Self.mac, in: nil, sent: message.sent)
            try save()
        }
        if dice.chance(75) {
            outgoing.remove(at: index)
        } else {
            track.couldNotSend(message.id)
            try save()
            guard dice.chance(20) else { return }
        }
        box.append(message)
        left.insert(message.id)
    }

    private mutating func someRequest() -> String? {
        guard asked > 0 else { return nil }
        return "r\(1 + dice.roll(asked))"
    }

    private mutating func stop() throws {
        guard let request = someRequest() else { return }
        if track.runs[request]?.state == .unsent { stoppedUnsent.insert(request) }
        guard let message = track.stop(request, from: Self.phone, now: now) else { return }
        try save()
        if dice.chance(60) { try post(message) }
    }

    /// The person answers the card, and only the card.
    private mutating func answer() throws {
        guard let request = someRequest() else { return }
        let card = track.runs[request]?.card
        let message = track.answer(request, dice.chance(50) ? .allow : .deny, from: Self.phone, now: now)
        guard let message else {
            #expect(card == nil, "the card was not answered")
            return
        }
        guard case .permit(let permit) = message.body else {
            Issue.record("not a permit")
            return
        }
        #expect(permit.question == card && permit.request == request)
        try save()
        if dice.chance(60) { try post(message) }
    }

    private mutating func post(_ message: RelayMessage) throws {
        box.append(message)
        track.posted(message.id)
        try save()
    }

    private mutating func postPending() throws {
        for message in track.pending(now: now) { try post(message) }
    }

    private mutating func comeAndGo() throws {
        guard looking ? leaves < 2 : true else { return }
        if looking { leaves += 1 }
        looking.toggle()
        let messages = track.presence(looking ? .looking : .away, from: Self.phone, now: now)
        try save()
        for message in messages {
            guard case .presence(let said) = message.body else { continue }
            newestSaid[message.to] = said
            box.append(message)
        }
    }

    private mutating func hearAny() throws {
        let reports = box.filter { $0.to == Self.phone }
        guard !reports.isEmpty else { return }
        try hear(reports[dice.roll(reports.count)])
        // Right after a report is the worst time for the app to end.
        if dice.chance(10) { try restartPhone() }
    }

    private mutating func hear(_ message: RelayMessage) throws {
        guard case .report(let report) = message.body else { return }
        #expect(track.hear(report, from: "another Mac", now: now) == nil)
        guard let hearing = track.hear(report, from: message.from, now: now) else { return }
        if let question = hearing.question {
            #expect(question == report.question)
            told[question.id, default: 0] += 1
            #expect(told[question.id] == 1, "the person was told of \(question.id) again")
        }
        if hearing.isChanged { try save() }
    }

    /// The system ends the app. It starts again from its file, in the background.
    private mutating func restartPhone() throws {
        track = try JSONDecoder().decode(RelayTrack.self, from: file)
        launches += 1
        outgoing = []
        looking = false
        try postPending()
    }

    // MARK: - The Mac

    private mutating func macReceivesAny() throws {
        let messages = box.filter { $0.to == Self.mac }
        guard !messages.isEmpty else { return }
        try macReceives(messages[dice.roll(messages.count)])
    }

    private mutating func macReceives(_ message: RelayMessage) throws {
        switch message.body {
        case .ask:
            switch ledger.accept(message.id, sent: message.sent, now: now) {
            case .start:
                turns[message.id] = Turn()
                starts[message.id, default: 0] += 1
                report(message.id, .running)
            case .end(let state): report(message.id, state)
            case .ignore: break
            }
        case .stop(let request):
            guard case .end(let state) = ledger.stop(request, now: now) else { return }
            if turns[request] != nil { finish(request, state) } else { report(request, state) }
        case .permit(let permit):
            guard ledger.permits(permit) else { return }
            #expect(turns[permit.request]?.question == permit.question)
            turns[permit.request]?.question = nil
            report(permit.request, .running)
        case .presence(let said):
            if said.isNewer(than: presence) { presence = said }
        case .open, .report, .desk:
            break
        }
    }

    /// A question goes out also while nobody looks. Words alone wait until somebody does.
    private mutating func macWorks() {
        guard let request = turns.keys.sorted().randomElement(using: &dice), var turn = turns[request] else { return }
        switch dice.roll(5) {
        case 0...1 where turn.question == nil && turn.asks < 2:
            turn.asks += 1
            turn.question = "\(request).q\(turn.asks)"
            ledger.ask(turn.question!, in: request)
            turns[request] = turn
            report(request, .running)
        case 2 where turn.question != nil:
            _ = ledger.permits(RelayPermit(request: request, question: turn.question!, answer: .deny))
            turns[request]?.question = nil
            report(request, .running)
        case 3 where turn.question == nil:
            finish(request, .done)
        default:
            if presence?.state != .away { report(request, .running) }
        }
    }

    private mutating func finish(_ request: String, _ state: RelayReport.State) {
        ledger.finish(request, state, now: now)
        turns[request] = nil
        report(request, state)
    }

    private mutating func report(_ request: String, _ state: RelayReport.State) {
        revision += 1
        let question = turns[request]?.question.map { RelayApproval(id: $0, title: "Delete") }
        let report = RelayReport(request: request, revision: revision, state: state, question: state.isFinal ? nil : question)
        box.append(RelayMessage(from: Self.mac, to: Self.phone, sent: now, body: .report(report)))
    }

    /// Its ledger survives. What it knew of the phone does not.
    private mutating func restartMac() throws {
        ledger = try JSONDecoder().decode(RelayLedger.self, from: JSONEncoder().encode(ledger))
        turns = [:]
        presence = nil
        for request in ledger.recover(now: now) { report(request, .failed) }
    }
}

