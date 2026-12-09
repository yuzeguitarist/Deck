// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

public import Foundation

/// What the phone has written down about the requests that it sent: which Mac answers, how far each
/// one is, and which question the person was told of. It holds ids and answers, never words.
///
/// The phone follows several requests at once, and the system can end the app at any time. So the app
/// writes the track to its file before a message leaves, when a channel took it, and after a report
/// that changes it, and reads it after a launch. The steps are those of the phone in Spec/Relay.tla.
public struct RelayTrack: Codable, Equatable, Sendable {
    /// How long a run stays without news: as long as messages stay in iCloud.
    public static let memory: TimeInterval = 24 * 3600

    public struct Run: Codable, Equatable, Sendable {
        public enum State: Codable, Equatable, Sendable {
            /// Written down, and no channel has said yet whether it took the request. When the app
            /// ends meanwhile, nobody knows whether it left: after a launch it is `unsent`.
            case sending
            /// A channel took the request, and no report came yet.
            case waiting
            /// No channel is known to have taken the request. It may have arrived all the same.
            case unsent
            case running
            /// Later reports do not change it.
            case ended(RelayReport.State)
        }

        /// The Mac that answers. Only its reports count.
        public let mac: String
        /// When the phone made the request. Try Again sends it again only within `RelayLedger.patience`.
        public let sent: Date
        /// The chat on the Mac, once a report names it.
        public internal(set) var chat: String?
        public internal(set) var state: State
        /// The revision of the newest report, nil before the first.
        public internal(set) var revision: Int?
        /// The open question of the newest report. The person was told of it.
        public internal(set) var question: String?
        /// The question that the person answered.
        public internal(set) var answered: String?
        /// The Mac reported the end. After a Stop that comes later than the end the person sees.
        public internal(set) var isSettled = false
        /// It ended by a report, and the person has not seen that yet.
        public internal(set) var isUnread = false
        /// When the phone sent it or last heard of it.
        public internal(set) var heard: Date

        public var isOpen: Bool {
            if case .ended = state { false } else { true }
        }

        /// The question that waits for the person.
        public var card: String? { isOpen && question != answered ? question : nil }
    }

    public private(set) var runs: [String: Run] = [:]
    /// Stops, answers and the newest messages about presence that no channel has taken yet.
    public private(set) var outbox: [RelayMessage] = []
    /// The number of the newest message about presence.
    private var said = 0
    /// What the newest one said. A Mac that heard none believes that somebody looks.
    private var says = RelayPresence.State.looking
    /// The Macs that may believe that nobody looks: they were told so, and no channel has taken a newer
    /// message that somebody looks.
    private var away: Set<String> = []

    public init() {}

