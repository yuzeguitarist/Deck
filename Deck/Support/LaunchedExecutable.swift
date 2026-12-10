// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Darwin
import Foundation

/// The executable this process was started from. An update may put another version in its place while Deck
/// runs; a process started from the same path then is not this version and may not understand it.
nonisolated enum LaunchedExecutable {
    private struct Identity: Equatable {
        var device: Int64
        var inode: UInt64
        var size: Int64
        var modified: Int
        var modifiedNanoseconds: Int
    }

    private static let atLaunch = identity()

    /// Notes the executable as it is now; call it first thing at launch.
    static func record() {
        _ = atLaunch
    }

    /// Whether the file at the executable's path is still the one this process was started from.
    static var isUnchanged: Bool {
        guard let atLaunch, let now = identity() else { return false }
        return atLaunch == now
    }

    private static func identity() -> Identity? {
        guard let path = Bundle.main.executablePath else { return nil }
        var info = stat()
        guard stat(path, &info) == 0 else { return nil }
        return Identity(
            device: Int64(info.st_dev), inode: UInt64(info.st_ino), size: Int64(info.st_size),
            modified: info.st_mtimespec.tv_sec, modifiedNanoseconds: info.st_mtimespec.tv_nsec
        )
    }
}
