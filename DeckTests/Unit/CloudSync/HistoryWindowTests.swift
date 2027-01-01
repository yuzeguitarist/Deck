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

    // MARK: - With Important clips in front

    private struct Kept: Equatable {
        let id: Int64
        var isImportant: Bool
        var timestamp: Int64
    }

    private static func place(_ clip: Kept) -> HistoryPlace {
        HistoryOrder.importantFirst.place(isImportant: clip.isImportant, timestamp: clip.timestamp, id: clip.id)
    }

    private func list(_ front: [Int64], _ history: [Int64], hasNewer: Bool = false, hasOlder: Bool = false) -> HistoryWindow<Kept> {
        let clips = front.map { Kept(id: $0, isImportant: true, timestamp: $0) } + history.map { Kept(id: $0, isImportant: false, timestamp: $0) }
        return HistoryWindow(items: clips, hasNewer: hasNewer, hasOlder: hasOlder, place: Self.place)
    }

    @Test("A new copy goes behind the Important clips, and marking moves a clip between the two parts")
    func parts() {
        var window = list([3, 1], [8, 7, 2], hasOlder: true)
        var isInside = window.put(Kept(id: 9, isImportant: false, timestamp: 9))
        #expect(isInside && window.items.map(\.id) == [3, 1, 9, 8, 7, 2])
        isInside = window.put(Kept(id: 7, isImportant: true, timestamp: 7))
        #expect(isInside && window.items.map(\.id) == [7, 3, 1, 9, 8, 2])
        isInside = window.put(Kept(id: 1, isImportant: false, timestamp: 1))
        #expect(!isInside && window.items.map(\.id) == [7, 3, 9, 8, 2], "its place is not loaded")
        var front = list([5, 4], [9, 8], hasNewer: true)
        isInside = front.put(Kept(id: 8, isImportant: true, timestamp: 8))
        #expect(!isInside && front.items.map(\.id) == [5, 4, 9], "its place is before the window")
    }

    @Test("The list opens at its newest clip")
    func opening() {
        #expect(list([], []).opening == nil)
        #expect(list([], [3, 2]).opening == 0)
        #expect(list([3, 2], []).opening == 0)
        #expect(list([3, 2], [9, 8]).opening == 2)
        #expect(list([9, 2], [8, 7]).opening == 0)
        #expect(list([3, 2], []).historyStart == 2 && list([3, 2], [9]).historyStart == 2 && list([], [9]).historyStart == 0)
    }

    @Test("A narrowed window keeps what is around its newest clip, and knows what it left")
    func narrow() {
        var window = list([5, 4, 3, 2, 1], [19, 18, 17, 16, 15])
        window.narrow(to: 7)
        #expect(window.items.count == 10 && !window.hasNewer && !window.hasOlder)
        window.narrow(to: 2)
        #expect(window.items.map(\.id) == [2, 1, 19, 18] && window.hasNewer && window.hasOlder)
        var recent = list([29, 4, 3], [19, 18])
        recent.narrow(to: 4)
        #expect(recent.items.map(\.id) == [29, 4, 3, 19] && !recent.hasNewer && recent.hasOlder)
        var exact = list([], Array((1...24).reversed()))
        exact.narrow(to: 24)
        #expect(!exact.hasOlder)
        exact.narrow(to: 23)
        #expect(exact.hasOlder)
    }

    /// A window over a list that changes at random, against the whole list sorted anew each time.
    @Test("After any sequence of changes the window is one stretch of the list", arguments: 1...60)
    func sequences(seed: UInt64) {
        struct Dice: RandomNumberGenerator {
            var state: UInt64
            mutating func next() -> UInt64 {
                state &+= 0x9E37_79B9_7F4A_7C15
                var z = state
                z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
                z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
                return z ^ (z >> 31)
            }
        }
        var dice = Dice(state: seed)
        var clock: Int64 = 100
        var all = (0..<Int64.random(in: 0...30, using: &dice)).map {
            Kept(id: $0, isImportant: Bool.random(using: &dice), timestamp: Int64.random(in: 0...20, using: &dice))
        }
        func sorted() -> [Kept] {
            let part = { (isImportant: Bool) in all.filter { $0.isImportant == isImportant }.sorted { ($0.timestamp, $0.id) > ($1.timestamp, $1.id) } }
            return part(true) + part(false)
        }
        let start = sorted()
        let from = Int.random(in: 0...start.count, using: &dice), to = Int.random(in: from...start.count, using: &dice)
        var window = from == to
            ? HistoryWindow(items: start, hasNewer: false, hasOlder: false, place: Self.place)
            : HistoryWindow(items: Array(start[from..<to]), hasNewer: from > 0, hasOlder: to < start.count, place: Self.place)

        for step in 0..<80 {
            switch Int.random(in: 0..<6, using: &dice) {
            case 0, 1:
                clock += 1
                let copy = Kept(id: clock, isImportant: false, timestamp: clock)
                all.append(copy)
                window.put(copy)
            case 2, 3:
                guard let index = all.indices.randomElement(using: &dice) else { continue }
                if Bool.random(using: &dice) { all[index].isImportant.toggle() } else { clock += 1; all[index].timestamp = clock }
                window.put(all[index])
            case 4:
                guard let index = all.indices.randomElement(using: &dice) else { continue }
                window.remove([all.remove(at: index).id])
            default:
                window.narrow(to: Int.random(in: 1...20, using: &dice))
            }
            let list = sorted()
            guard let first = window.items.first, let place = list.firstIndex(of: first) else {
                #expect(window.items.isEmpty && (window.hasNewer || window.hasOlder || list.isEmpty), "seed \(seed), step \(step)")
                break
            }
            let end = place + window.items.count
            #expect(end <= list.count && window.items == Array(list[place..<min(end, list.count)]), "seed \(seed), step \(step)")
            // An end says that there is more only if there is, or was before clips beyond it went.
            #expect(window.hasNewer || place == 0, "seed \(seed), step \(step)")
            #expect(window.hasOlder || end == list.count, "seed \(seed), step \(step)")
        }
    }
}
