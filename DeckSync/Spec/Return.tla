------------------------------- MODULE Return -------------------------------
(* Deck on the Mac starts again while the system of the phone stays         *)
(* connected to the Mac. That system hears of the services of Deck only     *)
(* after a while. The app on the phone is woken by the advertisement, asks  *)
(* its system once whether Deck is there, and does not ask again before     *)
(* somebody opens it.                                                       *)
CONSTANT Bug
VARIABLES deck, heard, shown, asked, linked
vars == <<deck, heard, shown, asked, linked>>

TypeOK ==
    /\ {heard, shown, asked, linked} \subseteq BOOLEAN
    /\ deck \in {"off", "offered"}
Init == deck = "off" /\ heard = FALSE /\ shown = FALSE /\ asked = FALSE /\ linked = FALSE

Start ==
    /\ deck = "off" /\ deck' = "offered"
    /\ shown' = (Bug = "eager")
    /\ UNCHANGED <<heard, asked, linked>>

Hear ==
    /\ deck = "offered" /\ ~heard /\ heard' = TRUE
    /\ UNCHANGED <<deck, shown, asked, linked>>

(* The model takes for granted that the wait is long enough. Three seconds  *)
(* were chosen from logs, and that system can take longer.                  *)
Show ==
    /\ deck = "offered" /\ ~shown /\ heard /\ shown' = TRUE
    /\ UNCHANGED <<deck, heard, asked, linked>>

Ask ==
    /\ shown /\ ~asked /\ asked' = TRUE /\ linked' = heard
    /\ UNCHANGED <<deck, heard, shown>>

Next == Start \/ Hear \/ Show \/ Ask
Spec == Init /\ [][Next]_vars /\ WF_vars(Next)
ComesBack == <>linked
=============================================================================