    /// PhoneCrash in Spec/Relay.tla: the track is read after a launch. What the app was sending when it
    /// ended may have left or not, so it is unsent, and Try Again sends it with the same id.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        runs = try container.decode([String: Run].self, forKey: .runs)
        outbox = try container.decode([RelayMessage].self, forKey: .outbox)
        said = try container.decode(Int.self, forKey: .said)
        says = try container.decodeIfPresent(RelayPresence.State.self, forKey: .says) ?? .looking
        away = try container.decode(Set<String>.self, forKey: .away)
        for (request, run) in runs where run.state == .sending { runs[request]?.state = .unsent }
    }

    public var hasOpenRuns: Bool { runs.values.contains(where: \.isOpen) }

    // MARK: - What the person does

    /// Ask and Retry in Spec/Relay.tla: writes the request down before it leaves. Try Again with the
    /// same id takes up a request that was not sent.
    public mutating func ask(_ request: String, to mac: String, in chat: String?, sent: Date) {
        guard let run = runs[request] else {
            runs[request] = Run(mac: mac, sent: sent, chat: chat, state: .sending, heard: sent)
            return
        }
        if run.state == .unsent { runs[request]?.state = .sending }
    }

    /// Send in Spec/Relay.tla: a channel took the request.
    public mutating func sent(_ request: String) {
        if runs[request]?.state == .sending { runs[request]?.state = .waiting }
    }

    /// Fail in Spec/Relay.tla: neither channel took the request.
    public mutating func couldNotSend(_ request: String) {
        if runs[request]?.state == .sending { runs[request]?.state = .unsent }
    }

    /// Ends the run at once for the person. The Mac goes on until the message arrives, so it is posted
    /// until a channel takes it, see `posted(_:)`. The run is settled when the Mac reports the end,
    /// which it does also for a request that never arrived.
    /// - Returns: The message, or nil when the run is not open.
    public mutating func stop(_ request: String, from device: String, now: Date) -> RelayMessage? {
        guard var run = runs[request], run.isOpen else { return nil }
        run.state = .ended(.stopped)
        run.question = nil
        runs[request] = run
        outbox.removeAll { $0.request == request }
        return post(RelayMessage(from: device, to: run.mac, sent: now, body: .stop(request: request)))
    }

    /// Answers the question on the card, and no other.
    /// - Returns: The message, or nil when no question waits.
    public mutating func answer(_ request: String, _ answer: RelayPermit.Answer, from device: String, now: Date) -> RelayMessage? {
        guard let run = runs[request], let question = run.card else { return nil }
        runs[request]?.answered = question
        let permit = RelayPermit(request: request, question: question, answer: answer)
        return post(RelayMessage(from: device, to: run.mac, sent: now, body: .permit(permit)))
    }

    private mutating func post(_ message: RelayMessage) -> RelayMessage {
        outbox.append(message)
        return message
    }

    /// A channel took the message. Post in Spec/Relay.tla: only now is a Mac sure to hear that somebody
    /// looks. A message about presence that a newer one replaced changes nothing.
    public mutating func posted(_ message: RelayMessage.ID) {
        guard let index = outbox.firstIndex(where: { $0.id == message }) else { return }
        let taken = outbox.remove(at: index)
        if case .presence(let said) = taken.body, said.state == .looking { away.remove(taken.to) }
    }

    /// The messages of the outbox that are still sent, for example again after a launch: an answer while
    /// the Mac waits for one, `RelayLedger.patience`, and a stop and the newest message about presence
    /// until a channel takes them. Only the end that the Mac reports settles a run, also one that was not
    /// sent, and it may need the stop.
    public func pending(now: Date) -> [RelayMessage] {
        outbox.filter { !$0.isTooLate(now: now) }
    }

    /// Leave and Return in Spec/Relay.tla: tells whether somebody looks to each Mac that may still answer
    /// a request and to each one that the message before has not reached yet, and that somebody looks
    /// also to each Mac that may believe that nobody does. A Mac believes only these messages. They wait
    /// in the outbox until a channel takes them, see `posted(_:)`, and each takes the place of the one
    /// before. Write the track before they leave, because the number has to grow also across launches.
    public mutating func presence(_ state: RelayPresence.State, from device: String, now: Date) -> [RelayMessage] {
        // The clock keeps the number growing if the file was lost.
        said = max(said + 1, Int(now.timeIntervalSince1970 * 1000))
        says = state
        let presence = RelayPresence(state, number: said)
        var macs = Set(runs.values.filter { !$0.isSettled }.map(\.mac)).union(outbox.filter(\.isPresence).map(\.to))
        switch state {
        case .away: away.formUnion(macs)
        case .looking: macs.formUnion(away)
        }
        outbox.removeAll(where: \.isPresence)
        let messages = macs.sorted().map { RelayMessage(from: device, to: $0, sent: now, body: .presence(presence)) }
        outbox += messages
        return messages
    }

    /// Wake in Spec/Relay.tla: call it after a launch, before `pending(now:)`. When the newest message
    /// said that somebody looks, the app ended while somebody did, and the Macs hear now that nobody
    /// does. A launch in front says that somebody looks right after.
    public mutating func wake(from device: String, now: Date) -> [RelayMessage] {
        says == .looking ? presence(.away, from: device, now: now) : []
    }

    /// Whether a Mac may believe that nobody looks: it was told so, and no channel has taken a newer
    /// message that somebody looks. Before a request goes to it while somebody looks, say that again.
    public func mayThinkNobodyLooks(_ mac: String) -> Bool {
        away.contains(mac)
    }

    /// The person saw how the run ended.
    public mutating func markRead(_ request: String) {
        runs[request]?.isUnread = false
    }

    /// Takes a run out, for example when Try Again sends its question again as a new request.
    public mutating func forget(_ request: String) {
        runs[request] = nil
        outbox.removeAll { $0.request == request }
    }

    /// Forgets runs without news for longer than `memory`, and messages that are too late to count.
    /// - Returns: The runs among them that were open. Their chats show what the Mac saved.
    public mutating func sweep(now: Date) -> [String] {
        let old = runs.filter { now.timeIntervalSince($0.value.heard) > Self.memory }
        for request in old.keys { runs[request] = nil }
        outbox.removeAll { message in
            guard !message.isPresence else { return false }
            guard let request = message.request, runs[request] != nil else { return true }
            return message.isTooLate(now: now)
        }
        return old.filter { $0.value.isOpen }.map(\.key).sorted()
    }

    // MARK: - What the Mac says

    /// What a report means for the phone.
    public struct Hearing: Equatable, Sendable {
        /// Show its words. False for an older copy. A copy of the newest one is shown again, because
        /// after a launch the words have to come again.
        public var isShown = false
        /// A question that the person has not been told of: show the card, or post a notification.
        public var question: RelayApproval?
        /// The question that was open is closed: take its notification away.
        public var isQuestionClosed = false
        /// The run ends with this report, and this is the end the person sees.
        public var end: RelayReport.State?
        /// The Mac reported the end. What waits for it in the chat can go now.
        public var isSettled = false
        /// Write the track to its file.
        public var isChanged = false

        public init() {}
    }

    /// See and Hear in Spec/Relay.tla. Reports come twice, late and in any order.
    /// - Returns: nil when the report is not about a request of this track, or not from its Mac.
    public mutating func hear(_ report: RelayReport, from mac: String, now: Date) -> Hearing? {
        guard var run = runs[report.request], run.mac == mac else { return nil }
        var hearing = Hearing()
        if let revision = run.revision, report.revision < revision { return hearing }
        hearing.isShown = true
        guard report.revision != run.revision else { return hearing }
        let (before, waiting) = (run, outbox)
        run.revision = report.revision
        run.heard = now
        if run.chat == nil { run.chat = report.chat }
        if run.isOpen {
            let question = report.state.isFinal ? nil : report.question
            // A question that went does not come back in a newer report, so each one is told once.
            if question?.id != run.question {
                hearing.isQuestionClosed = run.question != nil
                hearing.question = question
                run.question = question?.id
            }
            if report.state.isFinal {
                (run.state, run.isSettled, run.isUnread) = (.ended(report.state), true, true)
                (hearing.end, hearing.isSettled) = (report.state, true)
            } else {
                run.state = .running
            }
        } else if report.state.isFinal, !run.isSettled {
            run.isSettled = true
            hearing.isSettled = true
        }
        // What the Mac would not count any more.
        outbox.removeAll { message in
            switch message.body {
            case .stop(let request): request == report.request && report.state.isFinal
            case .permit(let permit): permit.request == report.request && permit.question != run.question
            default: false
            }
        }
        runs[report.request] = run
        var unchanged = before
        (unchanged.revision, unchanged.heard) = (run.revision, run.heard)
        hearing.isChanged = run != unchanged || outbox != waiting
        return hearing
    }
}

private extension RelayMessage {
    /// The request that a stop or an answer is about.
    var request: String? {
        switch body {
        case .stop(let request): request
        case .permit(let permit): permit.request
        default: nil
        }
    }

    var isPresence: Bool {
        if case .presence = body { true } else { false }
    }

    /// An answer that the Mac would not take any more. A stop counts at any time.
    func isTooLate(now: Date) -> Bool {
        guard case .permit = body else { return false }
        return now.timeIntervalSince(sent) > RelayLedger.patience
    }
}
