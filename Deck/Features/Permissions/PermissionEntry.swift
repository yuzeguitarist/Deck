// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CoreGraphics
import Foundation

/// Deck's entry in a list of System Settings › Privacy & Security.
nonisolated enum PermissionEntry {
    /// The names that `tccutil` has for the lists.
    enum List: String {
        case accessibility = "Accessibility"
        case postEvent = "PostEvent"
        case inputMonitoring = "ListenEvent"
    }

    /// An entry from a Deck with another signature stays in the list without any effect, and a new one cannot replace it.
    ///
    /// - Returns: Whether the list has no entry of Deck any more.
    @discardableResult
    @concurrent static func remove(from list: List) async -> Bool {
        guard let identifier = Bundle.main.bundleIdentifier else { return false }
        do {
            let status = try run(URL(fileURLWithPath: "/usr/bin/tccutil"), ["reset", list.rawValue, identifier])
            await log.info("\(list.rawValue) permission: removed the old entry, status \(status)")
            return status == EXIT_SUCCESS
        } catch {
            await log.error("\(list.rawValue) permission: could not remove the old entry: \(error)")
            return false
        }
    }

    /// Deck started with this asks for Input Monitoring and ends, successfully if Deck may have it.
    static let askArgument = "--ask-for-input-monitoring"

    /// Asks for Input Monitoring, which puts Deck into the list with its switch off. macOS answers a process that has asked
    /// before without a look at the list, so once the entry is gone only a new process can ask.
    ///
    /// - Returns: Whether Deck has the permission already.
    @concurrent static func askForInputMonitoring() async -> Bool {
        // After an update the executable may be a Deck that does not know the argument.
        guard LaunchedExecutable.isUnchanged, let executable = Bundle.main.executableURL else {
            return CGRequestListenEventAccess()
        }
        do {
            return try run(executable, [askArgument]) == EXIT_SUCCESS
        } catch {
            await log.error("Input Monitoring permission: could not ask from a new process: \(error)")
            return false
        }
    }

    private static func run(_ executable: URL, _ arguments: [String]) throws -> Int32 {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus
    }
}
