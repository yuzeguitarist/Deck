// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#if DEBUG
import AppKit

extension AIChatStage {
    func measure() async throws {
        measureOpening()
        try await measureStreaming()
    }

    /// How long the window takes to be there: the first time, when it is made, and after that.
    private func measureOpening() {
        func time(_ action: () -> Void) -> Double { ContinuousClock().measure(action) / .milliseconds(1) }
        var made: AIChatWindowController?
        func open() {
            guard let made else { return }
            made.prepareToShow()
            made.panel.alphaValue = 1
            made.panel.orderFrontRegardless()
            made.panel.displayIfNeeded()
            CATransaction.flush()
        }
        let first = time {
            made = AIChatWindowController(panel: AIChatWindowCheck.StagePanel.init)
            made?.panel.level = panel.level
            open()
        }
        made?.panel.orderOut(nil)
        made?.hide()
        let again = time(open)
        made?.panel.orderOut(nil)
        print(String(format: "CHAT_OPEN first %.1f ms again %.1f ms", first, again))
    }

    /// What a long answer costs while it is written, in pieces as a model sends them.
    private func measureStreaming() async throws {
        AIChatMotion.isReducedInCheck = false
        defer { AIChatMotion.isReducedInCheck = true }
        startOver()
        var pieces: [AIChatWindowCheck.StandInModel.Step] = []
        var rest = Substring(AIChatWindowCheck.longAnswer)
        while !rest.isEmpty {
            pieces += [.text(String(rest.prefix(40))), .pause(16)]
            rest = rest.dropFirst(40)
        }
        standIn.script = pieces
        write("写一篇长的")
        model.submit()
        while controller.advance(by: 1.0 / 60) {}
        let start = ContinuousClock.now
        let meter = AIChatWindowCheck.MainThreadMeter()
        while model.thread.isAnswering { try await Task.sleep(for: .milliseconds(100)) }
        let turns = meter.stop()
        let time = (ContinuousClock.now - start) / .milliseconds(1)
        let total = turns.reduce(0, +)
        func rank(_ share: Double) -> Double { turns.isEmpty ? 0 : turns[min(turns.count - 1, Int(Double(turns.count) * share))] }
        print(String(
            format: "CHAT_STREAM characters %d seconds %.1f main thread %.1f%% turns %d mean %.2f ms median %.2f p95 %.2f longest %.2f",
            AIChatWindowCheck.longAnswer.count, time / 1_000, total / time * 100, turns.count, total / Double(max(1, turns.count)), rank(0.5), rank(0.95), turns.last ?? 0
        ))
    }
}
#endif
