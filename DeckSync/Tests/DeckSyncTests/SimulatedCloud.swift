// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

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
