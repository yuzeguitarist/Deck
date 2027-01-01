// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

/// One writable period. A sealed report keeps its original build, id and contents through every retry.
nonisolated struct DiagnosticsArchive: Codable {
    struct Period: Codable {
        let end: Date
        var report: DiagnosticsReport

        init(clientId: UUID, environment: DiagnosticsReport.Environment, at date: Date) {
            end = DiagnosticsArchive.nextUpload(after: date)
            let day = end.formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day())
            report = DiagnosticsReport(clientId: clientId, day: day, environment: environment)
        }
    }

    var current: Period
    private var pending: [Period] = []
    private var running = true

    init(clientId: UUID, environment: DiagnosticsReport.Environment, at date: Date) {
        current = Period(clientId: clientId, environment: environment, at: date)
        current.report.resources.sessions = 1
    }

    static func nextUpload(after date: Date) -> Date {
        Calendar(identifier: .gregorian).nextDate(after: date, matching: DateComponents(hour: 15), matchingPolicy: .nextTime)!
    }

    mutating func start(clientId: UUID, environment: DiagnosticsReport.Environment, at date: Date) {
        guard current.report.clientId == clientId, current.report.schemaVersion == DiagnosticsReport.version else {
            self = DiagnosticsArchive(clientId: clientId, environment: environment, at: date)
            return
        }
        if running { current.report.resources.interruptedRuns += 1 }
        running = false
        advance(at: date, environment: environment)
        current.report.resources.sessions += 1
        running = true
        expire(at: date)
    }

    mutating func finish() {
        running = false
    }

    mutating func advance(at date: Date, environment: DiagnosticsReport.Environment? = nil) {
        let next = environment ?? current.report.environment
        if current.end <= date || current.report.environment != next {
            rotate(environment: next, at: date)
            expire(at: date)
        }
    }

    var reports: [DiagnosticsReport] {
        pending.map(\.report) + [current.report]
    }

    mutating func due(at date: Date) -> [DiagnosticsReport] {
        advance(at: date)
        return pending.compactMap { $0.end <= date ? $0.report : nil }
    }

    mutating func acknowledge(_ id: UUID) {
        pending.removeAll { $0.report.reportId == id }
    }

    private mutating func rotate(environment: DiagnosticsReport.Environment, at date: Date) {
        pending.append(current)
        current = Period(clientId: current.report.clientId, environment: environment, at: date)
        if running { current.report.resources.sessions = 1 }
    }

    private mutating func expire(at date: Date) {
        // Keep no more than the service's seven-day retention window of unsent periods.
        let cutoff = date.addingTimeInterval(-7 * 24 * 60 * 60)
        pending.removeAll { $0.end <= cutoff }
    }
}
