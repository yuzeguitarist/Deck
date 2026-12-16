// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import Testing

@Suite("PasteDeliveryGuardCore Unit & Property Tests")
struct PasteDeliveryGuardTests {
    private struct SeededRNG {
        var state: UInt64
        mutating func next() -> UInt64 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return state
        }
        mutating func int(in range: ClosedRange<Int>) -> Int {
            let span = UInt64(range.upperBound - range.lowerBound + 1)
            return range.lowerBound + Int(next() % span)
        }
        mutating func bool() -> Bool { (next() & 1) == 1 }
    }

    // MARK: - Split Unit Tests: Right-Click Context Menu Dismiss Guard

    /// Reproduces the WindowServer trace where clicking "Paste" in a sidebar context menu extending
    /// outside the narrow panel frame dismissed the panel 261ms before NSMenu dispatched its action.
    @Test func activeContextMenuBlocksOutsideClickAndResignKeyDismiss() {
        var guardState = PasteDeliveryGuardCore.OverlayGuard()
        #expect(guardState.isAnyOverlayActive == false)

        // Without a menu, clicking outside dismisses the panel.
        #expect(
            guardState.shouldAllowOutsideClickDismiss(
                isPanelVisible: true,
                isAuthenticating: false,
                justAuthenticated: false,
                isPinned: false,
                isShowingDeleteConfirm: false,
                isPointInsidePanel: false,
                isPointInsidePreview: false,
                isTextEditorOpen: false,
                isPointInsideTextEditor: false,
                canCloseUnchangedTextEditor: false
            ) == true
        )

        // Opening context menu (and nested submenu) blocks both outside-click and resign-key dismiss.
        guardState.beginContextMenu()
        guardState.beginContextMenu()
        #expect(guardState.activeMenuCount == 2)
        #expect(guardState.isAnyOverlayActive == true)

        #expect(
            guardState.shouldAllowOutsideClickDismiss(
                isPanelVisible: true,
                isAuthenticating: false,
                justAuthenticated: false,
                isPinned: false,
                isShowingDeleteConfirm: false,
                isPointInsidePanel: false,
                isPointInsidePreview: false,
                isTextEditorOpen: false,
                isPointInsideTextEditor: false,
                canCloseUnchangedTextEditor: false
            ) == false
        )
        #expect(
            guardState.shouldAllowResignKeyDismiss(
                isIsolatedCheckBypass: false,
                isAuthenticating: false,
                justAuthenticated: false,
                isPinned: false,
                isShowingDeleteConfirm: false,
                isAnimating: false,
                isWithinGracePeriod: false,
                isPresented: true
            ) == false
        )

        // Closing submenu leaves outer menu guarded.
        guardState.endContextMenu()
        #expect(guardState.activeMenuCount == 1)
        #expect(guardState.isAnyOverlayActive == true)

        // Closing outer menu restores normal outside-click dismiss; extra close saturates at 0.
        guardState.endContextMenu()
        guardState.endContextMenu()
        #expect(guardState.activeMenuCount == 0)
        #expect(guardState.isAnyOverlayActive == false)
    }

    @Test func overlayGuardAllOutsideClickAndResignKeyBranches() {
        var guardState = PasteDeliveryGuardCore.OverlayGuard()

        // Each single outside-click blocker independently returns false.
        #expect(guardState.shouldAllowOutsideClickDismiss(isPanelVisible: false, isAuthenticating: false, justAuthenticated: false, isPinned: false, isShowingDeleteConfirm: false, isPointInsidePanel: false, isPointInsidePreview: false, isTextEditorOpen: false, isPointInsideTextEditor: false, canCloseUnchangedTextEditor: false) == false)
        #expect(guardState.shouldAllowOutsideClickDismiss(isPanelVisible: true, isAuthenticating: true, justAuthenticated: false, isPinned: false, isShowingDeleteConfirm: false, isPointInsidePanel: false, isPointInsidePreview: false, isTextEditorOpen: false, isPointInsideTextEditor: false, canCloseUnchangedTextEditor: false) == false)
        #expect(guardState.shouldAllowOutsideClickDismiss(isPanelVisible: true, isAuthenticating: false, justAuthenticated: true, isPinned: false, isShowingDeleteConfirm: false, isPointInsidePanel: false, isPointInsidePreview: false, isTextEditorOpen: false, isPointInsideTextEditor: false, canCloseUnchangedTextEditor: false) == false)
        #expect(guardState.shouldAllowOutsideClickDismiss(isPanelVisible: true, isAuthenticating: false, justAuthenticated: false, isPinned: true, isShowingDeleteConfirm: false, isPointInsidePanel: false, isPointInsidePreview: false, isTextEditorOpen: false, isPointInsideTextEditor: false, canCloseUnchangedTextEditor: false) == false)
        #expect(guardState.shouldAllowOutsideClickDismiss(isPanelVisible: true, isAuthenticating: false, justAuthenticated: false, isPinned: false, isShowingDeleteConfirm: true, isPointInsidePanel: false, isPointInsidePreview: false, isTextEditorOpen: false, isPointInsideTextEditor: false, canCloseUnchangedTextEditor: false) == false)
        #expect(guardState.shouldAllowOutsideClickDismiss(isPanelVisible: true, isAuthenticating: false, justAuthenticated: false, isPinned: false, isShowingDeleteConfirm: false, isPointInsidePanel: true, isPointInsidePreview: false, isTextEditorOpen: false, isPointInsideTextEditor: false, canCloseUnchangedTextEditor: false) == false)
        #expect(guardState.shouldAllowOutsideClickDismiss(isPanelVisible: true, isAuthenticating: false, justAuthenticated: false, isPinned: false, isShowingDeleteConfirm: false, isPointInsidePanel: false, isPointInsidePreview: true, isTextEditorOpen: false, isPointInsideTextEditor: false, canCloseUnchangedTextEditor: false) == false)

        // External overlay blocks non-text-editor outside clicks, while text-editor uses its own unchanged check.
        guardState.setOverlayActive(true)
        #expect(guardState.isAnyOverlayActive == true)
        #expect(guardState.shouldAllowOutsideClickDismiss(isPanelVisible: true, isAuthenticating: false, justAuthenticated: false, isPinned: false, isShowingDeleteConfirm: false, isPointInsidePanel: false, isPointInsidePreview: false, isTextEditorOpen: false, isPointInsideTextEditor: false, canCloseUnchangedTextEditor: false) == false)
        #expect(guardState.shouldAllowOutsideClickDismiss(isPanelVisible: true, isAuthenticating: false, justAuthenticated: false, isPinned: false, isShowingDeleteConfirm: false, isPointInsidePanel: false, isPointInsidePreview: false, isTextEditorOpen: true, isPointInsideTextEditor: false, canCloseUnchangedTextEditor: true) == true)
        #expect(guardState.shouldAllowOutsideClickDismiss(isPanelVisible: true, isAuthenticating: false, justAuthenticated: false, isPinned: false, isShowingDeleteConfirm: false, isPointInsidePanel: false, isPointInsidePreview: false, isTextEditorOpen: true, isPointInsideTextEditor: true, canCloseUnchangedTextEditor: true) == false)
        #expect(guardState.shouldAllowOutsideClickDismiss(isPanelVisible: true, isAuthenticating: false, justAuthenticated: false, isPinned: false, isShowingDeleteConfirm: false, isPointInsidePanel: false, isPointInsidePreview: false, isTextEditorOpen: true, isPointInsideTextEditor: false, canCloseUnchangedTextEditor: false) == false)

        // Panel dismiss resets menu tracking but preserves external overlay protection (e.g. open TextEditorWindow).
        guardState.beginContextMenu()
        guardState.resetContextMenusForDismiss()
        #expect(guardState.isExternalOverlayActive == true)
        #expect(guardState.activeMenuCount == 0)
        guardState.setOverlayActive(false)
        #expect(guardState.isExternalOverlayActive == false)

        // Each single resign-key blocker independently returns false; all clear returns true.
        #expect(guardState.shouldAllowResignKeyDismiss(isIsolatedCheckBypass: false, isAuthenticating: false, justAuthenticated: false, isPinned: false, isShowingDeleteConfirm: false, isAnimating: false, isWithinGracePeriod: false, isPresented: true) == true)
        #expect(guardState.shouldAllowResignKeyDismiss(isIsolatedCheckBypass: true, isAuthenticating: false, justAuthenticated: false, isPinned: false, isShowingDeleteConfirm: false, isAnimating: false, isWithinGracePeriod: false, isPresented: true) == false)
        #expect(guardState.shouldAllowResignKeyDismiss(isIsolatedCheckBypass: false, isAuthenticating: true, justAuthenticated: false, isPinned: false, isShowingDeleteConfirm: false, isAnimating: false, isWithinGracePeriod: false, isPresented: true) == false)
        #expect(guardState.shouldAllowResignKeyDismiss(isIsolatedCheckBypass: false, isAuthenticating: false, justAuthenticated: true, isPinned: false, isShowingDeleteConfirm: false, isAnimating: false, isWithinGracePeriod: false, isPresented: true) == false)
        #expect(guardState.shouldAllowResignKeyDismiss(isIsolatedCheckBypass: false, isAuthenticating: false, justAuthenticated: false, isPinned: true, isShowingDeleteConfirm: false, isAnimating: false, isWithinGracePeriod: false, isPresented: true) == false)
        #expect(guardState.shouldAllowResignKeyDismiss(isIsolatedCheckBypass: false, isAuthenticating: false, justAuthenticated: false, isPinned: false, isShowingDeleteConfirm: true, isAnimating: false, isWithinGracePeriod: false, isPresented: true) == false)
        #expect(guardState.shouldAllowResignKeyDismiss(isIsolatedCheckBypass: false, isAuthenticating: false, justAuthenticated: false, isPinned: false, isShowingDeleteConfirm: false, isAnimating: true, isWithinGracePeriod: false, isPresented: true) == false)
        #expect(guardState.shouldAllowResignKeyDismiss(isIsolatedCheckBypass: false, isAuthenticating: false, justAuthenticated: false, isPinned: false, isShowingDeleteConfirm: false, isAnimating: false, isWithinGracePeriod: true, isPresented: true) == false)
        #expect(guardState.shouldAllowResignKeyDismiss(isIsolatedCheckBypass: false, isAuthenticating: false, justAuthenticated: false, isPinned: false, isShowingDeleteConfirm: false, isAnimating: false, isWithinGracePeriod: false, isPresented: false) == false)
    }

    // MARK: - Split Unit Tests: Cooperative Activation & preApp Retention

    @Test func cooperativeActivationYieldsAndOverridesSettingsWindowForPaste() {
        let editor = PasteDeliveryGuardCore.AppIdentity(pid: 4200, isDeck: false, isTerminated: false)
        let deck = PasteDeliveryGuardCore.AppIdentity(pid: 62091, isDeck: true, isTerminated: false)
        let dead = PasteDeliveryGuardCore.AppIdentity(pid: 9999, isDeck: false, isTerminated: true)
        let zeroPID = PasteDeliveryGuardCore.AppIdentity(pid: 0, isDeck: false, isTerminated: false)

        // When Deck is active and Settings became key on panel close:
        // - Plain dismiss (Escape) does NOT steal focus from Settings.
        #expect(
            PasteDeliveryGuardCore.planReturnToPreviousApp(
                target: editor,
                frontmost: deck,
                deckIsActive: true,
                hasOtherDeckKeyWindow: true,
                forPasteDelivery: false
            ) == .skip
        )
        // - Paste delivery MUST yield activation and activate the target editor!
        #expect(
            PasteDeliveryGuardCore.planReturnToPreviousApp(
                target: editor,
                frontmost: deck,
                deckIsActive: true,
                hasOtherDeckKeyWindow: true,
                forPasteDelivery: true
            ) == .yieldThenActivate(pid: 4200)
        )
        // Even if NSApp.isActive flipped false slightly early while frontmost is still Deck, still yield.
        #expect(
            PasteDeliveryGuardCore.planReturnToPreviousApp(
                target: editor,
                frontmost: deck,
                deckIsActive: false,
                hasOtherDeckKeyWindow: false,
                forPasteDelivery: true
            ) == .yieldThenActivate(pid: 4200)
        )
        // If another third-party app is frontmost and Deck is not active:
        // - Paste delivery still activates the target app directly.
        // - Plain dismiss (e.g. clicking another app or Cmd+Tab) must NOT steal focus back to preApp.
        let other = PasteDeliveryGuardCore.AppIdentity(pid: 7777, isDeck: false, isTerminated: false)
        #expect(
            PasteDeliveryGuardCore.planReturnToPreviousApp(
                target: editor,
                frontmost: other,
                deckIsActive: false,
                hasOtherDeckKeyWindow: false,
                forPasteDelivery: true
            ) == .activateDirectly(pid: 4200)
        )
        #expect(
            PasteDeliveryGuardCore.planReturnToPreviousApp(
                target: editor,
                frontmost: other,
                deckIsActive: false,
                hasOtherDeckKeyWindow: false,
                forPasteDelivery: false
            ) == .skip
        )
        // Plain dismiss when Deck is still frontmost (e.g. Escape) yields and returns to preApp.
        #expect(
            PasteDeliveryGuardCore.planReturnToPreviousApp(
                target: editor,
                frontmost: deck,
                deckIsActive: true,
                hasOtherDeckKeyWindow: false,
                forPasteDelivery: false
            ) == .yieldThenActivate(pid: 4200)
        )
        // If target is already frontmost -> skip.
        #expect(
            PasteDeliveryGuardCore.planReturnToPreviousApp(
                target: editor,
                frontmost: editor,
                deckIsActive: false,
                hasOtherDeckKeyWindow: false,
                forPasteDelivery: true
            ) == .skip
        )
        // Invalid targets (nil, Deck, terminated, pid <= 0) -> skip.
        for bad in [nil, deck, dead, zeroPID] {
            #expect(
                PasteDeliveryGuardCore.planReturnToPreviousApp(
                    target: bad,
                    frontmost: deck,
                    deckIsActive: true,
                    hasOtherDeckKeyWindow: false,
                    forPasteDelivery: true
                ) == .skip
            )
        }
    }

    @Test func resolvePreAppPreservesPreviousExternalAppWhenDeckIsFrontmost() {
        let editor = PasteDeliveryGuardCore.AppIdentity(pid: 4200, isDeck: false, isTerminated: false)
        let browser = PasteDeliveryGuardCore.AppIdentity(pid: 5100, isDeck: false, isTerminated: false)
        let deck = PasteDeliveryGuardCore.AppIdentity(pid: 62091, isDeck: true, isTerminated: false)
        let dead = PasteDeliveryGuardCore.AppIdentity(pid: 9999, isDeck: false, isTerminated: true)

        // Priority: pending > currentFrontmost > previousPreApp.
        #expect(PasteDeliveryGuardCore.resolvePreAppOnShow(pendingPreApp: browser, currentFrontmost: editor, previousPreApp: nil) == browser)
        #expect(PasteDeliveryGuardCore.resolvePreAppOnShow(pendingPreApp: deck, currentFrontmost: editor, previousPreApp: browser) == editor)
        // When Deck was already frontmost (e.g. Settings open), preserve last valid external editor.
        #expect(PasteDeliveryGuardCore.resolvePreAppOnShow(pendingPreApp: nil, currentFrontmost: deck, previousPreApp: editor) == editor)
        // Never keep terminated or Deck previousPreApp.
        #expect(PasteDeliveryGuardCore.resolvePreAppOnShow(pendingPreApp: dead, currentFrontmost: deck, previousPreApp: dead) == nil)
        #expect(PasteDeliveryGuardCore.resolvePreAppOnShow(pendingPreApp: nil, currentFrontmost: nil, previousPreApp: deck) == nil)
    }

    // MARK: - Split Unit Tests: Held-Shift Contamination & Isolated Preferences Suite

    /// Reproduces the WindowServer trace where Shift from Shift+Enter was still physically held
    /// 127ms after Enter: conflictingHeldModifiers detects Shift and waits until it clears.
    @Test func conflictingHeldModifiersDetectsShiftForCmdVAndRespectsWaitBudget() {
        let shiftBit: UInt64 = 1 << 17
        let controlBit: UInt64 = 1 << 18
        let optionBit: UInt64 = 1 << 19
        let commandBit: UInt64 = 1 << 20
        let relevant = shiftBit | controlBit | optionBit | commandBit

        // Desired Cmd+V while user still holds Shift from Shift+Enter -> Shift conflicts!
        let conflict = PasteDeliveryGuardCore.conflictingHeldModifiers(
            currentHardwareFlags: shiftBit,
            desiredShortcutFlags: commandBit,
            relevantModifierMask: relevant
        )
        #expect(conflict == shiftBit)
        #expect(PasteDeliveryGuardCore.shouldWaitForModifierRelease(conflictingFlags: conflict, elapsedMilliseconds: 0) == true)
        #expect(PasteDeliveryGuardCore.shouldWaitForModifierRelease(conflictingFlags: conflict, elapsedMilliseconds: 249) == true)
        #expect(PasteDeliveryGuardCore.shouldWaitForModifierRelease(conflictingFlags: conflict, elapsedMilliseconds: 250) == false)

        // Once Shift is released, no conflict remains -> post immediately.
        let cleared = PasteDeliveryGuardCore.conflictingHeldModifiers(
            currentHardwareFlags: 0,
            desiredShortcutFlags: commandBit,
            relevantModifierMask: relevant
        )
        #expect(cleared == 0)
        #expect(PasteDeliveryGuardCore.shouldWaitForModifierRelease(conflictingFlags: cleared, elapsedMilliseconds: 0) == false)

        // If target shortcut itself wants Cmd+Shift+V, held Shift is NOT conflicting.
        let shiftWanted = PasteDeliveryGuardCore.conflictingHeldModifiers(
            currentHardwareFlags: shiftBit | commandBit,
            desiredShortcutFlags: shiftBit | commandBit,
            relevantModifierMask: relevant
        )
        #expect(shiftWanted == 0)

        // Unrelated hardware flags outside relevantModifierMask are ignored.
        let capsLockBit: UInt64 = 1 << 16
        #expect(
            PasteDeliveryGuardCore.conflictingHeldModifiers(
                currentHardwareFlags: capsLockBit,
                desiredShortcutFlags: commandBit,
                relevantModifierMask: relevant
            ) == 0
        )

        #expect(PasteDeliveryGuardCore.keyDownToKeyUpDelayMilliseconds == 20)
        #expect(PasteDeliveryGuardCore.modifierReleasePollMilliseconds == 10)
        #expect(PasteDeliveryGuardCore.maxModifierReleaseWaitMilliseconds == 250)
    }

    @Test func isolatedPreferencesSuiteNameIsolatesMemOptRunsFromLiveDomain() {
        #expect(PasteDeliveryGuardCore.isolatedPreferencesSuiteName(storageRoot: nil, processIdentifier: 100) == nil)
        #expect(PasteDeliveryGuardCore.isolatedPreferencesSuiteName(storageRoot: "", processIdentifier: 100) == nil)

        let suiteA = PasteDeliveryGuardCore.isolatedPreferencesSuiteName(storageRoot: "/tmp/deck-a", processIdentifier: 100)
        let suiteB = PasteDeliveryGuardCore.isolatedPreferencesSuiteName(storageRoot: "/tmp/deck-b", processIdentifier: 100)
        let suiteC = PasteDeliveryGuardCore.isolatedPreferencesSuiteName(storageRoot: "/tmp/deck-a", processIdentifier: 101)
        #expect(suiteA != nil)
        #expect(suiteA?.hasPrefix("com.yuzeguitar.Deck.memopt.100.") == true)
        #expect(suiteA != "com.yuzeguitar.Deck")
        #expect(suiteA != suiteB)
        #expect(suiteA != suiteC)
    }

    // MARK: - Property-Based Tests (2,000+ Randomized Trials)

    @Test func propertyOverlayAndMenuGuardInvariantsUnderRandomEventStreams() {
        var rng = SeededRNG(state: 0xC0FF_EE00_1234_5678)
        var guardState = PasteDeliveryGuardCore.OverlayGuard()

        for _ in 0..<2_000 {
            switch rng.int(in: 0...4) {
            case 0: guardState.beginContextMenu()
            case 1: guardState.endContextMenu()
            case 2: guardState.setOverlayActive(rng.bool())
            case 3: guardState.resetContextMenusForDismiss()
            default: break
            }

            #expect(guardState.activeMenuCount >= 0)
            if guardState.activeMenuCount > 0 {
                #expect(guardState.isAnyOverlayActive == true)
                let outsideDismiss = guardState.shouldAllowOutsideClickDismiss(
                    isPanelVisible: true,
                    isAuthenticating: false,
                    justAuthenticated: false,
                    isPinned: false,
                    isShowingDeleteConfirm: false,
                    isPointInsidePanel: false,
                    isPointInsidePreview: false,
                    isTextEditorOpen: rng.bool(),
                    isPointInsideTextEditor: false,
                    canCloseUnchangedTextEditor: true
                )
                let resignDismiss = guardState.shouldAllowResignKeyDismiss(
                    isIsolatedCheckBypass: false,
                    isAuthenticating: false,
                    justAuthenticated: false,
                    isPinned: false,
                    isShowingDeleteConfirm: false,
                    isAnimating: false,
                    isWithinGracePeriod: false,
                    isPresented: true
                )
                #expect(outsideDismiss == false)
                #expect(resignDismiss == false)
            }
        }
    }

    @Test func propertyTargetResolutionAndModifierSanitizationInvariants() {
        var rng = SeededRNG(state: 0xFACE_B00C_4242_1337)
        for _ in 0..<2_000 {
            func randomApp() -> PasteDeliveryGuardCore.AppIdentity? {
                guard rng.bool() else { return nil }
                return .init(
                    pid: Int32(rng.int(in: 0...99_999)),
                    isDeck: rng.bool(),
                    isTerminated: rng.bool()
                )
            }
            let pending = randomApp()
            let frontmost = randomApp()
            let previous = randomApp()

            if let resolved = PasteDeliveryGuardCore.resolvePreAppOnShow(
                pendingPreApp: pending,
                currentFrontmost: frontmost,
                previousPreApp: previous
            ) {
                #expect(resolved.isValidPasteTarget)
                #expect(!resolved.isDeck)
                #expect(!resolved.isTerminated)
                #expect(resolved.pid > 0)
            }

            let target = randomApp()
            let deckActive = rng.bool()
            let otherDeckKey = rng.bool()
            let forPaste = rng.bool()
            let step = PasteDeliveryGuardCore.planReturnToPreviousApp(
                target: target,
                frontmost: frontmost,
                deckIsActive: deckActive,
                hasOtherDeckKeyWindow: otherDeckKey,
                forPasteDelivery: forPaste
            )
            if let target, target.isValidPasteTarget, frontmost?.pid != target.pid, forPaste, deckActive {
                #expect(step == .yieldThenActivate(pid: target.pid))
            }
            if !forPaste, let frontmost, !frontmost.isDeck {
                #expect(step == .skip)
            }
            if case .yieldThenActivate(let pid) = step {
                #expect(pid == target?.pid && target?.isValidPasteTarget == true)
            }

            let hw = rng.next()
            let desired = rng.next()
            let mask = rng.next()
            let conflict = PasteDeliveryGuardCore.conflictingHeldModifiers(
                currentHardwareFlags: hw,
                desiredShortcutFlags: desired,
                relevantModifierMask: mask
            )
            #expect((conflict & desired) == 0)
            #expect((conflict & ~mask) == 0)
            #expect((conflict & ~hw) == 0)
        }
    }
}
