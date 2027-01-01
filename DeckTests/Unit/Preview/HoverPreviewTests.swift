// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CoreGraphics
import Foundation
import Testing

@Suite("Preview of the row under the pointer")
struct HoverPreviewTests {
    typealias Preview = HoverPreview<Int>

    /// A list of six rows at the right, each 34 points high, and the preview at its left, 10 points away.
    private static let list = CGRect(x: 1000, y: 400, width: 316, height: 204)
    private static let beside = CGRect(x: 510, y: 357, width: 480, height: 290)

    private static func place(of point: CGPoint) -> Preview.Place {
        if list.contains(point) { return .row(Int((point.y - list.minY) / 34)) }
        return beside.contains(point) ? .preview : .elsewhere
    }

    private static func middle(of row: Int) -> CGPoint {
        CGPoint(x: list.midX, y: list.minY + CGFloat(row) * 34 + 17)
    }

    /// Moves as AppKit tells it, one place every 8 ms, and settles whenever it is time.
    private static func move(_ preview: inout Preview, from start: CGPoint, to end: CGPoint, for seconds: TimeInterval, now: inout TimeInterval, watch: (Preview) -> Void = { _ in }) {
        let steps = max(1, Int(seconds / 0.008))
        for step in 1...steps {
            let part = CGFloat(step) / CGFloat(steps)
            let point = CGPoint(x: start.x + (end.x - start.x) * part, y: start.y + (end.y - start.y) * part)
            now += 0.008
            if let deadline = preview.deadline, deadline <= now { preview.settle(at: deadline) }
            preview.move(to: point, over: place(of: point), preview: beside, at: now)
            watch(preview)
        }
    }

    private static func wait(_ preview: inout Preview, _ seconds: TimeInterval, now: inout TimeInterval) {
        now += seconds
        if let deadline = preview.deadline, deadline <= now { preview.settle(at: deadline) }
    }

    /// Rests on a row until it is shown.
    private static func open(_ row: Int, now: inout TimeInterval) -> Preview {
        var preview = Preview()
        preview.move(to: middle(of: row), over: .row(row), preview: nil, at: now)
        wait(&preview, Preview.rest, now: &now)
        return preview
    }

    @Test("It opens when the pointer has rested on a row, not before")
    func rest() {
        var preview = Preview()
        preview.move(to: Self.middle(of: 2), over: .row(2), preview: nil, at: 10)
        #expect(preview.deadline == 10 + Preview.rest)
        preview.settle(at: 10 + Preview.rest - 0.001)
        #expect(preview.shown == nil)
        preview.settle(at: 10 + Preview.rest)
        #expect(preview.shown == 2 && preview.deadline == nil)
    }

    @Test("Moving within the row does not put it off")
    func movingWithinTheRow() {
        var preview = Preview()
        preview.move(to: Self.middle(of: 2), over: .row(2), preview: nil, at: 0)
        preview.move(to: Self.middle(of: 2).applying(.init(translationX: 30, y: 4)), over: .row(2), preview: nil, at: 0.15)
        preview.settle(at: Preview.rest)
        #expect(preview.shown == 2)
    }

