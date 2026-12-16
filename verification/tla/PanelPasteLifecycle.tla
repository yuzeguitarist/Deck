------------------------- MODULE PanelPasteLifecycle -------------------------
(***************************************************************************)
(* Models the end-to-end panel paste lifecycle across:                     *)
(* 1. Right-click NSMenu outside narrow sidebar frame (`no-menu-guard`):   *)
(*    clicking "Paste" inside an open context menu must NEVER trigger      *)
(*    outside-click panel dismissal before the menu action executes.       *)
(* 2. macOS 14+/27 cooperative activation (`no-yield`):                    *)
(*    returning focus to `preApp` for paste delivery while Deck is active  *)
(*    (even with Settings open) must yield activation before activating.   *)
(* 3. Shift+Enter OCR plain-text paste (`no-shift-wait`):                  *)
(*    posting synthetic Cmd+V while physical Shift is still held sends     *)
(*    Shift+Cmd+V; waiting for conflicting modifier release avoids it.     *)
(***************************************************************************)
EXTENDS Integers, TLC

CONSTANTS
    Bug \* "none", "no-menu-guard", "no-yield", "no-shift-wait"

VARIABLES
    panelOpen,                 \* BOOLEAN: panel is visible
    menuOpen,                  \* BOOLEAN: right-click NSMenu is tracking
    menuGuardActive,           \* BOOLEAN: overlay/menu guard held on MainWindowController
    settingsWindowOpen,        \* BOOLEAN: Deck Settings window is also open
    frontmostApp,              \* "deck" or "target"
    yieldedActivation,         \* BOOLEAN: NSApp.yieldActivation(to: target) called
    pasteRequested,            \* BOOLEAN: user clicked "Paste" or pressed Shift+Enter
    shiftHeld,                 \* BOOLEAN: physical Shift key still down (from Shift+Enter)
    modifierWaitTimedOut,      \* BOOLEAN: 250ms bounded wait budget expired while Shift stayed held
    pasteDelivered,            \* BOOLEAN: synthetic Cmd+V posted to target
    menuActionCancelled,       \* BOOLEAN: panel dismissed by outside click before menu action
    postedBeforeWaitCompleted, \* BOOLEAN: Cmd+V posted while Shift was held before wait/timeout finished
    postedWhileShiftHeld,      \* BOOLEAN: Cmd+V posted while physical Shift was still held (incl. post-timeout)
    pastedToDeck               \* BOOLEAN: Cmd+V posted while Deck was still frontmost

vars == <<panelOpen, menuOpen, menuGuardActive, settingsWindowOpen, frontmostApp,
          yieldedActivation, pasteRequested, shiftHeld, modifierWaitTimedOut,
          pasteDelivered, menuActionCancelled, postedBeforeWaitCompleted,
          postedWhileShiftHeld, pastedToDeck>>

Init ==
    /\ panelOpen = TRUE
    /\ menuOpen = (Bug = "no-menu-guard")
    /\ menuGuardActive = FALSE
    /\ settingsWindowOpen = TRUE
    /\ frontmostApp = "deck"
    /\ yieldedActivation = FALSE
    /\ pasteRequested = FALSE
    /\ shiftHeld = (Bug = "no-shift-wait")
    /\ modifierWaitTimedOut = FALSE
    /\ pasteDelivered = FALSE
    /\ menuActionCancelled = FALSE
    /\ postedBeforeWaitCompleted = FALSE
    /\ postedWhileShiftHeld = FALSE
    /\ pastedToDeck = FALSE

\* User right-clicks an item in the narrow vertical sidebar; NSMenu opens extending outside panel frame.
OpenContextMenu ==
    /\ panelOpen
    /\ ~menuOpen
    /\ ~pasteRequested
    /\ menuOpen' = TRUE
    /\ menuGuardActive' = (Bug # "no-menu-guard")
    /\ UNCHANGED <<panelOpen, settingsWindowOpen, frontmostApp, yieldedActivation,
                   pasteRequested, shiftHeld, modifierWaitTimedOut, pasteDelivered,
                   menuActionCancelled, postedBeforeWaitCompleted, postedWhileShiftHeld, pastedToDeck>>

\* Global mouse monitor observes leftMouseDown on "Paste" menu item located outside the sidebar frame.
ClickMenuItemOutsidePanelFrame ==
    /\ panelOpen
    /\ menuOpen
    /\ ~pasteRequested
    /\ IF menuGuardActive /\ Bug # "no-menu-guard" THEN
           \* Guard blocks premature outside-click dismiss; NSMenu dispatches Paste action cleanly.
           /\ panelOpen' = FALSE
           /\ menuOpen' = FALSE
           /\ menuGuardActive' = FALSE
           /\ pasteRequested' = TRUE
           /\ menuActionCancelled' = menuActionCancelled
       ELSE
           \* Pre-fix bug: outside click dismisses panel BEFORE NSMenu invokes target-action!
           /\ panelOpen' = FALSE
           /\ menuOpen' = FALSE
           /\ menuGuardActive' = FALSE
           /\ pasteRequested' = FALSE
           /\ menuActionCancelled' = TRUE
    /\ UNCHANGED <<settingsWindowOpen, frontmostApp, yieldedActivation, shiftHeld,
                   modifierWaitTimedOut, pasteDelivered, postedBeforeWaitCompleted,
                   postedWhileShiftHeld, pastedToDeck>>

