import Testing

@Suite("Folding the outbox of the history")
struct SyncOutboxEntryTests {
    private func fold(_ rows: [(String, SyncOperation)]) -> [String: Set<SyncOperation>] {
        let rows = rows.enumerated().map { SyncOutboxRow(sequence: Int64($0.offset), uniqueId: $0.element.0, operation: $0.element.1) }
        return Dictionary(uniqueKeysWithValues: SyncOutboxEntry.folding(rows).map { ($0.uniqueId, $0.operations) })
    }

    @Test("Several changes of one clip are one entry, in the order in which clips appear")
    func together() {
        #expect(fold([("a", .copy), ("b", .use), ("a", .title), ("a", .use)]) == ["a": [.copy, .title, .use], "b": [.use]])
        let rows = ["c", "a", "c", "b"].enumerated().map { SyncOutboxRow(sequence: Int64($0.offset), uniqueId: $0.element, operation: .use) }
        #expect(SyncOutboxEntry.folding(rows).map(\.uniqueId) == ["c", "a", "b"])
    }

    @Test("The history was cleared at the last clearing among the rows")
    func clearing() {
        let rows = [("a", SyncOperation.copy), ("1000 7 one", .clear), ("a", .delete), ("2000 9 a replica", .clear), ("b", .copy)]
            .enumerated().map { SyncOutboxRow(sequence: Int64($0.offset), uniqueId: $0.element.0, operation: $0.element.1) }
        #expect(SyncOutboxEntry.clearing(in: rows) == SyncClearing(replica: "a replica", sequence: 9, milliseconds: 2000))
        #expect(SyncOutboxEntry.clearing(in: rows.filter { $0.operation != .clear }) == nil)
        #expect(SyncClearing("1000 0 ") == SyncClearing(replica: "", sequence: 0, milliseconds: 1000))
        #expect(SyncClearing("1000") == nil)
        for clearing in [SyncClearing(replica: "", sequence: 0, milliseconds: 1000), SyncClearing(replica: "a replica", sequence: 9, milliseconds: 2000)] {
            #expect(SyncClearing(clearing.text) == clearing)
        }
    }

    @Test("A delete ends what came before, and a copy ends a delete")
    func deletes() {
        #expect(fold([("a", .copy), ("a", .title), ("a", .delete)]) == ["a": [.delete]])
        #expect(fold([("a", .title), ("a", .delete), ("a", .copy)]) == ["a": [.copy]])
        #expect(fold([("a", .delete), ("a", .copy), ("a", .delete)]) == ["a": [.delete]])
    }

    @Test("A clip whose row a clearing took is left to the clearing, unless it came back")
    func cleared() {
        #expect(fold([("a", .copy), ("a", .cleared), ("b", .share), ("b", .cleared), ("c", .delete)]) == ["c": [.delete]])
        #expect(fold([("a", .cleared), ("a", .copy), ("b", .cleared), ("b", .copy), ("b", .delete)]) == ["a": [.copy], "b": [.delete]])
    }
}
