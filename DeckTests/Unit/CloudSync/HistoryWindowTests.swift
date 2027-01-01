import Testing

@Suite("Where a clip goes in a loaded list")
struct HistoryWindowTests {
    private struct Clip: Equatable {
        let id: Int64
        let timestamp: Int64
    }

    private func put(_ clip: Clip, into clips: [Clip], hasNewer: Bool = false, hasOlder: Bool = false) -> [Int64] {
        var window = HistoryWindow(items: clips, hasNewer: hasNewer, hasOlder: hasOlder) { .init(timestamp: $0.timestamp, id: $0.id) }
        window.put(clip)
        return window.items.map(\.id)
    }

    private let clips = [Clip(id: 4, timestamp: 40), Clip(id: 3, timestamp: 30), Clip(id: 2, timestamp: 20)]

    @Test("By time, and by number when the time is the same")
    func place() {
        #expect(put(Clip(id: 9, timestamp: 35), into: clips) == [4, 9, 3, 2])
        #expect(put(Clip(id: 9, timestamp: 30), into: clips) == [4, 9, 3, 2])
        #expect(put(Clip(id: 1, timestamp: 30), into: clips) == [4, 3, 1, 2])
        #expect(put(Clip(id: 9, timestamp: 50), into: clips) == [9, 4, 3, 2])
        #expect(put(Clip(id: 9, timestamp: 10), into: clips) == [4, 3, 2, 9])
        #expect(put(Clip(id: 9, timestamp: 10), into: []) == [9])
    }

    @Test("A clip that is there already moves")
    func moves() {
        #expect(put(Clip(id: 2, timestamp: 50), into: clips) == [2, 4, 3])
        #expect(put(Clip(id: 3, timestamp: 30), into: clips) == [4, 3, 2])
    }

    @Test("Places that are not loaded stay out of the list")
    func outside() {
        #expect(put(Clip(id: 9, timestamp: 50), into: clips, hasNewer: true) == [4, 3, 2])
        #expect(put(Clip(id: 9, timestamp: 10), into: clips, hasOlder: true) == [4, 3, 2])
        #expect(put(Clip(id: 9, timestamp: 25), into: clips, hasNewer: true, hasOlder: true) == [4, 3, 9, 2])
        #expect(put(Clip(id: 3, timestamp: 50), into: clips, hasNewer: true) == [4, 2])
        #expect(put(Clip(id: 2, timestamp: 15), into: clips, hasOlder: true) == [4, 3])
    }

    @Test("A clip at an end stays when only what it says changes")
    func ends() {
        #expect(put(Clip(id: 2, timestamp: 20), into: clips, hasOlder: true) == [4, 3, 2])
        #expect(put(Clip(id: 4, timestamp: 40), into: clips, hasNewer: true) == [4, 3, 2])
        #expect(put(Clip(id: 2, timestamp: 20), into: clips, hasNewer: true, hasOlder: true) == [4, 3, 2])
        #expect(put(Clip(id: 4, timestamp: 40), into: [Clip(id: 4, timestamp: 40)], hasNewer: true, hasOlder: true) == [4])
    }

    @Test("Every selection in every contiguous window returns in timestamp and row order")
    func restore() {
        let all = (1...9).reversed().map { Clip(id: Int64($0), timestamp: Int64($0 / 3)) }
        for start in all.indices {
            for end in (start + 1)...all.count {
                let page = Array(all[start..<end])
                func window(_ items: [Clip]) -> HistoryWindow<Clip> {
                    HistoryWindow(items: items, hasNewer: start != 0, hasOlder: end != all.count) {
                        .init(timestamp: $0.timestamp, id: $0.id)
                    }
                }
                for selection in 1..<(1 << page.count) {
                    let deleted = page.indices.filter { selection & (1 << $0) != 0 }.map { page[$0] }
                    let removed = Set(deleted.map(\.id))
                    let edges = window(page).edges(removing: removed)
                    var list = window(page.filter { !removed.contains($0.id) })
                    list.restore(deleted.reversed(), at: edges)
                    #expect(list.items == page)
                    list.restore(deleted, at: edges)
                    #expect(list.items == page)
                }
            }
        }
    }

    @Test("Undo after navigation does not join two disjoint pages")
    func movedPage() {
        var window = HistoryWindow(items: clips, hasNewer: true, hasOlder: true) { .init(timestamp: $0.timestamp, id: $0.id) }
        let middle = Clip(id: 8, timestamp: 25)
        window.restore([Clip(id: 1, timestamp: 10), middle, Clip(id: 7, timestamp: 70)], at: nil)
        #expect(window.items == [clips[0], clips[1], middle, clips[2]])
    }
}
