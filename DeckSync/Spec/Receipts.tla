----------------------------- MODULE Receipts -----------------------------
(* An exchange can return a checkpoint with an acknowledgement. The
   checkpoint covers only the contiguous prefix, even when a later live
   copy arrived first. A timer can win the race with a returning page.
   In a burst the next page can cover an empty checkpoint still waiting. *)
EXTENDS Naturals
CONSTANT Bug
VARIABLES prefix, ready, waiting, acknowledged, seen, held, newer
vars == <<prefix, ready, waiting, acknowledged, seen, held, newer>>
Init ==
    /\ prefix \in 0..2 /\ ready = FALSE /\ waiting = TRUE
    /\ acknowledged = FALSE /\ seen = 0 /\ held = FALSE /\ newer = FALSE
Page ==
    /\ ~ready /\ ready' = TRUE
    /\ UNCHANGED <<prefix, waiting, acknowledged, seen, held, newer>>
Timer ==
    /\ waiting /\ waiting' = FALSE /\ acknowledged' = TRUE
    /\ seen' = IF held THEN prefix ELSE seen
    /\ held' = FALSE /\ UNCHANGED <<prefix, ready, newer>>
Return ==
    /\ ready /\ seen < prefix /\ ~held
    /\ seen' = IF waiting /\ Bug = "advance" THEN 3 ELSE prefix
    /\ waiting' = FALSE
    /\ acknowledged' = (acknowledged \/ (waiting /\ Bug # "lost"))
    /\ UNCHANGED <<prefix, ready, held, newer>>
Hold ==
    /\ ready /\ waiting /\ ~held /\ ~newer /\ held' = TRUE
    /\ UNCHANGED <<prefix, ready, waiting, acknowledged, seen, newer>>
Cover ==
    /\ held /\ ~newer /\ newer' = TRUE /\ seen' = prefix + 1
    /\ held' = (Bug = "stale")
    /\ UNCHANGED <<prefix, ready, waiting, acknowledged>>
Next == Page \/ Timer \/ Return \/ Hold \/ Cover
Spec == Init /\ [][Next]_vars /\ WF_vars(Page) /\ WF_vars(Timer) /\ WF_vars(Return)
Contiguous == IF newer THEN seen = prefix + 1 ELSE seen <= prefix
Delivered == <>(seen >= prefix /\ acknowledged)
===========================================================================
