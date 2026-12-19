------------------------------ MODULE Deferral ------------------------------
(* One metered burst. A receipt belongs to a version and a connection. Only
   the cloud can clear pending work. One tick represents the maximum wait. *)
EXTENDS Naturals
CONSTANT Bug
Peers == {"phone", "mac"}
VARIABLES version, stored, pending, held, metered, elapsed, queued
vars == <<version, stored, pending, held, metered, elapsed, queued>>

Init ==
    /\ version = 1 /\ stored = [p \in Peers |-> 0]
    /\ pending = TRUE /\ held = FALSE /\ metered = TRUE /\ elapsed = FALSE /\ queued = FALSE

Receipt(p) ==
    /\ stored[p] # version /\ stored' = [stored EXCEPT ![p] = version]
    /\ UNCHANGED <<version, pending, held, metered, elapsed, queued>>

Edit ==
    /\ version < 2 /\ pending /\ version' = version + 1
    /\ held' = FALSE
    /\ UNCHANGED <<stored, pending, metered, elapsed, queued>>

Disconnect(p) ==
    /\ stored[p] > 0 /\ stored' = [stored EXCEPT ![p] = 0]
    /\ held' = FALSE
    /\ UNCHANGED <<version, pending, metered, elapsed, queued>>

Cheap ==
    /\ metered /\ metered' = FALSE /\ held' = FALSE
    /\ UNCHANGED <<version, stored, pending, elapsed, queued>>

Tick ==
    /\ ~elapsed /\ elapsed' = TRUE
    /\ IF held /\ Bug # "extend" THEN queued' = TRUE /\ held' = FALSE
       ELSE UNCHANGED <<queued, held>>
    /\ UNCHANGED <<version, stored, pending, metered>>

CanWait ==
    /\ metered /\ ~elapsed
    /\ CASE Bug = "partial" -> \E p \in Peers : stored[p] = version
          [] Bug = "stale" -> \A p \in Peers : stored[p] > 0
          [] OTHER -> \A p \in Peers : stored[p] = version

Push ==
    /\ pending /\ ~queued /\ ~held
    /\ held' = CanWait /\ queued' = ~CanWait
    /\ UNCHANGED <<version, stored, pending, metered, elapsed>>

Saved ==
    /\ queued /\ pending /\ pending' = FALSE
    /\ UNCHANGED <<version, stored, held, metered, elapsed, queued>>

Next == Edit \/ Cheap \/ Tick \/ Push \/ Saved \/ \E p \in Peers : Receipt(p) \/ Disconnect(p)
Spec == Init /\ [][Next]_vars /\ WF_vars(Tick) /\ WF_vars(Push)
Safe == held => pending /\ ~queued /\ metered /\ ~elapsed /\ (\A p \in Peers : stored[p] = version)
Bounded == <>queued
=============================================================================
