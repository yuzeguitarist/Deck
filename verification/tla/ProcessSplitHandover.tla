---------------------- MODULE ProcessSplitHandover ----------------------
(***************************************************************************)
(* Wave 2 Architecture Model: Pure-C `DeckAgent` Daemon (1.6-3.4 MB) +     *)
(* Ephemeral `DeckUI` (AppKit/SwiftUI) Bi-Directional Handover Protocol.   *)
(*                                                                         *)
(* Models:                                                                 *)
(*  1. Deep-idle steady state: `DeckUI` is exited; `DeckAgent` owns        *)
(*     clipboard capture via `com.apple.pasteboard.1` XPC push (0 polling  *)
(*     timers, 0 wakeups) and global hotkey registration.                  *)
(*  2. Hotkey / on-demand wake: `DeckAgent` spawns `DeckUI` while keeping  *)
(*     exclusive clipboard ownership until `DeckUI` completes startup and  *)
(*     acquires the capture lease atomically (waiting for `agentInFlight`  *)
(*     to drain so no copy is lost or duplicated).                         *)
(*  3. Active `DeckUI` session: `DeckUI` captures rich clips, commits      *)
(*     each generation durably to shared SQLite WAL (`dbCommittedGen`),    *)
(*     and serves UI/hotkeys.                                              *)
(*  4. Deep-idle teardown: `DeckUI` drains in-flight capture, hands        *)
(*     capture & hotkey lease back to `DeckAgent` with its tracked gen,    *)
(*     and exits cleanly. `DeckAgent` re-arms XPC push and runs a          *)
(*     one-shot reconcile (`agentTracked < pbGen`).                        *)
(*  5. Crash-safe recovery: `DeckUI` may crash at ANY point (spawning,     *)
(*     running, or handing back). `DeckAgent` observes `PROC_EXIT` /       *)
(*     spawn timeout, reclaims ownership from `dbCommittedGen` (the        *)
(*     durable SQLite WAL watermark, NOT stale launch `handoffGen`),       *)
(*     re-arms XPC push, and reconciles any copy missed during the crash.  *)
(*                                                                         *)
(* Safety invariants:                                                      *)
(*  - NoDuplicateCapture: no generation is ever recorded twice.            *)
(*  - SingleActiveRecorder: at most one process holds capture lease.       *)
(*  - SingleUIInstance: rapid hotkeys never spawn >1 concurrent DeckUI.    *)
(*  - ZeroIdleWakeups: settled deep-idle has UI exited, XPC healthy,       *)
(*    and zero periodic polling timers armed.                              *)
(*  - CrashSafeRecoverySafety: once UI is exited/crashed and agent has     *)
(*    reclaimed, hotkey & capture ownership belong solely to DeckAgent.    *)
(*                                                                         *)
(* Liveness / Temporal properties (under weak fairness of protocol steps): *)
(*  - EventuallyCapturesLatest (NoLostCopy): every clipboard generation    *)
(*    is eventually durably recorded even across spawn/exit/crash.         *)
(*  - CrashAlwaysRecovers (CrashSafeRecovery): any UI crash eventually     *)
(*    returns DeckAgent to healthy owning state with latest copy captured. *)
(*                                                                         *)
(* Bug injection modes (`Bug` constant):                                   *)
(*  - "none": verified safe protocol                                       *)
(*  - "dual-recorder": UI starts capturing before Agent releases lease     *)
(*    -> violates SingleActiveRecorder / NoDuplicateCapture                *)
(*  - "stale-crash-gen": on UI crash, Agent resumes from launch handoffGen *)
(*    instead of SQLite WAL dbCommittedGen -> violates NoDuplicateCapture  *)
(*  - "crash-strands-agent": Agent does not reclaim lease on UI crash      *)
(*    -> violates EventuallyCapturesLatest & CrashAlwaysRecovers           *)
(*  - "gap-on-exit": UI exits without waking Agent / reconciling           *)
(*    -> violates EventuallyCapturesLatest (NoLostCopy)                    *)
(*  - "idle-polls": deep-idle Agent keeps periodic poll timer armed        *)
(*    -> violates ZeroIdleWakeups                                          *)
(*  - "double-spawn": second hotkey during spawn launches second UI        *)
(*    -> violates SingleUIInstance                                         *)
(***************************************************************************)
EXTENDS Integers, FiniteSets, TLC

