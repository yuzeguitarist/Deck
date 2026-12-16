// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

/// Pure state machines governing panel context-menu dismiss guards, cooperative target-app
/// activation, synthetic paste held-modifier waits, and isolated preference suite naming.
enum PasteDeliveryGuardCore {
    struct AppIdentity: Equatable, Sendable {
        let pid: Int32
        let isDeck: Bool
        let isTerminated: Bool

        var isValidPasteTarget: Bool {
            pid > 0 && !isDeck && !isTerminated
        }
    }

    struct OverlayGuard: Equatable, Sendable {
        private(set) var isExternalOverlayActive: Bool = false
        private(set) var activeMenuCount: Int = 0

        var isAnyOverlayActive: Bool {
            isExternalOverlayActive || activeMenuCount > 0
        }

        mutating func setOverlayActive(_ active: Bool) {
            isExternalOverlayActive = active
        }

        mutating func beginContextMenu() {
            activeMenuCount += 1
        }

        mutating func endContextMenu() {
            if activeMenuCount > 0 {
                activeMenuCount -= 1
            }
        }

        /// Clears stale menu tracking on panel dismiss while preserving external overlays (such as
        /// a detached text editor window) owned by their own close callbacks.
        mutating func resetContextMenusForDismiss() {
            activeMenuCount = 0
        }

        func shouldAllowOutsideClickDismiss(
            isPanelVisible: Bool,
            isAuthenticating: Bool,
            justAuthenticated: Bool,
            isPinned: Bool,
            isShowingDeleteConfirm: Bool,
            isPointInsidePanel: Bool,
            isPointInsidePreview: Bool,
            isTextEditorOpen: Bool,
            isPointInsideTextEditor: Bool,
            canCloseUnchangedTextEditor: Bool
        ) -> Bool {
            guard isPanelVisible,
                  !isAuthenticating,
                  !justAuthenticated,
                  !isPinned,
                  !isShowingDeleteConfirm,
                  activeMenuCount == 0 else {
                return false
            }
            if isPointInsidePanel || isPointInsidePreview {
                return false
            }
            if isTextEditorOpen {
                return !isPointInsideTextEditor && canCloseUnchangedTextEditor
            }
            return !isExternalOverlayActive
        }

        func shouldAllowResignKeyDismiss(
            isIsolatedCheckBypass: Bool,
            isAuthenticating: Bool,
            justAuthenticated: Bool,
            isPinned: Bool,
            isShowingDeleteConfirm: Bool,
            isAnimating: Bool,
            isWithinGracePeriod: Bool,
            isPresented: Bool
        ) -> Bool {
            guard !isIsolatedCheckBypass,
                  !isAuthenticating,
                  !justAuthenticated,
                  !isPinned,
                  !isShowingDeleteConfirm,
                  !isAnimating,
                  !isWithinGracePeriod,
                  isPresented,
                  !isAnyOverlayActive else {
                return false
            }
            return true
        }
    }

    enum ActivationStep: Equatable, Sendable {
        case skip
        case yieldThenActivate(pid: Int32)
        case activateDirectly(pid: Int32)
    }

    /// Resolves which external app should receive a future paste when the panel opens.
    /// Never overwrites a valid prior external target with nil when Deck was already frontmost.
    static func resolvePreAppOnShow(
        pendingPreApp: AppIdentity?,
        currentFrontmost: AppIdentity?,
        previousPreApp: AppIdentity?
    ) -> AppIdentity? {
        if let pendingPreApp, pendingPreApp.isValidPasteTarget {
            return pendingPreApp
        }
        if let currentFrontmost, currentFrontmost.isValidPasteTarget {
            return currentFrontmost
        }
        if let previousPreApp, previousPreApp.isValidPasteTarget {
            return previousPreApp
        }
        return nil
    }

    /// Plans focus return to `target`. Cooperative activation (`yieldActivation`) is mandatory
    /// whenever Deck is active or frontmost on macOS 14+; paste delivery overrides other Deck windows
    /// (such as Settings) that became key when the panel closed.
    static func planReturnToPreviousApp(
        target: AppIdentity?,
        frontmost: AppIdentity?,
        deckIsActive: Bool,
        hasOtherDeckKeyWindow: Bool,
        forPasteDelivery: Bool
    ) -> ActivationStep {
        guard let target, target.isValidPasteTarget else {
            return .skip
        }
        if let frontmost, frontmost.pid == target.pid {
            return .skip
        }
        if !forPasteDelivery {
            if hasOtherDeckKeyWindow {
                return .skip
            }
            if let frontmost, !frontmost.isDeck {
                return .skip
            }
        }
        if deckIsActive || frontmost?.isDeck == true {
            return .yieldThenActivate(pid: target.pid)
        }
        return .activateDirectly(pid: target.pid)
    }

    /// Standard synthetic paste timing constants shared with `ClipboardService+Paste`.
    static let keyDownToKeyUpDelayMilliseconds = 20
    static let modifierReleasePollMilliseconds = 10
    static let maxModifierReleaseWaitMilliseconds = 250

    /// Returns hardware modifier bits currently held that are NOT part of the desired paste shortcut
    /// (for example, physical Shift still held immediately after Shift+Enter OCR paste).
    static func conflictingHeldModifiers(
        currentHardwareFlags: UInt64,
        desiredShortcutFlags: UInt64,
        relevantModifierMask: UInt64
    ) -> UInt64 {
        (currentHardwareFlags & relevantModifierMask) & ~desiredShortcutFlags
    }

    /// Whether paste delivery should wait another poll slice for conflicting physical modifiers to clear.
    static func shouldWaitForModifierRelease(
        conflictingFlags: UInt64,
        elapsedMilliseconds: Int,
        maxWaitMilliseconds: Int = maxModifierReleaseWaitMilliseconds
    ) -> Bool {
        conflictingFlags != 0 && elapsedMilliseconds < maxWaitMilliseconds
    }

    /// Builds an isolated `UserDefaults` suite name when `MemOptIsolation` is active so headless
    /// Debug checks never mutate the user's live `com.yuzeguitar.Deck` preferences.
    nonisolated static func isolatedPreferencesSuiteName(
        storageRoot: String?,
        processIdentifier: Int32
    ) -> String? {
        guard let storageRoot, !storageRoot.isEmpty else {
            return nil
        }
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in storageRoot.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        let suffix = String(hash, radix: 16)
        return "com.yuzeguitar.Deck.memopt.\(processIdentifier).\(suffix)"
    }
}
