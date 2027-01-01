import Testing

@Suite("The order of a list")
struct HistoryOrderTests {
    private struct Clip: Equatable {
        let id: Int64
        var isImportant = false
        let timestamp: Int64
    }

    private let clips: [Clip] = (0..<40).map { (id: Int64) in Clip(id: id, isImportant: id % 3 == 0, timestamp: id * 7 % 11) }

    private func place(_ clip: Clip, in order: HistoryOrder) -> HistoryPlace {
        order.place(isImportant: clip.isImportant, timestamp: clip.timestamp, id: clip.id)
    }

    /// What the database does with the scans: each stretch by time alone, from its start on.
    private func read(_ order: HistoryOrder, _ direction: HistoryOrder.Direction, from start: HistoryPlace?, limit: Int) -> [Clip] {
        read(order.scans(direction, from: start), direction, limit: limit)
    }

    private func read(_ scans: [HistoryOrder.Scan], _ direction: HistoryOrder.Direction, limit: Int) -> [Clip] {
        var page: [Clip] = []
        for scan in scans where page.count < limit {
            let stretch = clips.filter { clip in
                switch scan.stretch {
                case .everything: true
                case .important: clip.isImportant
                case .others: !clip.isImportant
                }
            }.sorted { ($0.timestamp, $0.id) > ($1.timestamp, $1.id) }
            let beyond = stretch.filter { clip in
                guard let start = scan.start else { return true }
                let (time, from) = ((clip.timestamp, clip.id), (start.timestamp, start.id))
                return direction == .older ? time < from : time > from
            }
            page += (direction == .older ? beyond : beyond.reversed()).prefix(limit - page.count)
        }
        return page
    }

    @Test("Important clips come first, and both parts are newest first")
    func places() {
        let list = clips.sorted { place($0, in: .importantFirst) > place($1, in: .importantFirst) }
        let front = list.prefix(while: \.isImportant)
        #expect(front.count == clips.filter(\.isImportant).count)
        for part in [Array(front), Array(list.dropFirst(front.count))] {
            #expect(part == part.sorted { ($0.timestamp, $0.id) > ($1.timestamp, $1.id) })
        }
        let history = clips.sorted { place($0, in: .newestFirst) > place($1, in: .newestFirst) }
        #expect(history == clips.sorted { ($0.timestamp, $0.id) > ($1.timestamp, $1.id) })
    }

    @Test("Pages of any size from any clip, in both directions, are the list", arguments: [HistoryOrder.newestFirst, .importantFirst])
    func pages(order: HistoryOrder) {
        let list = clips.sorted { place($0, in: order) > place($1, in: order) }
        for limit in 1...clips.count + 1 {
            #expect(read(order, .older, from: nil, limit: limit) == Array(list.prefix(limit)))
            #expect(read(order, .newer, from: nil, limit: limit) == list.suffix(limit).reversed())
            for (index, clip) in list.enumerated() {
                let start = place(clip, in: order)
                #expect(read(order, .older, from: start, limit: limit) == Array(list[(index + 1)...].prefix(limit)))
                #expect(read(order, .newer, from: start, limit: limit) == list[..<index].suffix(limit).reversed())
            }
        }
    }

    @Test("Opening reads from the newest clip on, and what is before it", arguments: [HistoryOrder.newestFirst, .importantFirst])
    func opening(order: HistoryOrder) throws {
        let list = clips.sorted { place($0, in: order) > place($1, in: order) }
        let leaders = [clips.filter(\.isImportant), clips.filter { !$0.isImportant }].compactMap { part in
            part.max { ($0.timestamp, $0.id) < ($1.timestamp, $1.id) }
        }
        for newest in order == .importantFirst ? leaders : [list[0]] {
            let scans = order.openingScans(at: place(newest, in: order)), start = try #require(list.firstIndex(of: newest))
            #expect(read(scans.older, .older, limit: 9) == Array(list[start...].prefix(9)))
            #expect(read(scans.newer, .newer, limit: 9) == list[..<start].suffix(9).reversed())
        }
    }

    @Test("One stretch is one scan")
    func scans() {
        let start = HistoryPlace(timestamp: 5, id: 1)
        #expect(HistoryOrder.newestFirst.scans(.older, from: start) == [.init(stretch: .everything, start: start)])
        #expect(HistoryOrder.importantFirst.scans(.older, from: start) == [.init(stretch: .others, start: start)])
        let front = HistoryPlace(isInFront: true, timestamp: 5, id: 1)
        #expect(HistoryOrder.importantFirst.scans(.newer, from: front) == [.init(stretch: .important, start: front)])
        #expect(HistoryOrder.importantFirst.scans(.older, from: front) == [.init(stretch: .important, start: front), .init(stretch: .others, start: nil)])
    }
}