CONSTANTS
    MaxGen, \* Max clipboard generations in bounded model (e.g. 3)
    Bug     \* "none" or one of the 6 deliberate bug modes above

VARIABLES
    pbGen,            \* 0..MaxGen: current system NSPasteboard changeCount
    dbCommittedGen,   \* 0..MaxGen: highest generation durably committed to SQLite WAL
    recordedBag,      \* [1..MaxGen -> 0..2]: commit count per generation (must stay <= 1!)
    owner,            \* "agent" | "ui" | "none" (exclusive capture lease)
    hotkeyOwner,      \* "agent" | "ui"
    uiState,          \* "exited" | "spawning" | "running" | "handing_back" | "crashed"
    uiCount,          \* 0..2: number of live UI processes (must stay <= 1!)
    agentTracked,     \* 0..MaxGen: Agent's last acknowledged generation
    uiTracked,        \* 0..MaxGen: UI's last acknowledged generation
    handoffGen,       \* 0..MaxGen: generation passed across last Agent<->UI handover
    agentInFlight,    \* 0..MaxGen: 0 if idle, else generation currently being captured by Agent
    uiInFlight,       \* 0..MaxGen: 0 if idle, else generation currently being captured by UI
    agentXpcHealthy,  \* BOOLEAN: Agent subscribed to com.apple.pasteboard.1 XPC push
    agentPollArmed,   \* BOOLEAN: fallback periodic poll timer armed on Agent
    agentPendingCheck,\* BOOLEAN: one-shot XPC/reconcile wakeup queued on Agent
    uiPendingCheck,   \* BOOLEAN: one-shot XPC/reconcile wakeup queued on UI
    hotkeyPending,    \* BOOLEAN: user pressed global hotkey requesting DeckUI
    crashesLeft       \* 0..1: bounded crash fault budget so liveness holds

vars == <<
    pbGen, dbCommittedGen, recordedBag, owner, hotkeyOwner, uiState, uiCount,
    agentTracked, uiTracked, handoffGen, agentInFlight, uiInFlight,
    agentXpcHealthy, agentPollArmed, agentPendingCheck, uiPendingCheck,
    hotkeyPending, crashesLeft
>>

Gens == 1..MaxGen

TypeOK ==
    /\ pbGen \in 0..MaxGen
    /\ dbCommittedGen \in 0..MaxGen
    /\ recordedBag \in [Gens -> 0..2]
    /\ owner \in {"agent", "ui", "none"}
    /\ hotkeyOwner \in {"agent", "ui"}
    /\ uiState \in {"exited", "spawning", "running", "handing_back", "crashed"}
    /\ uiCount \in 0..2
    /\ agentTracked \in 0..MaxGen
    /\ uiTracked \in 0..MaxGen
    /\ handoffGen \in 0..MaxGen
    /\ agentInFlight \in 0..MaxGen
    /\ uiInFlight \in 0..MaxGen
    /\ agentXpcHealthy \in BOOLEAN
    /\ agentPollArmed \in BOOLEAN
    /\ agentPendingCheck \in BOOLEAN
    /\ uiPendingCheck \in BOOLEAN
    /\ hotkeyPending \in BOOLEAN
    /\ crashesLeft \in 0..1

Init ==
    /\ pbGen = 0
    /\ dbCommittedGen = 0
    /\ recordedBag = [g \in Gens |-> 0]
    /\ owner = "agent"
    /\ hotkeyOwner = "agent"
    /\ uiState = "exited"
    /\ uiCount = 0
    /\ agentTracked = 0
    /\ uiTracked = 0
    /\ handoffGen = 0
    /\ agentInFlight = 0
    /\ uiInFlight = 0
    /\ agentXpcHealthy = TRUE
    /\ agentPollArmed = (Bug = "idle-polls")
    /\ agentPendingCheck = FALSE
    /\ uiPendingCheck = FALSE
    /\ hotkeyPending = FALSE
    /\ crashesLeft = 1

