// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

enum Const {
    static let maxPreviewTextLength: Int = 500
    static let maxSearchTextLength: Int = 5000
    static let maxSmartAnalysisLength: Int = 8000
    static let maxPreviewBodyLength: Int = 10000
    nonisolated static let maxSemanticTextLength: Int = 512
    static let semanticCandidateLimit: Int = 800
    static let maxRichTextSanitizeBytes: Int = 512 * 1024
    nonisolated static let largeBlobThreshold: Int = 512 * 1024 // 512KB threshold for offloading binary payloads
    static let maxBase64ImageBytes: Int = 2 * 1024 * 1024 // 2MB cap for base64 image preview
    static let pageSize: Int = 50
    // Script safety
    static let scriptExecutionTimeout: TimeInterval = 5.0  // 5 seconds timeout
    static let scriptMaxInputLength: Int = 100_000         // 100KB max input
    nonisolated static let scriptMaxOutputLength: Int = 100_000        // 100KB max output
}
