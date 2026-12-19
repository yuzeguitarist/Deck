----------------------------- MODULE Receipts -----------------------------
(* An exchange can return a checkpoint with an acknowledgement. The
   checkpoint covers only the contiguous prefix, even when a later live
   copy arrived first. A timer can win the race with a returning page. *)
EXTENDS Naturals
CONSTANT Bug
VARIABLES prefix, ready, waiting, acknowledged, seen
vars == <<prefix, ready, waiting, acknowledged, seen>>
Init ==
    /\ prefix \in 0..2 /\ ready = FALSE /\ waiting = TRUE
    /\ acknowledged = FALSE /\ seen = 0
Page ==
    /\ ~ready /\ ready' = TRUE
    /\ UNCHANGED <<prefix, waiting, acknowledged, seen>>
Timer ==
    /\ waiting /\ waiting' = FALSE /\ acknowledged' = TRUE
    /\ UNCHANGED <<prefix, ready, seen>>
Return ==
    /\ ready /\ seen < prefix
    /\ seen' = IF waiting /\ Bug = "advance" THEN 3 ELSE prefix
    /\ waiting' = FALSE
    /\ acknowledged' = (acknowledged \/ (waiting /\ Bug # "lost"))
    /\ UNCHANGED <<prefix, ready>>
Next == Page \/ Timer \/ Return
Spec == Init /\ [][Next]_vars /\ WF_vars(Page) /\ WF_vars(Timer) /\ WF_vars(Return)
Contiguous == seen <= prefix
Delivered == <>(seen = prefix /\ acknowledged)
===========================================================================