-----------------------------------------------------------------------------
(* Environment Actions *)

(* User copies new content onto NSPasteboard; pboard XPC notifies active subscriber. *)
UserCopy ==
    /\ pbGen < MaxGen
    /\ pbGen' = pbGen + 1
    /\ agentPendingCheck' = IF owner = "agent" /\ agentXpcHealthy THEN TRUE ELSE agentPendingCheck
    /\ uiPendingCheck' = IF owner = "ui" /\ uiState = "running" THEN TRUE ELSE uiPendingCheck
    /\ UNCHANGED <<dbCommittedGen, recordedBag, owner, hotkeyOwner, uiState, uiCount,
                   agentTracked, uiTracked, handoffGen, agentInFlight, uiInFlight,
                   agentXpcHealthy, agentPollArmed, hotkeyPending, crashesLeft>>

(* User presses global hotkey to open DeckUI. *)
UserHotkey ==
    /\ ~hotkeyPending
    /\ uiState \in {"exited", "spawning"}
    /\ hotkeyPending' = TRUE
    /\ UNCHANGED <<pbGen, dbCommittedGen, recordedBag, owner, hotkeyOwner, uiState, uiCount,
                   agentTracked, uiTracked, handoffGen, agentInFlight, uiInFlight,
                   agentXpcHealthy, agentPollArmed, agentPendingCheck, uiPendingCheck,
                   crashesLeft>>

-----------------------------------------------------------------------------
(* Agent Capture Path *)

(* Agent starts capturing latest clipboard generation when it holds lease. *)
AgentStartCapture ==
    /\ owner = "agent"
    /\ agentInFlight = 0
    /\ agentPendingCheck
    /\ agentTracked < pbGen
    /\ agentInFlight' = pbGen
    /\ agentPendingCheck' = FALSE
    /\ UNCHANGED <<pbGen, dbCommittedGen, recordedBag, owner, hotkeyOwner, uiState, uiCount,
                   agentTracked, uiTracked, handoffGen, uiInFlight,
                   agentXpcHealthy, agentPollArmed, uiPendingCheck, hotkeyPending, crashesLeft>>

(* Agent clears spurious pending check if already caught up. *)
AgentClearNoopCheck ==
    /\ owner = "agent"
    /\ agentInFlight = 0
    /\ agentPendingCheck
    /\ agentTracked = pbGen
    /\ agentPendingCheck' = FALSE
    /\ UNCHANGED <<pbGen, dbCommittedGen, recordedBag, owner, hotkeyOwner, uiState, uiCount,
                   agentTracked, uiTracked, handoffGen, agentInFlight, uiInFlight,
                   agentXpcHealthy, agentPollArmed, uiPendingCheck, hotkeyPending, crashesLeft>>

(* Agent commits captured generation atomically to SQLite WAL. *)
AgentFinishCapture ==
    /\ agentInFlight > 0
    /\ LET g == agentInFlight IN
       /\ recordedBag' = [recordedBag EXCEPT ![g] = IF @ < 2 THEN @ + 1 ELSE 2]
       /\ dbCommittedGen' = IF g > dbCommittedGen THEN g ELSE dbCommittedGen
       /\ agentTracked' = IF g > agentTracked THEN g ELSE agentTracked
       /\ agentInFlight' = 0
       /\ agentPendingCheck' = IF owner = "agent" /\ pbGen > g THEN TRUE ELSE agentPendingCheck
    /\ UNCHANGED <<pbGen, owner, hotkeyOwner, uiState, uiCount, uiTracked, handoffGen,
                   uiInFlight, agentXpcHealthy, agentPollArmed, uiPendingCheck, hotkeyPending,
                   crashesLeft>>

-----------------------------------------------------------------------------
(* Ephemeral UI Spawn & Agent -> UI Handover *)

