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
}
