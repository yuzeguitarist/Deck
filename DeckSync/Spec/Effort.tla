---- MODULE Effort ----
CONSTANT Bug
VARIABLES draft, queued, applied
Init == draft = "low" /\ queued = "none" /\ applied = "none"
Next == \/ /\ queued = "none" /\ queued' = draft /\ UNCHANGED <<draft, applied>>
        \/ /\ queued # "none" /\ draft' = "high" /\ UNCHANGED <<queued, applied>>
        \/ /\ queued # "none" /\ applied' = (IF Bug THEN draft ELSE queued)
           /\ UNCHANGED <<draft, queued>>
BoundToQuestion == applied = "none" \/ applied = queued
====