(* Agent spawns DeckUI on hotkey demand (single-instance guarded unless Bug="double-spawn"). *)
AgentSpawnUI ==
    /\ hotkeyPending
    /\ IF Bug = "double-spawn"
       THEN uiState \in {"exited", "spawning"} /\ uiCount < 2
       ELSE uiState = "exited" /\ uiCount = 0
    /\ uiState' = "spawning"
    /\ uiCount' = uiCount + 1
    /\ hotkeyPending' = FALSE
    /\ UNCHANGED <<pbGen, dbCommittedGen, recordedBag, owner, hotkeyOwner,
                   agentTracked, uiTracked, handoffGen, agentInFlight, uiInFlight,
                   agentXpcHealthy, agentPollArmed, agentPendingCheck, uiPendingCheck,
                   crashesLeft>>

(* Clear redundant hotkey if UI is already spawning (safe single-instance coalesce). *)
AgentCoalesceHotkey ==
    /\ Bug /= "double-spawn"
    /\ hotkeyPending
    /\ uiState = "spawning"
    /\ hotkeyPending' = FALSE
    /\ UNCHANGED <<pbGen, dbCommittedGen, recordedBag, owner, hotkeyOwner, uiState, uiCount,
                   agentTracked, uiTracked, handoffGen, agentInFlight, uiInFlight,
                   agentXpcHealthy, agentPollArmed, agentPendingCheck, uiPendingCheck,
                   crashesLeft>>

(* Safe handover: once UI finishes launching and Agent has NO capture in flight,
   Agent transfers exclusive capture & hotkey lease to UI with exact watermark. *)
HandoverAgentToUI ==
    /\ uiState = "spawning"
    /\ owner = "agent"
    /\ IF Bug = "dual-recorder" THEN TRUE ELSE agentInFlight = 0
    /\ uiState' = "running"
    /\ owner' = IF Bug = "dual-recorder" THEN "agent" ELSE "ui"
    /\ hotkeyOwner' = "ui"
    /\ handoffGen' = agentTracked
    /\ uiTracked' = agentTracked
    /\ agentXpcHealthy' = (Bug = "dual-recorder")
    /\ agentPollArmed' = FALSE
    /\ agentPendingCheck' = IF Bug = "dual-recorder" THEN agentPendingCheck ELSE FALSE
    /\ uiPendingCheck' = (pbGen > agentTracked)
    /\ UNCHANGED <<pbGen, dbCommittedGen, recordedBag, uiCount, agentTracked,
                   agentInFlight, uiInFlight, hotkeyPending, crashesLeft>>

-----------------------------------------------------------------------------
(* UI Capture Path *)

UIStartCapture ==
    /\ uiState = "running"
    /\ IF Bug = "dual-recorder" THEN TRUE ELSE owner = "ui"
    /\ uiInFlight = 0
    /\ uiPendingCheck
    /\ uiTracked < pbGen
    /\ uiInFlight' = pbGen
    /\ uiPendingCheck' = FALSE
    /\ UNCHANGED <<pbGen, dbCommittedGen, recordedBag, owner, hotkeyOwner, uiState, uiCount,
                   agentTracked, uiTracked, handoffGen, agentInFlight,
                   agentXpcHealthy, agentPollArmed, agentPendingCheck, hotkeyPending, crashesLeft>>

UIClearNoopCheck ==
    /\ uiState = "running"
    /\ uiInFlight = 0
    /\ uiPendingCheck
    /\ uiTracked = pbGen
    /\ uiPendingCheck' = FALSE
    /\ UNCHANGED <<pbGen, dbCommittedGen, recordedBag, owner, hotkeyOwner, uiState, uiCount,
                   agentTracked, uiTracked, handoffGen, agentInFlight, uiInFlight,
                   agentXpcHealthy, agentPollArmed, agentPendingCheck, hotkeyPending, crashesLeft>>

