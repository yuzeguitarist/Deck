// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Testing

@Suite("Which clips get their data from other devices now")
struct BlobFetchesTests {
    private let now = ContinuousClock.now

    @Test("A clip whose parts are still on their way holds up none of the others")
    func aWaitingOneHoldsUpNothing() {
        var fetches = BlobFetches()
        let waiting = ["video", "picture", "text"]
        // The video was asked for first and waits for its parts.
        #expect(fetches.begin(among: ["video"], at: now) == ["video"])
        let others = fetches.begin(among: waiting, at: now)
        #expect(Set(others) == ["picture", "text"])
        for id in others { fetches.end(id, isHere: true, at: now) }
        #expect(fetches.begin(among: ["video", "file"], at: now) == ["file"])
        #expect(fetches.running == ["video": .all, "file": .all])
    }

    @Test("A few at a time, each once")
    func aFewAtATime() {
        var fetches = BlobFetches(width: 2)
        #expect(fetches.begin(among: ["a", "b", "c"], at: now).count == 2)
        #expect(fetches.begin(among: ["a", "b", "c"], at: now).isEmpty)
        fetches.end("a", isHere: true, at: now)
        #expect(fetches.begin(among: ["b", "c"], at: now) == ["c"])
    }

    @Test("Data that did not come is asked for again later, and later each time")
    func whatDidNotComeWaits() {
        var fetches = BlobFetches()
        _ = fetches.begin(among: ["a"], at: now)
        fetches.end("a", isHere: false, at: now)
        #expect(fetches.begin(among: ["a"], at: now).isEmpty)
        #expect(fetches.nextTry(among: ["a"]) == now + .seconds(2))
        #expect(fetches.begin(among: ["a"], at: now + .seconds(2)) == ["a"])
        fetches.end("a", isHere: false, at: now)
        #expect(fetches.nextTry(among: ["a"]) == now + .seconds(4))
        // A clip that waits no more is forgotten.
        #expect(fetches.nextTry(among: []) == nil)
        #expect(fetches.begin(among: ["a"], at: now) == ["a"])
    }

    @Test("A phone that wakes briefly can supply an original even during a long wait")
    func aNewSourceGetsOneTry() {
        var fetches = BlobFetches()
        let waiting = ["waiting", "running"]
        _ = fetches.begin(among: waiting, at: now)
        fetches.end("waiting", isHere: false, at: now)
        #expect(fetches.begin(among: waiting, at: now).isEmpty)

        fetches.sourceChanged()
        #expect(fetches.begin(among: waiting, at: now) == ["waiting"])
        fetches.end("running", isHere: false, at: now)
        #expect(fetches.begin(among: waiting, at: now) == ["running"])
        #expect(fetches.running == ["waiting": .nearby, "running": .nearby])
        for id in waiting { fetches.end(id, isHere: false, at: now) }
        #expect(fetches.begin(among: waiting, at: now).isEmpty)
    }

    @Test("A radio change leaves the cloud retry deadline and backoff intact")
    func aVisitDoesNotResetTheCloud() {
        var fetches = BlobFetches()
        for offset in [0, 2, 6] {
            let start = now + .seconds(offset)
            #expect(fetches.begin(among: ["video"], at: start) == ["video"])
            #expect(fetches.running["video"] == .all)
            fetches.end("video", isHere: false, at: start)
        }
        let due = now + .seconds(14)
        for offset in [7, 8, 9] {
            fetches.sourceChanged()
            let start = now + .seconds(offset)
            #expect(fetches.begin(among: ["video"], at: start) == ["video"])
            #expect(fetches.running["video"] == .nearby)
            fetches.end("video", isHere: false, at: start)
            #expect(fetches.nextTry(among: ["video"]) == due)
        }
        fetches.sourceChanged()
        #expect(fetches.begin(among: ["video"], at: due - .seconds(1)) == ["video"])
        fetches.end("video", isHere: false, at: due)
        #expect(fetches.begin(among: ["video"], at: due) == ["video"])
        #expect(fetches.running["video"] == .all)
        fetches.end("video", isHere: false, at: due)
        #expect(fetches.nextTry(among: ["video"]) == due + .seconds(16))
    }
}
