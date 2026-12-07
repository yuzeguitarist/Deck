// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

/// Compile-time feature flags, independent of UserDefaults; used to fully disable features that are not ready before App Store release.
enum DeckBuildFlags {
    /// When `false`, iCloud CloudKit sync never runs (no `CKContainer` access, no sync Task dispatch).
    /// Set to `true` when enabling iCloud for release, together with Capabilities / entitlements.
    nonisolated static let isCloudSyncCompiledIn = false
}