UIFinishCapture ==
    /\ uiState = "running"
    /\ uiInFlight > 0
    /\ LET g == uiInFlight IN
       /\ recordedBag' = [recordedBag EXCEPT ![g] = IF @ < 2 THEN @ + 1 ELSE 2]
       /\ dbCommittedGen' = IF g > dbCommittedGen THEN g ELSE dbCommittedGen
       /\ uiTracked' = IF g > uiTracked THEN g ELSE uiTracked
       /\ uiInFlight' = 0
       /\ uiPendingCheck' = IF pbGen > g THEN TRUE ELSE uiPendingCheck
    /\ UNCHANGED <<pbGen, owner, hotkeyOwner, uiState, uiCount, agentTracked, handoffGen,
                   agentInFlight, agentXpcHealthy, agentPollArmed, agentPendingCheck,
                   hotkeyPending, crashesLeft>>

-----------------------------------------------------------------------------
(* Deep-Idle UI Exit & UI -> Agent Handover *)

(* UI enters deep idle (no in-flight capture), releases lease and hands watermark back. *)
UIStartHandBack ==
    /\ uiState = "running"
    /\ owner = "ui"
    /\ uiInFlight = 0
    /\ ~uiPendingCheck
    /\ uiState' = "handing_back"
    /\ owner' = "none"
    /\ handoffGen' = uiTracked
    /\ UNCHANGED <<pbGen, dbCommittedGen, recordedBag, hotkeyOwner, uiCount,
                   agentTracked, uiTracked, agentInFlight, uiInFlight,
                   agentXpcHealthy, agentPollArmed, agentPendingCheck, uiPendingCheck,
                   hotkeyPending, crashesLeft>>

(* Agent accepts hand-back, UI exits cleanly, Agent re-arms zero-poll XPC push
   and schedules one-shot reconcile for any copy that arrived during exit gap. *)
AgentCompleteHandBack ==
    /\ uiState = "handing_back"
    /\ owner = "none"
    /\ uiState' = "exited"
    /\ uiCount' = IF uiCount > 0 THEN uiCount - 1 ELSE 0
    /\ owner' = "agent"
    /\ hotkeyOwner' = "agent"
    /\ agentTracked' = handoffGen
    /\ agentXpcHealthy' = TRUE
    /\ agentPollArmed' = (Bug = "idle-polls")
    /\ agentPendingCheck' = IF Bug = "gap-on-exit" THEN FALSE ELSE (pbGen > handoffGen)
    /\ UNCHANGED <<pbGen, dbCommittedGen, recordedBag, uiTracked, handoffGen,
                   agentInFlight, uiInFlight, uiPendingCheck, hotkeyPending, crashesLeft>>

-----------------------------------------------------------------------------
(* Crash Fault Injection & Crash-Safe Recovery *)

(* Ephemeral UI crashes unexpectedly during spawning, running, or handing_back.
   Any uncommitted in-flight UI capture is lost; dbCommittedGen preserves all
   previously committed SQLite WAL rows. *)
UICrash ==
    /\ crashesLeft > 0
    /\ uiState \in {"spawning", "running", "handing_back"}
    /\ uiState' = "crashed"
    /\ uiCount' = IF uiCount > 0 THEN uiCount - 1 ELSE 0
    /\ uiInFlight' = 0
    /\ uiPendingCheck' = FALSE
    /\ crashesLeft' = crashesLeft - 1
    /\ UNCHANGED <<pbGen, dbCommittedGen, recordedBag, owner, hotkeyOwner,
                   agentTracked, uiTracked, handoffGen, agentInFlight,
                   agentXpcHealthy, agentPollArmed, agentPendingCheck, hotkeyPending>>

(* Agent observes DISPATCH_SOURCE_TYPE_PROC (PROC_EXIT) on crashed UI and reclaims
   ownership from the durable SQLite WAL watermark `dbCommittedGen`. *)
AgentRecoverFromUICrash ==
    /\ Bug /= "crash-strands-agent"
    /\ uiState = "crashed"
    /\ LET resumedGen ==
            IF owner = "agent" THEN agentTracked
            ELSE IF Bug = "stale-crash-gen" THEN handoffGen
            ELSE dbCommittedGen
       IN
       /\ uiState' = "exited"
       /\ owner' = "agent"
       /\ hotkeyOwner' = "agent"
       /\ agentTracked' = resumedGen
       /\ agentXpcHealthy' = TRUE
       /\ agentPollArmed' = (Bug = "idle-polls")
       /\ agentPendingCheck' = (pbGen > resumedGen)
    /\ UNCHANGED <<pbGen, dbCommittedGen, recordedBag, uiCount, uiTracked, handoffGen,
                   agentInFlight, uiInFlight, uiPendingCheck, hotkeyPending, crashesLeft>>