    @Test("A pointer that only crosses the list opens nothing")
    func crossing() {
        var preview = Preview(), now = 0.0
        Self.move(&preview, from: CGPoint(x: 1158, y: 300), to: CGPoint(x: 1158, y: 700), for: 0.4, now: &now) { #expect($0.shown == nil) }
        Self.wait(&preview, 1, now: &now)
        #expect(preview.shown == nil && preview.deadline == nil)
    }

    @Test("While it is open, another row shows at once", arguments: [0, 1, 3, 5])
    func anotherRow(row: Int) {
        var now = 0.0
        var preview = Self.open(2, now: &now)
        preview.leave(.row(2), at: now)
        preview.move(to: Self.middle(of: row), over: .row(row), preview: Self.beside, at: now)
        #expect(preview.shown == row && preview.deadline == nil)
    }

    @Test("It stays on the way to any place in it, from any row, at any speed", arguments: 0..<6, [0.08, 0.3, 1.2])
    func onTheWay(row: Int, seconds: TimeInterval) {
        for x in [520.0, 750, 985] {
            for y in stride(from: 360.0, through: 640, by: 40) {
                var now = 0.0
                var preview = Self.open(row, now: &now)
                Self.move(&preview, from: Self.middle(of: row), to: CGPoint(x: x, y: y), for: seconds, now: &now) { #expect($0.shown == row) }
                Self.wait(&preview, 5, now: &now)
                #expect(preview.shown == row && preview.deadline == nil)
            }
        }
    }

    @Test("Who halts on the way means the row below the pointer")
    func haltOnTheWay() {
        var now = 0.0
        var preview = Self.open(0, now: &now)
        Self.move(&preview, from: Self.middle(of: 0), to: CGPoint(x: 1060, y: 475), for: 0.1, now: &now)
        #expect(preview.shown == 0)
        Self.wait(&preview, Preview.halt, now: &now)
        #expect(preview.shown == 2)
    }

    @Test("It closes when the pointer is neither on a row nor in it")
    func leaving() {
        var now = 0.0
        var preview = Self.open(0, now: &now)
        preview.leave(.row(0), at: now)
        #expect(preview.shown == 0)
        Self.wait(&preview, Preview.halt, now: &now)
        #expect(preview.shown == nil && preview.deadline == nil)

        preview = Self.open(3, now: &now)
        Self.move(&preview, from: Self.middle(of: 3), to: CGPoint(x: 700, y: 500), for: 0.2, now: &now)
        preview.leave(.preview, at: now)
        Self.wait(&preview, Preview.halt, now: &now)
        #expect(preview.shown == nil)
    }

    @Test("From the preview back to a row, that row shows at once")
    func back() {
        var now = 0.0
        var preview = Self.open(3, now: &now)
        Self.move(&preview, from: Self.middle(of: 3), to: CGPoint(x: 700, y: 500), for: 0.2, now: &now)
        preview.leave(.preview, at: now)
        preview.move(to: Self.middle(of: 1), over: .row(1), preview: Self.beside, at: now)
        #expect(preview.shown == 1)
    }

    @Test("After a click the same row opens only when the pointer comes back to it")
    func closing() {
        var now = 0.0
        var preview = Self.open(2, now: &now)
        preview.close()
        preview.move(to: Self.middle(of: 2).applying(.init(translationX: 5, y: 0)), over: .row(2), preview: nil, at: now)
        Self.wait(&preview, 5, now: &now)
        #expect(preview.shown == nil)
        preview.leave(.row(2), at: now)
        preview.move(to: Self.middle(of: 2), over: .row(2), preview: nil, at: now)
        Self.wait(&preview, Preview.rest, now: &now)
        #expect(preview.shown == 2)
    }

    @Test("A row that is gone shows nothing, and the one below the pointer then has its own wait")
    func gone() {
        var now = 0.0
        var preview = Self.open(2, now: &now)
        preview.keep([0, 1, 3], at: now)
        #expect(preview.shown == nil)
        preview.move(to: Self.middle(of: 2), over: .row(3), preview: nil, at: now)
        #expect(preview.shown == nil && preview.deadline == now + Preview.rest)

        preview = Self.open(2, now: &now)
        preview.keep([2, 5], at: now)
        #expect(preview.shown == 2)
    }

    @Test("When the row that is shown goes while the pointer is on another one, that one has its own wait")
    func goneElsewhere() {
        var now = 0.0
        var preview = Self.open(0, now: &now)
        Self.move(&preview, from: Self.middle(of: 0), to: CGPoint(x: 1060, y: 475), for: 0.1, now: &now)
        preview.keep([1, 2, 3], at: now)
        #expect(preview.shown == nil && preview.deadline == now + Preview.rest)
        Self.wait(&preview, Preview.rest, now: &now)
        #expect(preview.shown == 2)
    }

    @Test("An open menu keeps it, wherever the pointer goes")
    func menu() {
        var now = 0.0
        var preview = Self.open(2, now: &now)
        preview.hold(true, at: now)
        preview.leave(.row(2), at: now)
        Self.wait(&preview, 60, now: &now)
        #expect(preview.shown == 2)
        preview.hold(false, at: now)
        Self.wait(&preview, Preview.halt, now: &now)
        #expect(preview.shown == nil)
    }

    @Test("What is made ready next is the row that the pointer waits on, else what is shown")
    func next() {
        var now = 0.0
        var preview = Preview()
        #expect(preview.next == nil)
        preview.move(to: Self.middle(of: 3), over: .row(3), preview: nil, at: now)
        #expect(preview.next == 3)
        preview.close()
        #expect(preview.next == nil)

        preview = Self.open(0, now: &now)
        Self.move(&preview, from: Self.middle(of: 0), to: CGPoint(x: 1060, y: 475), for: 0.1, now: &now)
        #expect(preview.shown == 0 && preview.next == 2)
        Self.move(&preview, from: CGPoint(x: 1060, y: 475), to: CGPoint(x: 800, y: 500), for: 0.1, now: &now)
        #expect(preview.next == 0)

        // VoiceOver opens a row while the pointer is on another one.
        preview = Self.open(1, now: &now)
        preview.open(4)
        #expect(preview.shown == 4 && preview.next == 4)
    }

    /// Whatever happens in whatever order: a row that is gone is never shown, nothing changes while the pointer is in the
    /// preview, no preview opens before the pointer has rested, and when nothing happens any more, what is shown is what
    /// is under the pointer.
    @Test("Any sequence of events", arguments: 0..<40)
    func anySequence(seed: UInt64) {
        var random = SplitMix(seed: seed)
        for _ in 0..<50 {
            var preview = Preview(), now = 0.0, rows = Set(0..<6), point = CGPoint.zero, place = Preview.Place.elsewhere
            var arrival = 0.0, isHeld = false, isDismissed = false
            for _ in 0..<80 {
                now += .random(in: 0...0.25, using: &random)
                let before = preview.shown
                if let deadline = preview.deadline, deadline <= now {
                    preview.settle(at: deadline)
                    if before == nil, preview.shown != nil { #expect(deadline - arrival >= Preview.rest - 1e-9) }
                    if before != nil, place == .preview { #expect(preview.shown == before) }
                }
                let shown = preview.shown
                switch Int.random(in: 0..<12, using: &random) {
                case 0..<8:
                    let wide = Self.list.union(Self.beside).insetBy(dx: -60, dy: -60)
                    point = Bool.random(using: &random)
                        ? CGPoint(x: point.x + .random(in: -60...60, using: &random), y: point.y + .random(in: -60...60, using: &random))
                        : CGPoint(x: .random(in: wide.minX...wide.maxX, using: &random), y: .random(in: wide.minY...wide.maxY, using: &random))
                    var new = Self.place(of: point)
                    if case .row(let row) = new, !rows.contains(row) { new = .elsewhere }
                    if new == .preview, shown == nil { new = .elsewhere }
                    if new != place {
                        if Bool.random(using: &random) { preview.leave(place, at: now) }
                        arrival = now
                        isDismissed = false
                    }
                    place = new
                    preview.move(to: point, over: place, preview: shown == nil ? nil : Self.beside, at: now)
                    if shown == nil || place == .preview || isHeld { #expect(preview.shown == shown) }
                case 8:
                    preview.close()
                    if place == .preview { place = .elsewhere }
                    isDismissed = true
                    #expect(preview.shown == nil)
                case 9:
                    if let row = rows.randomElement(using: &random) { rows.remove(row) }
                    preview.keep(rows, at: now)
                    if case .row(let row) = place, !rows.contains(row) { place = .elsewhere }
                    if place == .preview, preview.shown == nil { place = .elsewhere }
                default:
                    isHeld.toggle()
                    preview.hold(isHeld, at: now)
                    arrival = now
                    if !isHeld { isDismissed = false }
                }
                if let shown = preview.shown { #expect(rows.contains(shown)) }
                #expect(preview.deadline.map { $0 <= now + max(Preview.rest, Preview.halt) } ?? true)
            }
            if isHeld { preview.hold(false, at: now); isDismissed = false }
            let before = preview.shown
            if let deadline = preview.deadline { preview.settle(at: deadline) }
            #expect(preview.deadline == nil)
            switch place {
            case .row(let row): #expect(preview.shown == (isDismissed ? nil : row))
            case .preview: #expect(preview.shown == before)
            case .elsewhere: #expect(preview.shown == nil)
            }
        }
    }

    private struct SplitMix: RandomNumberGenerator {
        var state: UInt64
        init(seed: UInt64) { state = seed }

        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }
}