\* User presses Shift+Enter on an image item with OCR text while Shift is still physically held.
PressShiftEnterPaste ==
    /\ panelOpen
    /\ ~menuOpen
    /\ ~pasteRequested
    /\ panelOpen' = FALSE
    /\ pasteRequested' = TRUE
    /\ shiftHeld' = TRUE
    /\ UNCHANGED <<menuOpen, menuGuardActive, settingsWindowOpen, frontmostApp,
                   yieldedActivation, modifierWaitTimedOut, pasteDelivered,
                   menuActionCancelled, postedBeforeWaitCompleted, postedWhileShiftHeld, pastedToDeck>>

\* User physically releases Shift ~120ms after pressing Shift+Enter.
ReleaseShift ==
    /\ shiftHeld
    /\ shiftHeld' = FALSE
    /\ UNCHANGED <<panelOpen, menuOpen, menuGuardActive, settingsWindowOpen,
                   frontmostApp, yieldedActivation, pasteRequested, modifierWaitTimedOut,
                   pasteDelivered, menuActionCancelled, postedBeforeWaitCompleted,
                   postedWhileShiftHeld, pastedToDeck>>

\* Bounded 250ms modifier-release wait expires if the user keeps holding Shift continuously.
ModifierWaitTimeout ==
    /\ pasteRequested
    /\ ~pasteDelivered
    /\ frontmostApp = "target"
    /\ shiftHeld
    /\ ~modifierWaitTimedOut
    /\ Bug = "none"
    /\ modifierWaitTimedOut' = TRUE
    /\ UNCHANGED <<panelOpen, menuOpen, menuGuardActive, settingsWindowOpen,
                   frontmostApp, yieldedActivation, pasteRequested, shiftHeld,
                   pasteDelivered, menuActionCancelled, postedBeforeWaitCompleted,
                   postedWhileShiftHeld, pastedToDeck>>

\* Deck cooperatively yields activation before activating target app (even with Settings open).
YieldAndActivateTarget ==
    /\ pasteRequested
    /\ ~pasteDelivered
    /\ frontmostApp = "deck"
    /\ IF Bug = "no-yield" THEN
           \* Pre-fix bug: macOS 14+/27 ignores un-yielded activate while Settings becomes key.
           /\ yieldedActivation' = FALSE
           /\ frontmostApp' = "deck"
       ELSE
           /\ yieldedActivation' = TRUE
           /\ frontmostApp' = "target"
    /\ UNCHANGED <<panelOpen, menuOpen, menuGuardActive, settingsWindowOpen,
                   pasteRequested, shiftHeld, modifierWaitTimedOut, pasteDelivered,
                   menuActionCancelled, postedBeforeWaitCompleted, postedWhileShiftHeld, pastedToDeck>>

\* Deliver synthetic Cmd+V once target app is frontmost and conflicting Shift clears (or 250ms budget expires).
PostSyntheticCmdV ==
    /\ pasteRequested
    /\ ~pasteDelivered
    /\ frontmostApp = "target"
    /\ (~shiftHeld \/ modifierWaitTimedOut \/ Bug = "no-shift-wait")
    /\ pasteDelivered' = TRUE
    /\ postedBeforeWaitCompleted' = (postedBeforeWaitCompleted \/ (shiftHeld /\ ~modifierWaitTimedOut))
    /\ postedWhileShiftHeld' = (postedWhileShiftHeld \/ shiftHeld)
    /\ pastedToDeck' = (pastedToDeck \/ (frontmostApp # "target"))
    /\ UNCHANGED <<panelOpen, menuOpen, menuGuardActive, settingsWindowOpen,
                   frontmostApp, yieldedActivation, pasteRequested, shiftHeld,
                   modifierWaitTimedOut, menuActionCancelled>>

Next ==
    \/ OpenContextMenu
    \/ ClickMenuItemOutsidePanelFrame
    \/ PressShiftEnterPaste
    \/ ReleaseShift
    \/ ModifierWaitTimeout
    \/ YieldAndActivateTarget
    \/ PostSyntheticCmdV

Fairness ==
    /\ WF_vars(ClickMenuItemOutsidePanelFrame)
    /\ WF_vars(PressShiftEnterPaste)
    /\ WF_vars(ReleaseShift)
    /\ WF_vars(ModifierWaitTimeout)
    /\ WF_vars(YieldAndActivateTarget)
    /\ WF_vars(PostSyntheticCmdV)

Spec == Init /\ [][Next]_vars /\ Fairness

TypeOK ==
    /\ panelOpen \in BOOLEAN
    /\ menuOpen \in BOOLEAN
    /\ menuGuardActive \in BOOLEAN
    /\ settingsWindowOpen \in BOOLEAN
    /\ frontmostApp \in {"deck", "target"}
    /\ yieldedActivation \in BOOLEAN
    /\ pasteRequested \in BOOLEAN
    /\ shiftHeld \in BOOLEAN
    /\ modifierWaitTimedOut \in BOOLEAN
    /\ pasteDelivered \in BOOLEAN
    /\ menuActionCancelled \in BOOLEAN
    /\ postedBeforeWaitCompleted \in BOOLEAN
    /\ postedWhileShiftHeld \in BOOLEAN
    /\ pastedToDeck \in BOOLEAN

MenuActionNeverCancelledByOutsideClick == ~menuActionCancelled
NoPasteWhileDeckFrontmost == ~pastedToDeck
NoPasteBeforeModifierWaitCompleted == ~postedBeforeWaitCompleted
ShiftHeldDeliveryRequiresTimeout == postedWhileShiftHeld => modifierWaitTimedOut

PasteEventuallyDelivered ==
    pasteRequested ~> pasteDelivered

=============================================================================
