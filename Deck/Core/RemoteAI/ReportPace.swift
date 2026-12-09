// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

/// Says when the next report is due. The first goes out at once, then there is a pause between two.
nonisolated struct ReportPace: Sendable {
    private var last: ContinuousClock.Instant?

    func wait(at now: ContinuousClock.Instant, pause: Duration) -> Duration {
        guard let last else { return .zero }
        return max(.zero, now.duration(to: last.advanced(by: pause)))
    }

    mutating func sent(at now: ContinuousClock.Instant) {
        last = now
    }
}
