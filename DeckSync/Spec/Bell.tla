-------------------------------- MODULE Bell --------------------------------
(* A Mac and a phone whose app the system stops at any moment: before it    *)
(* has closed its channel, before it has said that it goes to the           *)
(* background, and also just after the bell has woken it. A stopped app     *)
(* hears only the bell. When it goes on, it first closes a channel that it  *)
(* had left open, and may not get another one at that moment.               *)
(* The phone is the released one. Only the Mac can be changed.              *)
EXTENDS Naturals
CONSTANT Bug
VARIABLES app, channel, says, late, bell, spent, last, have, sure, keeps, wanted, here
vars == <<app, channel, says, late, bell, spent, last, have, sure, keeps, wanted, here>>
Copies == 2

TypeOK ==
    /\ app \in {"runs", "stopped"} /\ channel \in {"none", "open"}
    /\ says \in {"front", "rests"}
    /\ {late, bell, spent, keeps, wanted, here} \subseteq BOOLEAN
    /\ last \in 0..Copies /\ have \in 0..last /\ sure \in 0..have

Init ==
    /\ app = "runs" /\ channel = "open" /\ says = "front"
    /\ late = FALSE /\ bell = FALSE /\ spent = FALSE
    /\ last \in 0..1 /\ have = 0 /\ sure = 0 \* The phone may lack something older than this connection.
    /\ keeps \in BOOLEAN /\ wanted = FALSE /\ here = FALSE

Rings == Bug # "trust" \/ says = "rests"

(* Something is copied on the Mac.                                          *)
Copy ==
    /\ last < Copies /\ last' = last + 1 /\ bell' = (bell \/ Rings)
    /\ UNCHANGED <<app, channel, says, late, spent, have, sure, keeps, wanted, here>>

(* The person opens the clips on the Mac. The keyboard of the phone may     *)
(* have kept a copy that its app does not know of.                          *)
Look ==
    /\ ~wanted /\ keeps /\ wanted' = TRUE /\ here' = FALSE /\ bell' = TRUE
    /\ UNCHANGED <<app, channel, says, late, spent, last, have, sure, keeps>>

Rest ==
    /\ app = "runs" /\ says = "front" /\ says' = "rests"
    /\ UNCHANGED <<app, channel, late, bell, spent, last, have, sure, keeps, wanted, here>>

Stop ==
    /\ app = "runs" /\ app' = "stopped"
    /\ UNCHANGED <<channel, says, late, bell, spent, last, have, sure, keeps, wanted, here>>

(* The timer of a stopped app runs out.                                     *)
Expire ==
    /\ app = "stopped" /\ says = "rests" /\ channel = "open" /\ ~late /\ late' = TRUE
    /\ UNCHANGED <<app, channel, says, bell, spent, last, have, sure, keeps, wanted, here>>

(* A visit that is long enough. In the background the phone says at its end *)
(* that it has everything.                                                  *)
Exchange ==
    /\ app = "runs" /\ channel = "open" /\ have' = last /\ keeps' = FALSE
    /\ sure' = IF says = "rests" THEN last ELSE sure
    /\ <<have, keeps, sure>>' # <<have, keeps, sure>>
    /\ UNCHANGED <<app, channel, says, late, bell, spent, last, wanted, here>>

Close ==
    /\ app = "runs" /\ channel = "open" /\ says = "rests" /\ sure = last /\ ~keeps
    /\ channel' = "none" /\ wanted' = (wanted /\ ~here) /\ here' = FALSE
    /\ UNCHANGED <<app, says, late, bell, spent, last, have, sure, keeps>>

Wake ==
    /\ bell /\ bell' = FALSE /\ app' = "runs" /\ says' = "rests" /\ late' = FALSE
    /\ UNCHANGED <<last, have, sure, keeps>>

Come ==
    /\ Wake /\ channel' = "open" /\ here' = TRUE /\ spent' = FALSE
    /\ wanted' = (wanted /\ Bug # "arrival")

(* The system still closes the channel before: the one that was left open,  *)
(* or one that ended a moment ago.                                          *)
Miss ==
    /\ Wake /\ (channel = "none" \/ late) /\ channel' = "none"
    /\ here' = FALSE /\ spent' = (channel = "open")
    /\ UNCHANGED wanted

(* The Mac: the phone is not here and has not come for everything.          *)
Again ==
    /\ channel = "none" /\ ~bell
    /\ CASE Bug = "once" -> FALSE
         [] Bug = "spent" -> spent
         [] OTHER -> sure < last \/ wanted
    /\ bell' = TRUE /\ spent' = FALSE
    /\ UNCHANGED <<app, channel, says, late, last, have, sure, keeps, wanted, here>>

(* The Mac: a device in the background has been silent for longer than it   *)
(* may keep a channel.                                                      *)
LetGo ==
    /\ Bug # "keep" /\ app = "stopped" /\ says = "rests" /\ channel = "open"
    /\ channel' = "none" /\ late' = FALSE /\ here' = FALSE
    /\ UNCHANGED <<app, says, bell, spent, last, have, sure, keeps, wanted>>

Next ==
    \/ Copy \/ Look \/ Rest \/ Stop \/ Expire \/ Exchange \/ Close \/ Come \/ Miss
    \/ Again \/ LetGo

(* The system opens a channel, and lets the app run long enough, now and    *)
(* then. The code gives up after some rings, until something is new.        *)
Spec ==
    /\ Init /\ [][Next]_vars
    /\ SF_vars(Come) /\ WF_vars(Again) /\ WF_vars(LetGo) /\ SF_vars(Exchange)

(* A phone that stopped without a word is found out by the next copy.       *)
Arrives == <>[](have = last \/ (last < Copies /\ says = "front"))
Fetched == wanted ~> ~keeps
(* Nobody looks connected for good who is not.                              *)
Honest == (app = "stopped" /\ says = "rests" /\ channel = "open") ~> (app = "runs" \/ channel = "none")
=============================================================================
