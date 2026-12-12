------------------------------- MODULE CatchUp -------------------------------
(***************************************************************************)
(* One direction of Direct on a Bluetooth link. The second document is     *)
(* large. A receiver can have it through iCloud, or still need it when      *)
(* iCloud stops working or only the sender has service. A later small      *)
(* document goes through either way.                                        *)
(* Sending a page and committing it is one step here. Direct checks cuts   *)
(* between those steps and restores of the file.                            *)
(***************************************************************************)
EXTENDS Naturals
CONSTANT Bug
VARIABLES last, sent, stored, seen, cloud, expired, confirm, complete

vars == <<last, sent, stored, seen, cloud, expired, confirm, complete>>

Init ==
    /\ last = 0 /\ sent = 0 /\ stored = {} /\ seen = 0
    /\ cloud = TRUE /\ expired = FALSE /\ confirm = TRUE /\ complete = FALSE

Copy ==
    /\ last < 3 /\ last' = last + 1
    /\ UNCHANGED <<sent, stored, seen, cloud, expired, confirm, complete>>

Pull ==
    /\ cloud /\ last >= 2 /\ 2 \notin stored
    /\ stored' = stored \cup {2}
    /\ UNCHANGED <<last, sent, seen, cloud, expired, confirm, complete>>

(* Exchange.setHasOtherWay: go back at least as far as the first gap. *)
LoseCloud ==
    /\ cloud /\ cloud' = FALSE
    /\ sent' = IF Bug = "no-replay" THEN sent ELSE seen
    /\ UNCHANGED <<last, stored, seen, expired, confirm, complete>>

(* A working upload says nothing about the receiver's connection. *)
Expire ==
    /\ cloud /\ ~expired /\ sent > seen /\ expired' = TRUE
    /\ sent' = IF Bug = "trust-upload" THEN sent ELSE seen
    /\ UNCHANGED <<last, stored, seen, cloud, confirm, complete>>

(* Exchange.begin, including a reconnect with nothing new. *)
Reconnect ==
    /\ sent = last /\ ~confirm
    /\ sent' = seen /\ confirm' = (Bug # "silent-resume") /\ complete' = FALSE
    /\ expired' = FALSE
    /\ UNCHANGED <<last, stored, seen, cloud>>

(* Exchange.want / nextNews, NearbyLink.handle after Replica.receive. *)
Send ==
    /\ sent < last \/ confirm
    /\ LET n == IF sent < last THEN sent + 1 ELSE sent
           skip == n = 2 /\ cloud /\ ~expired /\ 2 \notin stored
           whole == seen = sent /\ ~skip
       IN  /\ sent' = n
           /\ stored' = IF skip \/ n = 0 THEN stored ELSE stored \cup {n}
           /\ seen' = IF whole THEN n ELSE seen
           /\ complete' = IF whole THEN n = last ELSE Bug = "stale" /\ complete
    /\ confirm' = FALSE
    /\ UNCHANGED <<last, cloud, expired>>

Next == Copy \/ Pull \/ LoseCloud \/ Expire \/ Reconnect \/ Send
Spec == Init /\ [][Next]_vars

SeenMeansHas == 1..seen \subseteq stored
CompleteMeansHas == complete => 1..sent \subseteq stored
AfterLoss == (~cloud \/ expired) /\ ~confirm /\ sent = last => complete /\ seen = last
=============================================================================
