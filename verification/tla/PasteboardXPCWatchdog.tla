---------------------- MODULE PasteboardXPCWatchdog ----------------------
(***************************************************************************)
(* Formal model of Deck's push-driven clipboard monitoring architecture:   *)
(* - DeckPrivatePasteboardEventBridge (com.apple.pasteboard.1 XPC push)    *)
(* - Poll the public pasteboard even if XPC silently drops notifications.  *)
(* - Reconcile on wake and re-arm the public watchdog.                      *)
(* - ProcessRenewal hand-over to successor process                         *)
(*                                                                         *)
(* Guarantees verified by TLC:                                             *)
(* Safety:                                                                 *)
(*   1. NoDuplicateCapture: no clipboard generation recorded twice.        *)
(*   2. WatchdogWhileAwake: a connected transport can be silent.           *)
(*   3. NoPollWhileAsleep: no poll timer armed during system sleep. *)
(*   4. NoConcurrentHandOverCapture: old and new processes never record    *)
(*      concurrently.                                                      *)
(* Liveness (under weak fairness):                                         *)
(*   5. EventuallyCapturesLatest: settle on the latest generation after    *)
(*      copying stops. Overwritten intermediate items may be unavailable.   *)
(***************************************************************************)
EXTENDS Integers, FiniteSets, TLC

CONSTANTS
    MaxGen,     \* Bound on clipboard generations (e.g. 3)
    MaxSleeps,  \* Bound on sleep/wake cycles (e.g. 1)
    MaxFails,   \* Bound on XPC failure/recovery cycles (e.g. 1)
    Bug         \* "none", "sleep-rearms-poll", "watchdog-off",
                \* "no-wake-reconcile", "handover-inflight"

VARIABLES
    systemGen,            \* 0..MaxGen: OS NSPasteboard.changeCount
    sleeping,             \* BOOLEAN: system asleep
    sleepCount,           \* 0..MaxSleeps
    xpcHealthy,           \* BOOLEAN: com.apple.pasteboard.1 push transport healthy
    failCount,            \* 0..MaxFails
    xpcPending,           \* BOOLEAN: push notification in flight from pboard
    bridgeMode,           \* "eventDriven", "polling", "suspended"
    pollTimerArmed,       \* BOOLEAN: periodic polling DispatchSourceTimer armed
    wakeReconcilePending, \* BOOLEAN: one-shot reconcile scheduled (wake/recovery/drift)
    oldAlive,             \* BOOLEAN: original process active
    oldTracked,           \* 0..MaxGen: original process last acknowledged count
    reading,              \* 0..MaxGen (0 = idle, >0 = async capture in flight)
    oldRecorded,          \* subset of 1..MaxGen
    passed,               \* -1..MaxGen (-1 = not handed over)
    newTracked,           \* -1..MaxGen (-1 = successor not started)
    newRecorded,          \* subset of 1..MaxGen
    duplicateRecorded     \* BOOLEAN: latched if any generation is recorded twice

vars == <<systemGen, sleeping, sleepCount, xpcHealthy, failCount, xpcPending,
          bridgeMode, pollTimerArmed, wakeReconcilePending,
          oldAlive, oldTracked, reading, oldRecorded, passed,
          newTracked, newRecorded, duplicateRecorded>>

Init ==
    /\ systemGen = 0
    /\ sleeping = FALSE
    /\ sleepCount = 0
    /\ xpcHealthy = TRUE
    /\ failCount = 0
    /\ xpcPending = FALSE
    /\ bridgeMode = "eventDriven"
    /\ pollTimerArmed = (Bug # "watchdog-off")
    /\ wakeReconcilePending = FALSE
    /\ oldAlive = TRUE
    /\ oldTracked = 0
    /\ reading = 0
    /\ oldRecorded = {}
    /\ passed = -1
    /\ newTracked = -1
    /\ newRecorded = {}
    /\ duplicateRecorded = FALSE

(* User copies new content on the Mac. *)
UserCopy ==
    /\ systemGen < MaxGen
    /\ systemGen' = systemGen + 1
    \* A connected daemon may omit a notification without reporting failure.
    /\ xpcPending' \in IF oldAlive /\ xpcHealthy /\ ~sleeping /\ bridgeMode = "eventDriven"
                       THEN BOOLEAN ELSE {xpcPending}
    /\ UNCHANGED <<sleeping, sleepCount, xpcHealthy, failCount, bridgeMode,
                   pollTimerArmed, wakeReconcilePending, oldAlive, oldTracked,
                   reading, oldRecorded, passed, newTracked, newRecorded, duplicateRecorded>>

(* Healthy XPC push arrives from pboard while awake. *)
XPCPushDeliver ==
    /\ oldAlive
    /\ ~sleeping
    /\ bridgeMode = "eventDriven"
    /\ xpcPending
    /\ reading = 0
    /\ xpcPending' = FALSE
    /\ reading' = IF systemGen # oldTracked THEN systemGen ELSE 0
    /\ pollTimerArmed' = IF Bug = "watchdog-off" THEN FALSE ELSE pollTimerArmed
    /\ UNCHANGED <<systemGen, sleeping, sleepCount, xpcHealthy, failCount, bridgeMode,
                   wakeReconcilePending, oldAlive, oldTracked, oldRecorded, passed,
                   newTracked, newRecorded, duplicateRecorded>>

(* XPC transport invalidates -> automatic failover to fallback polling. *)
XPCTransportFail ==
    /\ oldAlive
    /\ ~sleeping
    /\ xpcHealthy
    /\ failCount < MaxFails
    /\ bridgeMode = "eventDriven"
    /\ xpcHealthy' = FALSE
    /\ failCount' = failCount + 1
    /\ xpcPending' = FALSE
    /\ bridgeMode' = "polling"
    /\ pollTimerArmed' = TRUE
    /\ UNCHANGED <<systemGen, sleeping, sleepCount, wakeReconcilePending,
                   oldAlive, oldTracked, reading, oldRecorded, passed,
                   newTracked, newRecorded, duplicateRecorded>>

(* XPC transport recovers -> keep the watchdog, resume push + one-shot reconcile. *)
XPCTransportRecover ==
    /\ oldAlive
    /\ ~sleeping
    /\ ~xpcHealthy
    /\ bridgeMode = "polling"
    /\ reading = 0
    /\ xpcHealthy' = TRUE
    /\ bridgeMode' = "eventDriven"
    /\ pollTimerArmed' = (Bug # "watchdog-off")
    /\ wakeReconcilePending' = (wakeReconcilePending \/ (systemGen # oldTracked))
    /\ UNCHANGED <<systemGen, sleeping, sleepCount, failCount, xpcPending,
                   oldAlive, oldTracked, reading, oldRecorded, passed,
                   newTracked, newRecorded, duplicateRecorded>>

(* Periodic fallback poll fires (ONLY possible when pollTimerArmed is TRUE). *)
PollTick ==
    /\ oldAlive
    /\ ~sleeping
    /\ pollTimerArmed
    /\ reading = 0
    /\ reading' = IF systemGen # oldTracked THEN systemGen ELSE 0
    /\ UNCHANGED <<systemGen, sleeping, sleepCount, xpcHealthy, failCount, xpcPending,
                   bridgeMode, pollTimerArmed, wakeReconcilePending,
                   oldAlive, oldTracked, oldRecorded, passed,
                   newTracked, newRecorded, duplicateRecorded>>

(* System goes to sleep: suspend bridge, disarm timers (zero wakeups). *)
SystemSleep ==
    /\ oldAlive
    /\ ~sleeping
    /\ sleepCount < MaxSleeps
    /\ reading = 0
    /\ sleeping' = TRUE
    /\ sleepCount' = sleepCount + 1
    /\ xpcPending' = FALSE
    /\ bridgeMode' = "suspended"
    /\ pollTimerArmed' = IF Bug = "sleep-rearms-poll" THEN TRUE ELSE FALSE
    /\ UNCHANGED <<systemGen, xpcHealthy, failCount, wakeReconcilePending,
                   oldAlive, oldTracked, reading, oldRecorded, passed,
                   newTracked, newRecorded, duplicateRecorded>>

(* System wakes: restore push and the watchdog; queue one-shot reconcile. *)
SystemWake ==
    /\ oldAlive
    /\ sleeping
    /\ sleeping' = FALSE
    /\ IF xpcHealthy THEN
           /\ bridgeMode' = "eventDriven"
           /\ pollTimerArmed' = (Bug # "watchdog-off")
       ELSE
           /\ bridgeMode' = "polling"
           /\ pollTimerArmed' = TRUE
    /\ wakeReconcilePending' = IF Bug = "no-wake-reconcile"
                               THEN wakeReconcilePending
                               ELSE TRUE
    /\ UNCHANGED <<systemGen, sleepCount, xpcHealthy, failCount, xpcPending,
                   oldAlive, oldTracked, reading, oldRecorded, passed,
                   newTracked, newRecorded, duplicateRecorded>>

(* One-shot reconciliation after wake, XPC recovery, or generation drift during capture. *)
WakeReconcile ==
    /\ oldAlive
    /\ ~sleeping
    /\ wakeReconcilePending
    /\ reading = 0
    /\ wakeReconcilePending' = FALSE
    /\ reading' = IF systemGen # oldTracked THEN systemGen ELSE 0
    /\ UNCHANGED <<systemGen, sleeping, sleepCount, xpcHealthy, failCount, xpcPending,
                   bridgeMode, pollTimerArmed, oldAlive, oldTracked, oldRecorded, passed,
                   newTracked, newRecorded, duplicateRecorded>>

(* Async capture in old process completes and acknowledges `reading` (not `systemGen`). *)
OldFinishCapture ==
    /\ reading # 0
    /\ LET g == reading IN
       /\ duplicateRecorded' = (duplicateRecorded \/ (g \in oldRecorded) \/ (g \in newRecorded))
       /\ oldRecorded' = oldRecorded \cup {g}
       /\ oldTracked' = g
       /\ reading' = 0
       /\ wakeReconcilePending' = IF oldAlive /\ systemGen # g THEN TRUE ELSE wakeReconcilePending
    /\ UNCHANGED <<systemGen, sleeping, sleepCount, xpcHealthy, failCount, xpcPending,
                   bridgeMode, pollTimerArmed, oldAlive, passed, newTracked, newRecorded>>

(* ProcessRenewal hand-over: must wait until no capture is in flight (`reading = 0`). *)
HandOver ==
    /\ oldAlive
    /\ ~sleeping
    /\ (reading = 0 \/ Bug = "handover-inflight")
    /\ passed' = oldTracked
    /\ oldAlive' = FALSE
    /\ pollTimerArmed' = FALSE
    /\ xpcPending' = FALSE
    /\ wakeReconcilePending' = FALSE
    /\ UNCHANGED <<systemGen, sleeping, sleepCount, xpcHealthy, failCount, bridgeMode,
                   oldTracked, reading, oldRecorded, newTracked, newRecorded, duplicateRecorded>>

(* Successor process starts strictly after old process exited and adopts `passed`. *)
NewStart ==
    /\ ~oldAlive
    /\ passed # -1
    /\ newTracked = -1
    /\ newTracked' = passed
    /\ UNCHANGED <<systemGen, sleeping, sleepCount, xpcHealthy, failCount, xpcPending,
                   bridgeMode, pollTimerArmed, wakeReconcilePending,
                   oldAlive, oldTracked, reading, oldRecorded, passed,
                   newRecorded, duplicateRecorded>>

(* Successor process captures any generation newer than its tracked count. *)
NewCapture ==
    /\ newTracked # -1
    /\ ~sleeping
    /\ systemGen # newTracked
    /\ duplicateRecorded' = (duplicateRecorded \/ (systemGen \in oldRecorded) \/ (systemGen \in newRecorded))
    /\ newRecorded' = newRecorded \cup {systemGen}
    /\ newTracked' = systemGen
    /\ UNCHANGED <<systemGen, sleeping, sleepCount, xpcHealthy, failCount, xpcPending,
                   bridgeMode, pollTimerArmed, wakeReconcilePending,
                   oldAlive, oldTracked, reading, oldRecorded, passed>>

Next ==
    \/ UserCopy
    \/ XPCPushDeliver
    \/ XPCTransportFail
    \/ XPCTransportRecover
    \/ PollTick
    \/ SystemSleep
    \/ SystemWake
    \/ WakeReconcile
    \/ OldFinishCapture
    \/ HandOver
    \/ NewStart
    \/ NewCapture

Fairness ==
    /\ WF_vars(XPCPushDeliver)
    /\ WF_vars(PollTick)
    /\ WF_vars(SystemWake)
    /\ WF_vars(WakeReconcile)
    /\ WF_vars(OldFinishCapture)
    /\ WF_vars(NewStart)
    /\ WF_vars(NewCapture)

Spec == Init /\ [][Next]_vars /\ Fairness

(* --- Safety Invariants --- *)
NoDuplicateCapture ==
    /\ ~duplicateRecorded
    /\ (oldRecorded \cap newRecorded = {})

WatchdogWhileAwake ==
    (oldAlive /\ ~sleeping) => pollTimerArmed

NoPollWhileAsleep ==
    sleeping => ~pollTimerArmed

NoConcurrentHandOverCapture ==
    oldAlive => (newTracked = -1 /\ passed = -1)

TrackedNeverExceedsSystem ==
    /\ oldTracked <= systemGen
    /\ (newTracked = -1 \/ newTracked <= systemGen)

SafetyInvariant ==
    /\ NoDuplicateCapture
    /\ WatchdogWhileAwake
    /\ NoPollWhileAsleep
    /\ NoConcurrentHandOverCapture
    /\ TrackedNeverExceedsSystem

(* --- Temporal Liveness Property --- *)
WakeSchedulesReconcile ==
    [][(sleeping /\ ~sleeping') => wakeReconcilePending']_vars

EventuallyCapturesLatest ==
    []( (systemGen > 0) =>
        <>( (oldAlive /\ oldTracked = systemGen) \/ (newTracked = systemGen) ) )
=============================================================================