-----------------------------------------------------------------------------
(* Next-State Relation & Fairness *)

Next ==
    \/ UserCopy
    \/ UserHotkey
    \/ AgentStartCapture
    \/ AgentClearNoopCheck
    \/ AgentFinishCapture
    \/ AgentSpawnUI
    \/ AgentCoalesceHotkey
    \/ HandoverAgentToUI
    \/ UIStartCapture
    \/ UIClearNoopCheck
    \/ UIFinishCapture
    \/ UIStartHandBack
    \/ AgentCompleteHandBack
    \/ UICrash
    \/ AgentRecoverFromUICrash

ProtocolFairness ==
    /\ WF_vars(AgentStartCapture)
    /\ WF_vars(AgentClearNoopCheck)
    /\ WF_vars(AgentFinishCapture)
    /\ WF_vars(AgentCoalesceHotkey)
    /\ WF_vars(HandoverAgentToUI)
    /\ WF_vars(UIStartCapture)
    /\ WF_vars(UIClearNoopCheck)
    /\ WF_vars(UIFinishCapture)
    /\ WF_vars(AgentCompleteHandBack)
    /\ WF_vars(AgentRecoverFromUICrash)

Spec == Init /\ [][Next]_vars /\ ProtocolFairness

-----------------------------------------------------------------------------
(* Safety Invariants *)

(* 1. No generation is ever recorded more than once across Agent, UI, handovers, and crashes. *)
NoDuplicateCapture ==
    \A g \in Gens : recordedBag[g] <= 1

(* 2. At most one process ever has an active capture in flight or owns the pasteboard. *)
SingleActiveRecorder ==
    /\ ~(agentInFlight > 0 /\ uiInFlight > 0)
    /\ (uiInFlight > 0 => owner = "ui")
    /\ (agentInFlight > 0 => owner = "agent")

(* 3. Rapid hotkey presses never spawn more than one concurrent DeckUI process. *)
SingleUIInstance ==
    uiCount <= 1

(* 4. In settled deep-idle (UI exited, Agent healthy on XPC push), zero polling timers armed. *)
ZeroIdleWakeups ==
    (uiState = "exited" /\ owner = "agent" /\ agentXpcHealthy) =>
        (~agentPollArmed /\ uiCount = 0)

(* 5. When UI is exited, Agent holds both capture and hotkey ownership (no orphaned hotkey). *)
OwnershipCoherent ==
    /\ (uiState = "exited" => owner = "agent" /\ hotkeyOwner = "agent" /\ uiCount = 0)
    /\ (uiState = "running" => uiCount = 1 /\ hotkeyOwner = "ui")

SafetyInvariant ==
    /\ TypeOK
    /\ NoDuplicateCapture
    /\ SingleActiveRecorder
    /\ SingleUIInstance
    /\ ZeroIdleWakeups
    /\ OwnershipCoherent

-----------------------------------------------------------------------------
(* Temporal / Liveness Properties *)

(* NoLostCopy: if the user copies generation MaxGen (or any latest pbGen), it is
   eventually durably committed to SQLite WAL regardless of UI spawn, exit, or crash. *)
EventuallyCapturesLatest ==
    \A g \in Gens : [](pbGen = g => <>(dbCommittedGen >= g))

(* CrashSafeRecovery: any UI crash eventually resolves cleanly back to exited UI
   with DeckAgent owning capture and hotkeys and healthy on XPC push. *)
CrashAlwaysRecovers ==
    [](uiState = "crashed" => <>(uiState = "exited" /\ owner = "agent" /\ hotkeyOwner = "agent" /\ agentXpcHealthy))

=============================================================================
