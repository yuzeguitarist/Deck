// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import Testing

/// What `CloudLink` must not write. The link itself needs iCloud, so its source is read.
struct CloudLinkSourceTests {
    /// The engine stops the app when a task that began in one of its events asks it to send, to fetch or to cancel:
    /// "Cannot await a call into CKSyncEngine from within a delegate callback". Such a task is not seen where it is
    /// written, so every such call goes through a detached task, which is written once for each, on one line.
    @Test func theEngineIsAskedFromDetachedTasksOnly() throws {
        let folder = URL(filePath: #filePath).deletingLastPathComponent()
            .appending(path: "../../Sources/DeckSync/Cloud").standardizedFileURL
        let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
        let lines = try files.filter { $0.pathExtension == "swift" }
            .flatMap { try String(contentsOf: $0, encoding: .utf8).split(separator: "\n") }
        #expect(lines.count > 500)
        for call in [".sendChanges(", ".fetchChanges(", ".cancelOperations("] {
            for line in lines {
                for place in line.ranges(of: call) {
                    #expect(line[..<place.lowerBound].contains("Task.detached {"), "\(call) outside a detached task")
                }
            }
        }
    }
}
