------------------------------- MODULE Delivery -------------------------------
(* One direct connection, a live clip and an original. Its source may stay
   busy forever. A replica change during a read must still wake the writer. *)
EXTENDS Naturals
CONSTANT Bug
VARIABLES last, sent, reading, wanted, original
vars == <<last, sent, reading, wanted, original>>

Init ==
    /\ last = 0 /\ sent = 0 /\ reading = 0 /\ wanted = FALSE
    /\ original = "none"

Copy ==
    /\ last < 3 /\ last' = last + 1 /\ wanted' = TRUE
    /\ UNCHANGED <<sent, reading, original>>

Ask ==
    /\ original = "none" /\ original' = "checking"
    /\ UNCHANGED <<last, sent, reading, wanted>>

Finish ==
    /\ original = "checking" /\ original' \in {"ready", "missing"}
    /\ UNCHANGED <<last, sent, reading, wanted>>

Drop ==
    /\ original \in {"checking", "ready"} /\ original' = "dropped"
    /\ UNCHANGED <<last, sent, reading, wanted>>

Read ==
    /\ reading = 0 /\ wanted /\ (Bug # "block" \/ original # "checking")
    /\ reading' = last /\ wanted' = FALSE
    /\ UNCHANGED <<last, sent, original>>

Write ==
    /\ reading > 0 /\ sent' = reading /\ reading' = 0
    /\ wanted' = (wanted /\ Bug # "lost-wake")
    /\ UNCHANGED <<last, original>>

Next == Copy \/ Ask \/ Finish \/ Drop \/ Read \/ Write
Spec == Init /\ [][Next]_vars /\ WF_vars(Read) /\ WF_vars(Write)
NoLostWake == sent < last => wanted \/ reading = last
Delivered == <>([](sent = last))
==============================================================================
