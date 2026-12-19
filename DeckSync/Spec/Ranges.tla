------------------------------- MODULE Ranges -------------------------------
(* Two authenticated sources of a copy with a whole-content digest. Each
   owns a disjoint range. A survivor can take the missing part of the other.
   An interrupted file may keep only its contiguous prefix. *)
EXTENDS Naturals
CONSTANT Bug
VARIABLES running, have, resumed, checked, published
vars == <<running, have, resumed, checked, published>>
Ways == {1, 2}
Bytes == 1..4
Part(n) == IF n = 1 THEN 1..2 ELSE 3..4
Init ==
    /\ running = Ways /\ have = {} /\ resumed = 0
    /\ checked = FALSE /\ published = FALSE
Take(n) ==
    /\ n \in running
    /\ LET wanted == IF running = {n} THEN Bytes ELSE Part(n)
       IN \E b \in wanted \ have :
          /\ \A i \in wanted : i < b => i \in have
          /\ have' = have \cup {b}
    /\ UNCHANGED <<running, resumed, checked, published>>
Cut(n) ==
    /\ n \in running /\ running' = running \ {n}
    /\ UNCHANGED <<have, resumed, checked, published>>
Keep ==
    /\ running = {} /\ have # Bytes
    /\ LET prefix == CHOOSE k \in 0..4 : (1..k) \subseteq have /\ (k+1) \notin have
       IN resumed' = IF Bug = "hole" /\ 4 \in have THEN 4 ELSE prefix
    /\ UNCHANGED <<running, have, checked, published>>
Check ==
    /\ have = Bytes /\ ~checked /\ checked' = TRUE
    /\ UNCHANGED <<running, have, resumed, published>>
Publish ==
    /\ (checked \/ Bug = "unchecked") /\ have = Bytes /\ published' = TRUE
    /\ UNCHANGED <<running, have, resumed, checked>>
Receive == \E n \in Ways : Take(n)
Next == Receive \/ (\E n \in Ways : Cut(n)) \/ Keep \/ Check \/ Publish
Spec == Init /\ [][Next]_vars /\ WF_vars(Receive) /\ WF_vars(Check) /\ WF_vars(Publish)
Whole == ((1..resumed) \subseteq have) /\ (published => checked /\ have = Bytes)
Finish == (<>(running = {})) \/ <>published
=============================================================================
