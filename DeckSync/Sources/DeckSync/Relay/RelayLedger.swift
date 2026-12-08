// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

public import Foundation

/// What the Mac has written down about requests from phones. A request runs at most once,
/// never long after it was sent, and an answer counts only for the question it was given to.
/// The steps are those of Spec/Relay.tla.
public struct RelayLedger: Codable, Equatable, Sendable {
    /// How long a request may be under way. A Mac that wakes up later leaves it alone.
    public static let patience: TimeInterval = 10 * 60
    /// Longer than the date of a message can be wrong. See `CloudRelay`.
    static let memory: TimeInterval = 3 * 24 * 3600

    private struct Entry: Codable, Equatable {
        var state: RelayReport.State
        var since: Date
        var question: String?
    }

    private var entries: [String: Entry] = [:]

    public init() {}

    public enum Decision: Equatable, Sendable {
        /// Write the ledger to the disk, then start.
        case start
        case ignore
        /// It ends without having run.
        case end(RelayReport.State)
    }

    public mutating func accept(_ request: String, sent: Date, now: Date) -> Decision {
        guard entries[request] == nil else { return .ignore }
        guard now.timeIntervalSince(sent) <= Self.patience else {
            entries[request] = Entry(state: .expired, since: now)
            return .end(.expired)
        }
        entries[request] = Entry(state: .running, since: now)
        return .start
    }

    /// A stop can arrive before the request that it is meant for.
    public mutating func stop(_ request: String, now: Date) -> Decision {
        guard let entry = entries[request] else {
            entries[request] = Entry(state: .stopped, since: now)
            return .end(.stopped)
        }
        return entry.state == .running ? .end(.stopped) : .ignore
    }

    public mutating func ask(_ question: String, in request: String) {
        entries[request]?.question = question
    }

    /// Whether this answer is for the question that is open right now.
    public mutating func permits(_ permit: RelayPermit) -> Bool {
        guard let entry = entries[permit.request], entry.state == .running, entry.question == permit.question else { return false }
        entries[permit.request]?.question = nil
        return true
    }

    public mutating func finish(_ request: String, _ state: RelayReport.State, now: Date) {
        guard entries[request]?.state == .running else { return }
        entries[request] = Entry(state: state, since: now)
    }

    /// After a launch: requests that ran when the app ended. They are not tried again.
    public mutating func recover(now: Date) -> [String] {
        let interrupted = entries.filter { $0.value.state == .running }.map(\.key).sorted()
        for request in interrupted { entries[request] = Entry(state: .failed, since: now) }
        entries = entries.filter { now.timeIntervalSince($0.value.since) < Self.memory }
        return interrupted
    }
}

/// What the phone shows of a request. Reports can come twice and in any order.
public struct RelayView: Equatable, Sendable {
    public private(set) var report: RelayReport?

    public init() {}

    @discardableResult
    public mutating func see(_ new: RelayReport) -> Bool {
        if let report {
            guard !report.state.isFinal, new.revision > report.revision else { return false }
        }
        report = new
        return true
    }
}
