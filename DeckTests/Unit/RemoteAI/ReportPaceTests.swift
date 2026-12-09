import Testing

@Suite("When another device is told about an answer")
struct ReportPaceTests {
    @Test("The first report goes at once, then there is a pause between two")
    func pause() {
        let start = ContinuousClock.now
        var pace = ReportPace()
        #expect(pace.wait(at: start, pause: .milliseconds(900)) == .zero)
        pace.sent(at: start)
        #expect(pace.wait(at: start, pause: .milliseconds(900)) == .milliseconds(900))
        #expect(pace.wait(at: start + .milliseconds(400), pause: .milliseconds(900)) == .milliseconds(500))
        #expect(pace.wait(at: start + .seconds(3), pause: .milliseconds(900)) == .zero)
    }

    /// The phone can come close or go away while an answer is written.
    @Test("The pause can change between two reports")
    func change() {
        let start = ContinuousClock.now
        var pace = ReportPace()
        pace.sent(at: start)
        let now = start + .milliseconds(200)
        #expect(pace.wait(at: now, pause: .milliseconds(150)) == .zero)
        #expect(pace.wait(at: now, pause: .milliseconds(900)) == .milliseconds(700))
    }

    /// Text that comes every 10 ms for 3 seconds.
    @Test("Many changes become few reports, and none is lost", arguments: [(150, 20), (900, 4)])
    func coalescing(pause: Int, reports: Int) {
        let start = ContinuousClock.now
        var pace = ReportPace()
        var sent: [(at: Int, changes: Int)] = []
        var changes = 0
        for time in stride(from: 0, to: 3_000, by: 10) {
            changes += 1
            let now = start + .milliseconds(time)
            guard pace.wait(at: now, pause: .milliseconds(pause)) == .zero else { continue }
            pace.sent(at: now)
            sent.append((time, changes))
        }
        #expect(sent.count == reports)
        #expect(sent.first?.at == 0)
        #expect(zip(sent, sent.dropFirst()).allSatisfy { $1.at - $0.at >= pause })
    }
}
