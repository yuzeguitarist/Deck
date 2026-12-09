// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

/// Work that lives only in this process and would be lost with it, such as a copy that is still being saved
/// or a rule that still runs on it. `ProcessRenewal` hands over only while none is under way.
@MainActor
enum UnfinishedWork {
    private static var count = 0
    /// Counts every piece that ever began, so that one that began and ended meanwhile is noticed too.
    private(set) static var begun: UInt64 = 0

    static var isEmpty: Bool { count == 0 }

    static func begin() {
        count += 1
        begun &+= 1
    }

    static func end() {
        count = max(0, count - 1)
    }
}
