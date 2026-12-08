// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

/// How far the import from one app is.
enum MigrationStatus: Equatable {
    case idle
    case scanning
    case notFound
    case ready(count: Int)
    case importing(progress: ClipboardMigrationProgress)
    case success(count: Int)
    case failed(message: String)

    var isBusy: Bool {
        switch self {
        case .scanning, .importing:
            return true
        default:
            return false
        }
    }

    var isScanSettled: Bool {
        switch self {
        case .idle, .scanning:
            return false
        default:
            return true
        }
    }

    var isDetected: Bool {
        switch self {
        case .ready, .importing, .success, .failed:
            return true
        default:
            return false
        }
    }
}
