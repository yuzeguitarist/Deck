---------------------------- MODULE OriginalPaths ----------------------------
(* A keyboard picture is larger than two MiB and fits in eight. Each         *)
(* faster route can fail, including a network connection to the same peer.  *)
(* A sleeping peer can close its idle route before iCloud answers.           *)
(* Blobs.tla covers the identity of parts and the file that receives them.   *)
EXTENDS Naturals
CONSTANT Bug
VARIABLES paths, resting, tried, done
vars == <<paths, resting, tried, done>>
LAN == 1
Cloud == 2
Bluetooth == 3

Init ==
    /\ paths \in SUBSET {LAN, Cloud, Bluetooth}
    /\ resting \in BOOLEAN
    /\ tried = 0 /\ done = FALSE

Order == IF resting /\ Bug # "idle" THEN <<LAN, Bluetooth, Cloud>> ELSE <<LAN, Cloud, Bluetooth>>

Try ==
    /\ ~done /\ tried < 3
    /\ tried' = tried + 1
    /\ done' = (Order[tried'] \in paths /\
                 (Order[tried'] # Bluetooth \/ (Bug # "small-only" /\ ~(resting /\ tried' = 3))))
    /\ UNCHANGED <<paths, resting>>

Spec == Init /\ [][Try]_vars
TakesAvailable == tried = 3 /\ paths # {} => done
FastFirst == tried = 3 => LAN \notin paths /\ Order[2] \notin paths
=============================================================================
