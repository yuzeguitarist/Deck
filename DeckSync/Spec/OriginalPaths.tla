---------------------------- MODULE OriginalPaths ----------------------------
(* A keyboard picture is larger than two MiB and fits in eight. Each         *)
(* faster route can fail, including a network connection to the same peer.  *)
(* Blobs.tla covers the identity of parts and the file that receives them.   *)
EXTENDS Naturals
CONSTANT Bug
VARIABLES paths, tried, done
vars == <<paths, tried, done>>
LAN == 1
Cloud == 2
Bluetooth == 3

Init ==
    /\ paths \in SUBSET {LAN, Cloud, Bluetooth}
    /\ tried = 0 /\ done = FALSE

Try ==
    /\ ~done /\ tried < Bluetooth
    /\ tried' = tried + 1
    /\ done' = (tried' \in paths /\ (tried' # Bluetooth \/ Bug # "small-only"))
    /\ UNCHANGED paths

Spec == Init /\ [][Try]_vars
TakesAvailable == tried = Bluetooth /\ paths # {} => done
FastFirst == tried = Bluetooth => LAN \notin paths /\ Cloud \notin paths
=============================================================================
