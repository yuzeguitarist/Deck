// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#if DEBUG
// A long session with the panel (DECK_MEMOPT_SCENARIO=panel DECK_MEMOPT_RUN=soak): opens it again and again over a
// history of long texts, moves through the previews and searches. Fails when Deck keeps the processor busy while
// the panel is open and nothing happens, or when its memory keeps growing (#205).

import AppKit

extension PanelCheck {
    static func soak(_ manager: DeckSQLManager) async throws {
        let now = Int64(Date().timeIntervalSince1970)
        let markdown = (1...60).map { "## Section \($0)\n\n- a **point** with `code`\n- [a link](https://example.com/\($0))\n\n| a | b |\n|---|---|\n| 1 | 2 |\n" }.joined(separator: "\n")
        let code = (1...400).map { "func step\($0)(_ value: Int) -> Int { value * \($0) }" }.joined(separator: "\n")
        for index in 0..<600 {
            let body = [markdown, code, "短文本 \(index)", String(repeating: "A long paragraph without a break. ", count: 600)][index % 4]
            let text = "Entry \(index)\n\(body)"
            let item = ClipboardItem(
                pasteboardType: .string, data: Data(text.utf8), previewData: nil, timestamp: now - Int64(index) * 60,
                appPath: "/System/Applications/Notes.app", appName: "Notes", searchText: text, contentLength: text.count
            )
            guard await manager.insert(item: item, scheduleSemanticEmbedding: false) > 0 else { throw Failure(description: "could not store an item") }
        }

        var early: UInt64 = 0
        for cycle in 1...40 {
            viewModel.layoutMode = cycle.isMultiple(of: 2) ? .vertical : .horizontal
            panel.setPresented(true, animated: false)
            guard await MemOptBenchmark.wait(10, { !store.items.isEmpty && !store.isPreparingInitialPresentation }) else {
                throw Failure(description: "the panel stays empty in cycle \(cycle)")
            }
            try await settle(400)
            let forward = viewModel.layoutMode == .vertical ? KeyCode.downArrow : KeyCode.rightArrow
            try await press(KeyCode.space, " ")
            for _ in 1...8 { try await press(forward, "") }
            viewModel.query = "Entry \(cycle)"
            viewModel.onSearchChanged()
            guard await MemOptBenchmark.wait(10, { !viewModel.hasPendingSearch }) else { throw Failure(description: "a search does not end in cycle \(cycle)") }
            viewModel.clearQuery()
            try await settle(600)

            if cycle.isMultiple(of: 10) {
                let before = try processorTime()
                try await Task.sleep(for: .seconds(2))
                let busy = (try processorTime() - before) / 2
                print(String(format: "PANEL_SOAK cycle %d: %.0f%% of a core while idle, %llu MB", cycle, busy * 100, footprint() / 1_048_576))
                expect(busy < 0.25, "an open panel keeps \(Int(busy * 100))% of a core busy in cycle \(cycle)")
            }
            panel.setPresented(false, animated: false)
            try await settle(900)
            if cycle == 10 { early = footprint() }
        }
        let growth = Int64(footprint()) - Int64(early)
        print("PANEL_SOAK \(growth / 1_048_576) MB more after 30 further cycles")
        expect(growth < 150 * 1_048_576, "memory grows by \(growth / 1_048_576) MB in 30 cycles")
    }

    private static func processorTime() throws -> Double {
        var usage = rusage()
        guard getrusage(RUSAGE_SELF, &usage) == 0 else { throw Failure(description: "no processor time") }
        return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1_000_000
    }

    private static func footprint() -> UInt64 {
        var info = rusage_info_v4()
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) }
        }
        return result == 0 ? info.ri_phys_footprint : 0
    }
}
#endif
