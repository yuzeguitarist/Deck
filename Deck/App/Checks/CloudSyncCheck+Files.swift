// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#if DEBUG
import DeckSync
import Foundation

extension CloudSyncCheck {
    /// All bytes of data that is given as data or as a file.
    nonisolated static func bytes(_ original: Original?) throws -> Data? {
        switch original {
        case .data(let data): data
        case .file(let url): try Data(contentsOf: url)
        case nil: nil
        }
    }
}
#endif
