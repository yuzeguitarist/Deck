// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#if DEBUG
// Hands the process over as ProcessRenewal does (DECK_MEMOPT_SCENARIO=renewal) and checks that the new
// process records what was copied while it took over. The first process copies, stops recording, copies
// again and hands over; the second waits for it, starts recording and must find both copies in the
// history. The second process writes its verdict to DECK_MEMOPT_OUTPUT, because LaunchServices starts it.
// With DECK_MEMOPT_RUN=take-back the second process does not finish launching in time: the first must go
// on recording, end the second, and write the verdict itself.
// Set DECK_MEMOPT_PASTEBOARD to a name, CFFIXED_USER_HOME to an empty folder and DECK_MEMOPT_OUTPUT to a file.

import AppKit

@MainActor
enum RenewalCheck {
    struct Failure: Error, CustomStringConvertible {
        var description: String
    }

    private static let environment = ProcessInfo.processInfo.environment

    static func run(manager: DeckSQLManager) async throws {
        guard let name = environment["DECK_MEMOPT_PASTEBOARD"], environment["CFFIXED_USER_HOME"] != nil,
              let output = environment["DECK_MEMOPT_OUTPUT"], !output.isEmpty else {
            throw Failure(description: "set DECK_MEMOPT_PASTEBOARD, CFFIXED_USER_HOME and DECK_MEMOPT_OUTPUT")
        }
        DeckUserDefaults.soundEnabled = false
        DeckUserDefaults.enableLinkPreview = false
        NSApp.setActivationPolicy(.accessory)
        let pasteboard = NSPasteboard(name: NSPasteboard.Name(name))
        let service = ClipboardService.shared

        if let previous = ProcessRenewal.previousProcess {
            // The second process.
            await withCheckedContinuation { done in ProcessRenewal.whenExited(previous) { done.resume() } }
            let state = ProcessRenewal.takePreviousClipboardState()
            // The first process waited three seconds after that copy.
            let knowsTime = state?.copied.map { $0.timeIntervalSinceNow < -3 } ?? false
            if let state { service.changeCount = state.changeCount }
            service.startListening()
            try await Task.sleep(for: .seconds(3))
            let texts = await manager.fetchAll(limit: 10).map(\.searchText)
            let verdict = texts.contains("Copied while the process was handed over")
                && texts.contains("Copied before the renewal") && knowsTime
                ? "RENEWAL_OK" : "RENEWAL_FAIL history: \(texts), time of the last copy: \(String(describing: state?.copied))"
            try verdict.write(toFile: output, atomically: true, encoding: .utf8)
            return
        }

        service.startListening()
        pasteboard.clearContents()
        pasteboard.setString("Copied before the renewal", forType: .string)
        try await Task.sleep(for: .seconds(3))
        guard await manager.fetchAll(limit: 10).map(\.searchText).contains("Copied before the renewal") else {
            throw Failure(description: "the first copy was not recorded")
        }
        var successor = environment
        successor["DECK_MEMOPT_SCENARIO"] = "renewal"
        if environment["DECK_MEMOPT_RUN"] == "take-back" {
            successor["DECK_MEMOPT_STALL_LAUNCH"] = "1"
            ProcessRenewal.shared.handOver(environment: successor)
            // This process records on while the new one launches.
            pasteboard.clearContents()
            pasteboard.setString("Copied while the process was handed over", forType: .string)
            try await checkTakeBack(pasteboard: pasteboard, manager: manager, output: output)
            return
        }
        // What the gap between the two processes would let through, if anything did.
        service.stopListening()
        pasteboard.clearContents()
        pasteboard.setString("Copied while the process was handed over", forType: .string)
        ProcessRenewal.shared.handOver(environment: successor)
        // ProcessRenewal ends this process once the new one runs.
        try await Task.sleep(for: .seconds(20))
        throw Failure(description: "the new process did not start")
    }

    /// The successor finishes launching only after the launch time: this process must record what was copied
    /// meanwhile, go on recording, and the successor must end without ending this one.
    private static func checkTakeBack(pasteboard: NSPasteboard, manager: DeckSQLManager, output: String) async throws {
        guard try await recorded("Copied while the process was handed over", in: manager, within: 20) else {
            throw Failure(description: "what was copied while the new process launched was not recorded")
        }
        try await Task.sleep(for: .seconds(18))
        guard !ClipboardService.shared.isHandedOver else {
            throw Failure(description: "the process stopped recording although the hand-over did not happen")
        }
        pasteboard.clearContents()
        pasteboard.setString("Copied after the hand-over was given up", forType: .string)
        // Polling waits up to fifteen seconds while nobody uses the Mac.
        guard try await recorded("Copied after the hand-over was given up", in: manager, within: 20) else {
            throw Failure(description: "the process does not record after the hand-over was given up")
        }
        for _ in 0..<600 {
            let successorStillRunning: Bool
            if let pid = ProcessRenewal.shared.lastSuccessorPID {
                successorStillRunning = NSRunningApplication(processIdentifier: pid)?.isTerminated == false
            } else {
                successorStillRunning = true
            }
            if !successorStillRunning {
                try "RENEWAL_TAKE_BACK_OK".write(toFile: output, atomically: true, encoding: .utf8)
                return
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw Failure(description: "the successor still runs a minute after the hand-over was given up")
    }

    /// Whether `text` is in the history within `seconds`.
    private static func recorded(_ text: String, in manager: DeckSQLManager, within seconds: Int) async throws -> Bool {
        for _ in 0..<(seconds * 10) {
            if await manager.fetchAll(limit: 10).map(\.searchText).contains(text) { return true }
            try await Task.sleep(for: .milliseconds(100))
        }
        return false
    }
}
#endif
