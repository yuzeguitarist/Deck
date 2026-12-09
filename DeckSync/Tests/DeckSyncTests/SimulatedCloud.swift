// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CloudKit
import Foundation

@testable import DeckSync

/// A stand-in for a CloudKit zone with what matters of it: change tags, refused saves,
/// physical deletes, and changes since a token.
final class SimulatedCloud {
    struct Record { var body: Data; var tag: Int }
    enum SaveResult { case saved(Int), conflict(Record?) }

    private(set) var records: [String: Record] = [:]
    private var log: [(tag: Int, name: String)] = []
    private var tags = 0

    var lastTag: Int { tags }

    func save(_ name: String, _ body: Data, base: Int?) -> SaveResult {
        guard records[name]?.tag == base else { return .conflict(records[name]) }
        tags += 1
        records[name] = Record(body: body, tag: tags)
        log.append((tags, name))
        return .saved(tags)
    }

    func delete(_ name: String) {
        guard records.removeValue(forKey: name) != nil else { return }
        tags += 1
        log.append((tags, name))
    }

    func changes(since token: Int) -> (modified: [(String, Record)], deleted: [String]) {
        let names = Set(log.filter { $0.tag > token }.map(\.name)).sorted()
        return (names.compactMap { name in records[name].map { (name, $0) } }, names.filter { records[$0] == nil })
    }
}

/// A stand-in for the zone of originals in iCloud: sealed parts by name.
actor MemoryBlobStore: BlobStore {
    private var parts: [String: (body: Data, suite: SuiteID, saved: Date)] = [:]
    /// Names whose lookup fails.
    var failing: Set<String> = []
    /// Names whose save fails.
    private var failingSaves: Set<String> = []
    /// How many parts were saved, and how many fetched.
    private(set) var saves = 0
    private(set) var fetches = 0

    var names: Set<String> { Set(parts.keys) }

    func save(_ name: String, file: URL, suite: SuiteID) throws {
        guard !failingSaves.contains(name) else { throw CKError(.serverRejectedRequest) }
        parts[name] = (try Data(contentsOf: file), suite, Date())
        saves += 1
    }

    func failSaves(_ names: Set<String>) { failingSaves = names }

    func dates(of names: [String]) -> [String: Date] {
        names.reduce(into: [:]) { dates, name in dates[name] = parts[name]?.saved }
    }

    /// The parts that are there were saved so much earlier.
    func age(by interval: TimeInterval) {
        for name in parts.keys { parts[name]?.saved.addTimeInterval(-interval) }
    }

    func fetch(_ name: String, progress: @escaping @Sendable (Double) -> Void) -> Data? {
        fetches += 1
        guard let part = parts[name] else { return nil }
        progress(1)
        return part.body
    }

    func delete(_ names: [String]) {
        for name in names { parts[name] = nil }
    }

    func suites(of names: [String]) throws -> [String: SuiteID?] {
        guard failing.isDisjoint(with: names) else { throw CKError(.serviceUnavailable) }
        return Dictionary(uniqueKeysWithValues: names.map { ($0, parts[$0]?.suite) })
    }

    /// iCloud lost everything.
    func lose() { parts = [:] }

    func fail(_ names: Set<String>) { failing = names }
}
