-------------------------------- MODULE Wake --------------------------------
(* A system wake with an available local path and an iCloud request that may
   never return. A Mac has rung once. Only a current durable receipt may
   cancel a follow-up ring and it cannot answer a manual request. *)
EXTENDS Naturals
CONSTANT Bug
VARIABLES last, have, receipt, pending, manual, cloud, ticks, enabled
vars == <<last, have, receipt, pending, manual, cloud, ticks, enabled>>
Init ==
    /\ last = 1 /\ have = 0 /\ receipt = 0 /\ pending = TRUE
    /\ manual = FALSE /\ cloud = FALSE /\ ticks = 0 /\ enabled \in BOOLEAN
Copy ==
    /\ last < 3 /\ last' = last + 1 /\ pending' = TRUE
    /\ UNCHANGED <<have, receipt, manual, cloud, ticks, enabled>>
Check ==
    /\ ~manual /\ manual' = TRUE /\ pending' = TRUE
    /\ UNCHANGED <<last, have, receipt, cloud, ticks, enabled>>
Cloud ==
    /\ ~cloud /\ cloud' = TRUE
    /\ UNCHANGED <<last, have, receipt, pending, manual, ticks, enabled>>
Window ==
    /\ ticks < 2 /\ ticks' = ticks + 1
    /\ have' = IF enabled /\ (cloud \/ Bug # "blocked") THEN last ELSE have
    /\ receipt' = have'
    /\ UNCHANGED <<last, pending, manual, cloud, enabled>>
Confirm ==
    /\ receipt > 0
    /\ pending' = (pending /\ ((manual /\ Bug # "manual") \/ (receipt # last /\ Bug # "stale")))
    /\ receipt' = 0
    /\ UNCHANGED <<last, have, manual, cloud, ticks, enabled>>
Next == Copy \/ Check \/ Cloud \/ Window \/ Confirm
Spec == Init /\ [][Next]_vars /\ WF_vars(Window)
Safe == (manual \/ have < last => pending) /\ (~enabled => have = 0)
Opportunity == [](enabled => <>(have > 0))
=============================================================================
