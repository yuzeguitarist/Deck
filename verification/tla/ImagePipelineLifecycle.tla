------------------------ MODULE ImagePipelineLifecycle ------------------------
(***************************************************************************)
(* Formal model of Deck's fixed-slot recycled IOSurface image pipeline:    *)
(* - Fixed-capacity IOSurface slot pool (capacity = Cardinality(Slots))    *)
(* - Scroll-velocity dwell gate (defers cold decode during rapid scroll)   *)
(* - Bounded concurrent decode permit gate with synchronous cancellation   *)
(* - Generation token per slot preventing stale decode writes              *)
(* - Deterministic panel-close teardown reclaiming all slots & decodes     *)
(*                                                                         *)
(* Guarantees verified by TLC:                                             *)
(* Safety:                                                                 *)
(*   1. BoundedFootprint: allocated slots <= K and active decodes <= limit *)
(*   2. NoUseAfterRecycle: stale decode never paints a recycled/closed     *)
(*      slot; visible pixels always match the slot's bound item.           *)
(*   3. NoSlotDoubleOwnership: distinct live slots never hold same item.   *)
(*   4. PermitConservation: availPermits + |activeDecodes| = DecodeLimit.  *)
(*   5. ZeroLeakOnPanelClose: closed panel has 0 slots, 0 decodes,         *)
(*      0 waiters, and 0 resident pixel buffers.                           *)
(*   6. NoHungWaiters: cancellation never loses a queued continuation.     *)
(* Liveness (under weak fairness):                                         *)
(*   7. PanelCloseAlwaysReclaims: closing panel always reaches clean       *)
(*      zero-leak closed state.                                            *)
(*   8. WaitersAlwaysResume: every queued decode waiter eventually exits.  *)
(***************************************************************************)
EXTENDS Integers, FiniteSets, TLC

CONSTANTS
    Items,       \* Finite set of clipboard image IDs, e.g. {1, 2, 3}
    Slots,       \* Finite set of fixed IOSurface pool slots, e.g. {1, 2}
    DecodeLimit, \* Max concurrent cold decodes, e.g. 1
    MaxGen,      \* Bound on per-slot recycle generations, e.g. 2
    Bug          \* "none", "no-gen-token", "leak-on-cancel",
                 \* "unbounded-alloc", "no-teardown-drain", "lost-cancel-waiter",
                 \* "dwell-strands-waiter"

VARIABLES
    panelState,      \* "open", "closing", "closed"
    scrollingFast,   \* BOOLEAN: velocity dwell gate active
    allocatedSlots,  \* subset of Slots (plus overflow slot 0 under Bug="unbounded-alloc")
    slotItem,        \* [Slots -> Items \cup {0}] (0 = unassigned)
    slotGen,         \* [Slots -> 0..MaxGen]
    slotPixels,      \* [Slots -> Items \cup {0}] (0 = placeholder/empty)
    availPermits,    \* 0..DecodeLimit
    waiters,         \* subset of Items waiting for a decode permit
    hungWaiters,     \* subset of Items leaked by cancel-before-enqueue race
    activeDecodes,   \* set of <<item, slot, gen>> currently holding a permit
    staleWrite       \* BOOLEAN: latched if a stale decode writes to wrong/closed slot

vars == <<panelState, scrollingFast, allocatedSlots, slotItem, slotGen, slotPixels,
          availPermits, waiters, hungWaiters, activeDecodes, staleWrite>>

SlotOf(i) ==
    IF \E s \in Slots : slotItem[s] = i
    THEN CHOOSE s \in Slots : slotItem[s] = i
    ELSE 0

Init ==
    /\ panelState = "open"
    /\ scrollingFast = FALSE
    /\ allocatedSlots = {}
    /\ slotItem = [s \in Slots |-> 0]
    /\ slotGen = [s \in Slots |-> 0]
    /\ slotPixels = [s \in Slots |-> 0]
    /\ availPermits = DecodeLimit
    /\ waiters = {}
    /\ hungWaiters = {}
    /\ activeDecodes = {}
    /\ staleWrite = FALSE

(* Scroll velocity transitions: entering fast fling synchronously cancels queued waiters
   (unless Bug="dwell-strands-waiter", which leaves them stranded across permit release!). *)
StartFastScroll ==
    /\ panelState = "open"
    /\ ~scrollingFast
    /\ scrollingFast' = TRUE
    /\ IF Bug = "dwell-strands-waiter" THEN
           /\ waiters' = waiters
           /\ hungWaiters' = hungWaiters
       ELSE IF Bug = "lost-cancel-waiter" THEN
           /\ waiters' = {}
           /\ hungWaiters' = hungWaiters \cup waiters
       ELSE
           /\ waiters' = {}
           /\ hungWaiters' = hungWaiters
    /\ UNCHANGED <<panelState, allocatedSlots, slotItem, slotGen, slotPixels,
                   availPermits, activeDecodes, staleWrite>>

DwellSettled ==
    /\ panelState = "open"
    /\ scrollingFast
    /\ scrollingFast' = FALSE
    /\ UNCHANGED <<panelState, allocatedSlots, slotItem, slotGen, slotPixels,
                   availPermits, waiters, hungWaiters, activeDecodes, staleWrite>>

(* Bind visible item `i` to a free or recycled pool slot `s`. *)
BindCell(i, s) ==
    /\ panelState = "open"
    /\ i \in Items
    /\ s \in Slots
    /\ SlotOf(i) = 0
    /\ slotGen[s] < MaxGen
    /\ LET evicted == slotItem[s] IN
       /\ allocatedSlots' = allocatedSlots \cup {s}
       /\ slotItem' = [slotItem EXCEPT ![s] = i]
       /\ slotGen' = [slotGen EXCEPT ![s] = slotGen[s] + 1]
       /\ slotPixels' = [slotPixels EXCEPT ![s] = 0]
       \* If the evicted item was waiting for a decode permit, cancel its wait synchronously
       \* (unless modeling the lost-cancel race where eviction fails to remove the waiter synchronously).
       /\ waiters' = IF evicted # 0 /\ Bug # "lost-cancel-waiter" THEN waiters \ {evicted} ELSE waiters
    /\ UNCHANGED <<panelState, scrollingFast, availPermits, hungWaiters, activeDecodes, staleWrite>>

(* Defect action: allocate outside the fixed pool when all K slots are occupied. *)
UnboundedExtraAlloc ==
    /\ Bug = "unbounded-alloc"
    /\ panelState = "open"
    /\ allocatedSlots = Slots
    /\ allocatedSlots' = allocatedSlots \cup {0}
    /\ UNCHANGED <<panelState, scrollingFast, slotItem, slotGen, slotPixels,
                   availPermits, waiters, hungWaiters, activeDecodes, staleWrite>>

(* Dwell settled -> item `i` bound to slot `s` requests a thumbnail decode. *)
RequestDecode(i) ==
    /\ panelState = "open"
    /\ ~scrollingFast
    /\ i \in Items
    /\ LET s == SlotOf(i) IN
       /\ s # 0
       /\ slotPixels[s] = 0
       /\ i \notin waiters
       /\ i \notin hungWaiters
       /\ ~\E d \in activeDecodes : d[1] = i /\ d[2] = s /\ d[3] = slotGen[s]
       /\ IF availPermits > 0 THEN
              /\ availPermits' = availPermits - 1
              /\ activeDecodes' = activeDecodes \cup {<<i, s, slotGen[s]>>}
              /\ waiters' = waiters
          ELSE
              /\ availPermits' = availPermits
              /\ activeDecodes' = activeDecodes
              /\ waiters' = waiters \cup {i}
    /\ UNCHANGED <<panelState, scrollingFast, allocatedSlots, slotItem, slotGen,
                   slotPixels, hungWaiters, staleWrite>>

(* Queued waiter cancels when scrolled off-viewport, fast-scrolling, or closing. *)
CancelWaiter(i) ==
    /\ i \in waiters
    /\ (panelState # "open" \/ scrollingFast \/ SlotOf(i) = 0)
    /\ waiters' = waiters \ {i}
    /\ IF Bug = "lost-cancel-waiter" THEN
           hungWaiters' = hungWaiters \cup {i}
       ELSE
           hungWaiters' = hungWaiters
    /\ UNCHANGED <<panelState, scrollingFast, allocatedSlots, slotItem, slotGen,
                   slotPixels, availPermits, activeDecodes, staleWrite>>

(* Helper: release or transfer a freed permit when an active decode finishes or cancels. *)
ReleaseOrTransferPermit(nextActive) ==
    IF panelState = "open" /\ ~scrollingFast /\
       \E w \in waiters : SlotOf(w) # 0 /\ slotPixels[SlotOf(w)] = 0 THEN
        \E w \in waiters :
            /\ SlotOf(w) # 0
            /\ slotPixels[SlotOf(w)] = 0
            /\ waiters' = waiters \ {w}
            /\ activeDecodes' = nextActive \cup {<<w, SlotOf(w), slotGen[SlotOf(w)]>>}
            /\ availPermits' = availPermits
    ELSE
        /\ waiters' = waiters
        /\ activeDecodes' = nextActive
        /\ availPermits' = availPermits + 1

(* Active decode is cancelled mid-flight. *)
CancelActiveDecode(d) ==
    /\ d \in activeDecodes
    /\ IF Bug = "leak-on-cancel" THEN
           /\ activeDecodes' = activeDecodes \ {d}
           /\ availPermits' = availPermits
           /\ waiters' = waiters
       ELSE
           ReleaseOrTransferPermit(activeDecodes \ {d})
    /\ UNCHANGED <<panelState, scrollingFast, allocatedSlots, slotItem, slotGen,
                   slotPixels, hungWaiters, staleWrite>>

(* Active decode finishes and attempts to commit pixels into its target IOSurface slot. *)
CompleteDecode(d) ==
    /\ d \in activeDecodes
    /\ LET i == d[1]
           s == d[2]
           g == d[3]
           stillValid == (panelState = "open" /\ s \in allocatedSlots /\
                          slotItem[s] = i /\ slotGen[s] = g)
       IN
       /\ IF stillValid THEN
              /\ slotPixels' = [slotPixels EXCEPT ![s] = i]
              /\ staleWrite' = staleWrite
          ELSE IF Bug = "no-gen-token" THEN
              \* Stale decode ignores generation/panel state and paints into recycled/closed slot!
              /\ slotPixels' = [slotPixels EXCEPT ![s] = i]
              /\ staleWrite' = TRUE
          ELSE
              \* Safe: stale decode discards pixels cleanly.
              /\ slotPixels' = slotPixels
              /\ staleWrite' = staleWrite
       /\ ReleaseOrTransferPermit(activeDecodes \ {d})
    /\ UNCHANGED <<panelState, scrollingFast, allocatedSlots, slotItem, slotGen, hungWaiters>>

(* User closes panel: begin deterministic teardown. *)
StartPanelClose ==
    /\ panelState = "open"
    /\ IF Bug = "no-teardown-drain" THEN
           \* Defect: closes panel immediately without draining decodes or freeing IOSurface slots!
           /\ panelState' = "closed"
           /\ waiters' = waiters
       ELSE
           /\ panelState' = "closing"
           /\ waiters' = {}
    /\ UNCHANGED <<scrollingFast, allocatedSlots, slotItem, slotGen, slotPixels,
                   availPermits, hungWaiters, activeDecodes, staleWrite>>

(* Complete teardown once all in-flight decodes have drained/cancelled. *)
FinishPanelClose ==
    /\ panelState = "closing"
    /\ activeDecodes = {}
    /\ waiters = {}
    /\ panelState' = "closed"
    /\ allocatedSlots' = {}
    /\ slotItem' = [s \in Slots |-> 0]
    /\ slotPixels' = [s \in Slots |-> 0]
    /\ UNCHANGED <<scrollingFast, slotGen, availPermits, waiters, hungWaiters,
                   activeDecodes, staleWrite>>

Next ==
    \/ StartFastScroll
    \/ DwellSettled
    \/ \E i \in Items, s \in Slots : BindCell(i, s)
    \/ UnboundedExtraAlloc
    \/ \E i \in Items : RequestDecode(i) \/ CancelWaiter(i)
    \/ \E d \in activeDecodes : CancelActiveDecode(d) \/ CompleteDecode(d)
    \/ StartPanelClose
    \/ FinishPanelClose

Fairness ==
    /\ \A i \in Items : WF_vars(CancelWaiter(i))
    /\ WF_vars(\E d \in activeDecodes : CompleteDecode(d) \/ CancelActiveDecode(d))
    /\ WF_vars(FinishPanelClose)

Spec == Init /\ [][Next]_vars /\ Fairness

(* --- Safety Invariants --- *)
BoundedFootprint ==
    /\ Cardinality(allocatedSlots) <= Cardinality(Slots)
    /\ Cardinality(activeDecodes) <= DecodeLimit

NoUseAfterRecycle ==
    /\ ~staleWrite
    /\ \A s \in Slots : slotPixels[s] # 0 => (s \in allocatedSlots /\ slotPixels[s] = slotItem[s])

NoSlotDoubleOwnership ==
    \A s1, s2 \in Slots : (s1 # s2 /\ slotItem[s1] # 0) => slotItem[s1] # slotItem[s2]

PermitConservation ==
    /\ availPermits >= 0
    /\ availPermits <= DecodeLimit
    /\ availPermits + Cardinality(activeDecodes) = DecodeLimit

ZeroLeakOnPanelClose ==
    (panelState = "closed") =>
        /\ allocatedSlots = {}
        /\ activeDecodes = {}
        /\ waiters = {}
        /\ \A s \in Slots : slotItem[s] = 0 /\ slotPixels[s] = 0

NoHungWaiters ==
    hungWaiters = {}

SafetyInvariant ==
    /\ BoundedFootprint
    /\ NoUseAfterRecycle
    /\ NoSlotDoubleOwnership
    /\ PermitConservation
    /\ ZeroLeakOnPanelClose
    /\ NoHungWaiters

(* --- Temporal Liveness Properties --- *)
PanelCloseAlwaysReclaims ==
    (panelState = "closing") ~> (panelState = "closed")

WaitersAlwaysResume ==
    \A i \in Items : (i \in waiters) ~> (i \notin waiters)
=============================================================================
