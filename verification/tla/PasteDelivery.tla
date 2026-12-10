--------------------------- MODULE PasteDelivery ----------------------------
(***************************************************************************)
(* Models three critical runtime concurrency state machines:               *)
(* 1. Serialized paste queue delivery (CL-01, CL-09): pasteboard write     *)
(*    must succeed and previous Cmd+V keystroke must finish before next    *)
(*    item overwrites the pasteboard.                                      *)
(* 2. Typing Paste target binding (CL-02): focus change aborts typing      *)
(*    immediately so no character is ever typed into a different app.      *)
(* 3. AgentToolBridge turn-ID guard across await suspension (CLI-08):      *)
(*    ending/starting a turn during await rejects the stale tool call.     *)
(***************************************************************************)
EXTENDS Integers, FiniteSets, TLC

CONSTANTS
    Bug \* "none", "unserialized-queue", "focus-leak", "turn-swap"

VARIABLES
    \* Paste queue state
    pbItem,              \* 0 (empty) or 1..2 currently on NSPasteboard
    inFlightPaste,       \* 0 (none) or 1..2 scheduled for Cmd+V
    nextQueueIdx,        \* 1..3
    overwrittenInFlight, \* BOOLEAN: pasteboard overwritten while another paste was in flight
    \* Typing paste state
    typingActive,        \* BOOLEAN
    typingTargetApp,     \* "appA"
    frontmostApp,        \* "appA", "appB"
    typedWrongApp,       \* BOOLEAN
    \* AgentToolBridge turn state
    activeTurnId,        \* 0 (none) or 1..2
    suspendedCallTurnId, \* 0 (none) or 1..2
    staleCallExecuted    \* BOOLEAN

vars == <<pbItem, inFlightPaste, nextQueueIdx, overwrittenInFlight,
          typingActive, typingTargetApp, frontmostApp, typedWrongApp,
          activeTurnId, suspendedCallTurnId, staleCallExecuted>>

Init ==
    /\ pbItem = 0
    /\ inFlightPaste = 0
    /\ nextQueueIdx = 1
    /\ overwrittenInFlight = FALSE
    /\ typingActive = TRUE
    /\ typingTargetApp = "appA"
    /\ frontmostApp = "appA"
    /\ typedWrongApp = FALSE
    /\ activeTurnId = 1
    /\ suspendedCallTurnId = 0
    /\ staleCallExecuted = FALSE

(* --- Paste Queue (CL-09) --- *)
QueuePasteNext ==
    /\ nextQueueIdx <= 2
    /\ (inFlightPaste = 0 \/ Bug = "unserialized-queue")
    /\ overwrittenInFlight' = (overwrittenInFlight \/ (inFlightPaste # 0 /\ pbItem # nextQueueIdx))
    /\ pbItem' = nextQueueIdx
    /\ inFlightPaste' = nextQueueIdx
    /\ nextQueueIdx' = nextQueueIdx + 1
    /\ UNCHANGED <<typingActive, typingTargetApp, frontmostApp, typedWrongApp,
                   activeTurnId, suspendedCallTurnId, staleCallExecuted>>

QueueFinishKeystroke ==
    /\ inFlightPaste # 0
    /\ inFlightPaste' = 0
    /\ UNCHANGED <<pbItem, nextQueueIdx, overwrittenInFlight,
                   typingActive, typingTargetApp, frontmostApp, typedWrongApp,
                   activeTurnId, suspendedCallTurnId, staleCallExecuted>>

(* --- Typing Paste Focus Guard (CL-02) --- *)
FocusSteal ==
    /\ frontmostApp = "appA"
    /\ frontmostApp' = "appB"
    /\ UNCHANGED <<pbItem, inFlightPaste, nextQueueIdx, overwrittenInFlight,
                   typingActive, typingTargetApp, typedWrongApp,
                   activeTurnId, suspendedCallTurnId, staleCallExecuted>>

TypeNextCharacter ==
    /\ typingActive
    /\ IF frontmostApp # typingTargetApp /\ Bug # "focus-leak" THEN
           /\ typingActive' = FALSE
           /\ typedWrongApp' = typedWrongApp
       ELSE
           /\ typingActive' = TRUE
           /\ typedWrongApp' = (typedWrongApp \/ (frontmostApp # typingTargetApp))
    /\ UNCHANGED <<pbItem, inFlightPaste, nextQueueIdx, overwrittenInFlight,
                   typingTargetApp, frontmostApp, activeTurnId, suspendedCallTurnId, staleCallExecuted>>

(* --- AgentToolBridge Turn Guard (CLI-08) --- *)
BridgeSuspendCall ==
    /\ activeTurnId # 0
    /\ suspendedCallTurnId = 0
    /\ suspendedCallTurnId' = activeTurnId
    /\ UNCHANGED <<pbItem, inFlightPaste, nextQueueIdx, overwrittenInFlight,
                   typingActive, typingTargetApp, frontmostApp, typedWrongApp,
                   activeTurnId, staleCallExecuted>>

BridgeEndAndStartNewTurn ==
    /\ activeTurnId = 1
    /\ activeTurnId' = 2
    /\ UNCHANGED <<pbItem, inFlightPaste, nextQueueIdx, overwrittenInFlight,
                   typingActive, typingTargetApp, frontmostApp, typedWrongApp,
                   suspendedCallTurnId, staleCallExecuted>>

BridgeResumeCall ==
    /\ suspendedCallTurnId # 0
    /\ IF activeTurnId = suspendedCallTurnId THEN
           /\ staleCallExecuted' = staleCallExecuted
       ELSE IF Bug = "turn-swap" THEN
           (* CLI-08 bug: checks only turn != nil, not turn.id == capturedTurnId *)
           /\ staleCallExecuted' = (staleCallExecuted \/ (activeTurnId # 0))
       ELSE
           /\ staleCallExecuted' = staleCallExecuted
    /\ suspendedCallTurnId' = 0
    /\ UNCHANGED <<pbItem, inFlightPaste, nextQueueIdx, overwrittenInFlight,
                   typingActive, typingTargetApp, frontmostApp, typedWrongApp, activeTurnId>>

Next ==
    \/ QueuePasteNext \/ QueueFinishKeystroke
    \/ FocusSteal \/ TypeNextCharacter
    \/ BridgeSuspendCall \/ BridgeEndAndStartNewTurn \/ BridgeResumeCall

Spec == Init /\ [][Next]_vars

Invariant ==
    /\ ~overwrittenInFlight
    /\ ~typedWrongApp
    /\ ~staleCallExecuted
=============================================================================
