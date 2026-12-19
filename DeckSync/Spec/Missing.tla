------------------------------ MODULE Missing ------------------------------
(* An original is absent from iCloud. A nearby peer can appear while a
   request is in flight. Its visit must not consume the next cloud retry. *)
EXTENDS Naturals
CONSTANT Bug
VARIABLES due, offered, running, early, retried, arrived
vars == <<due, offered, running, early, retried, arrived>>

Init ==
    /\ due = FALSE /\ offered = FALSE /\ running = "idle"
    /\ early = FALSE /\ retried = FALSE /\ arrived = FALSE

Visit ==
    /\ ~offered /\ ~arrived /\ offered' = TRUE
    /\ UNCHANGED <<due, running, early, retried, arrived>>

Deadline ==
    /\ ~due /\ due' = TRUE
    /\ UNCHANGED <<offered, running, early, retried, arrived>>

Ask ==
    /\ running = "idle" /\ ~arrived /\ ~retried /\ (offered \/ due)
    /\ running' = IF due \/ Bug = "reset" THEN "any" ELSE "nearby"
    /\ early' = (~due /\ running' = "any") /\ offered' = FALSE
    /\ retried' = (due /\ running' = "any")
    /\ UNCHANGED <<due, arrived>>

Answer ==
    /\ running # "idle" /\ running' = "idle" /\ arrived' \in BOOLEAN
    /\ due' = IF Bug = "postpone" /\ running = "nearby" THEN FALSE ELSE due
    /\ UNCHANGED <<offered, early, retried>>

Next == Visit \/ Deadline \/ Ask \/ Answer
Spec == Init /\ [][Next]_vars /\ WF_vars(Ask) /\ WF_vars(Answer)
NoExtraFetch == ~early
Retry == due ~> (retried \/ arrived)
Opportunity == offered ~> (running # "idle" \/ arrived \/ retried)
============================================================================
