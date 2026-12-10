import Testing

@Suite("What a change of another device does to the history")
struct SyncStepTests {
    private func row(
        timestamp: Int64 = 100, title: String = "", tagId: Int = -1, isTemporary: Bool = false, isFile: Bool = false,
        isImage: Bool = false, recognized: String = ""
    ) -> HistoryRowState {
        HistoryRowState(
            id: 1, timestamp: timestamp, title: title, tagId: tagId, isTemporary: isTemporary, isFile: isFile, isImage: isImage,
            recognized: recognized)
    }

    private func clip(used: Int64 = 100, title: String? = nil, tag: RemoteClip.Tag = .never, recognized: String = "", kind: Bool = true) -> RemoteClip {
        RemoteClip(uniqueId: "a", life: .alive, used: used, title: title, tag: tag, recognized: recognized, isKnownKind: kind)
    }

    @Test("A new clip comes in unless it is too old, unknown, or waits for its tag")
    func arrivals() {
        #expect(SyncStep(for: clip(), row: nil, oldest: nil) == .insert)
        #expect(SyncStep(for: clip(), row: nil, oldest: 100) == .insert)
        #expect(SyncStep(for: clip(), row: nil, oldest: 101) == .nothing)
        #expect(SyncStep(for: clip(tag: .none), row: nil, oldest: 101) == .nothing)
        #expect(SyncStep(for: clip(tag: .local(5)), row: nil, oldest: 101) == .insert)
        #expect(SyncStep(for: clip(tag: .unknown), row: nil, oldest: 101) == .wait)
        #expect(SyncStep(for: clip(kind: false), row: nil, oldest: nil) == .nothing)
    }

    @Test("Values that nobody set elsewhere leave the row alone, values taken back clear it")
    func updates() {
        let named = row(title: "name", tagId: 5)
        #expect(SyncStep(for: clip(), row: named, oldest: nil) == .nothing)
        #expect(SyncStep(for: clip(title: "", tag: .none), row: named, oldest: nil) == .update(SyncRowUpdate(title: "", tagId: -1)))
        #expect(SyncStep(for: clip(title: "name", tag: .local(5)), row: named, oldest: nil) == .nothing)
        #expect(SyncStep(for: clip(tag: .unknown), row: named, oldest: nil) == .wait)
    }

    @Test("The time of a clip only goes forward")
    func time() {
        #expect(SyncStep(for: clip(used: 101), row: row(), oldest: nil) == .update(SyncRowUpdate(timestamp: 101)))
        #expect(SyncStep(for: clip(used: 99), row: row(), oldest: nil) == .nothing)
        #expect(SyncStep(for: clip(used: 101), row: row(), oldest: 500) == .update(SyncRowUpdate(timestamp: 101)))
    }

    @Test("Text found in a picture goes to pictures only")
    func recognized() {
        let found = clip(recognized: "text")
        #expect(SyncStep(for: found, row: row(isImage: true), oldest: nil) == .update(SyncRowUpdate(text: "text")))
        #expect(SyncStep(for: found, row: row(isImage: true, recognized: "text"), oldest: nil) == .nothing)
        #expect(SyncStep(for: found, row: row(isFile: true, isImage: true), oldest: nil) == .nothing)
        #expect(SyncStep(for: found, row: row(), oldest: nil) == .nothing)
        #expect(SyncStep(for: clip(), row: row(isImage: true, recognized: "text"), oldest: nil) == .nothing)
    }

    @Test("A delete takes the row, and a row that was used later goes back to the others")
    func deletes() {
        func deleted(_ date: Int64?) -> RemoteClip { RemoteClip(uniqueId: "a", life: .deleted(date)) }
        #expect(SyncStep(for: deleted(100), row: row(), oldest: nil) == .delete)
        #expect(SyncStep(for: deleted(99), row: row(), oldest: nil) == .giveBack)
        #expect(SyncStep(for: deleted(nil), row: row(), oldest: nil) == .delete)
        #expect(SyncStep(for: deleted(200), row: nil, oldest: nil) == .nothing)
    }

    @Test("Temporary and sensitive clips do not hear of other devices")
    func privateRows() {
        for kept in [row(isTemporary: true), row(tagId: 999)] {
            #expect(SyncStep(for: RemoteClip(uniqueId: "a", life: .deleted(200)), row: kept, oldest: nil) == .nothing)
            #expect(SyncStep(for: clip(used: 200, title: "name"), row: kept, oldest: nil) == .nothing)
        }
    }

    @Test("Doing a step and asking again gives nothing to do")
    func settles() {
        for tag in [RemoteClip.Tag.never, .none, .local(7)] {
            let incoming = clip(used: 150, title: "new", tag: tag, recognized: "text")
            guard case .update(let update) = SyncStep(for: incoming, row: row(title: "old", tagId: 5, isImage: true), oldest: nil) else {
                Issue.record("no update")
                continue
            }
            let after = row(
                timestamp: update.timestamp ?? 100, title: update.title ?? "old", tagId: update.tagId ?? 5, isImage: true,
                recognized: update.text ?? "")
            #expect(SyncStep(for: incoming, row: after, oldest: nil) == .nothing)
        }
    }
}
