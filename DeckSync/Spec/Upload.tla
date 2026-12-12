------------------------------- MODULE Upload -------------------------------
(* One device, two originals, newest first. The second fits beside the     *)
(* first on either network, only on the cheaper one, or needs a request   *)
(* of its own. For a large original we start at its last two parts.       *)
(* Blobs.tla covers the order of the parts and deletion of old copies.    *)
EXTENDS Naturals
CONSTANT Bug
VARIABLES size, path, left, held, stamp, round, session, flight, answered, saved
vars == <<size, path, left, held, stamp, round, session, flight, answered, saved>>

Items == {1, 2}
Paths == {"offline", "constrained", "expensive", "normal"}
Limit == 100000000
First == 131072
Budget(p) == CASE p = "normal" -> 2097152 [] p = "expensive" -> 262144 [] OTHER -> 0
Parts(i) == IF i = 2 /\ size >= Limit THEN 2 ELSE 1
Idle == [items |-> {}, path |-> "offline", stamp |-> 0, round |-> 0, session |-> 0]

Init ==
    /\ size \in {First, 1048576, Limit, Limit + 1}
    /\ path = "offline"
    /\ left = [i \in Items |-> Parts(i)] /\ held = {}
    /\ stamp = 0 /\ round = 0 /\ session = 0
    /\ flight = Idle /\ answered = FALSE /\ saved = {}

(* A change of path affects the next dispatch. An outstanding request can
   still complete, including one admitted before Low Data Mode began. *)
ChangePath ==
    /\ path' \in Paths \ {path}
    /\ UNCHANGED <<size, left, held, stamp, round, session, flight, answered, saved>>

(* CloudOriginals.move. Two items suffice to cross the byte budget. *)
Eligible == {i \in Items \ held : left[i] > 0 /\ (i = 1 \/ path # "constrained" \/ size <= Limit)}
Dispatch ==
    /\ flight = Idle /\ path # "offline" /\ Eligible # {}
    /\ LET batch == IF Eligible = Items /\ First + size > Budget(path) THEN {1} ELSE Eligible
       IN flight' = [items |-> batch, path |-> path, stamp |-> stamp, round |-> round, session |-> session]
    /\ UNCHANGED <<size, path, left, held, stamp, round, session, answered, saved>>

(* Each record has its own result, even in one CloudKit operation. *)
Reply(ok) ==
    /\ flight # Idle /\ ~answered
    /\ saved' = ok /\ answered' = TRUE
    /\ UNCHANGED <<size, path, left, held, stamp, round, session, flight>>

(* Replica.saved and CloudOriginals.stop. A change to one item leaves the
   answer for its neighbour valid. A stopped worker cannot count either. *)
Current(i) ==
    /\ session = flight.session
    /\ stamp # i \/ stamp = flight.stamp
    /\ round # i \/ round = flight.round

Apply ==
    /\ answered
    /\ LET valid == {i \in flight.items : Bug = "stale" \/ Current(i)}
           accepted == IF Bug = "whole-batch" /\ saved # {} THEN valid ELSE valid \cap saved
       IN  /\ left' = [i \in Items |-> IF i \notin accepted THEN left[i]
                                       ELSE IF flight.path = "normal" THEN 0 ELSE left[i] - 1]
           /\ held' = held \cup (valid \ accepted)
    /\ flight' = Idle /\ answered' = FALSE /\ saved' = {}
    /\ UNCHANGED <<size, path, stamp, round, session>>

(* The delay of a refused record has elapsed. *)
Retry ==
    /\ held # {} /\ held' = {}
    /\ UNCHANGED <<size, path, left, stamp, round, session, flight, answered, saved>>

(* One new copy and one fresh upload of the same copy, in either order. *)
Replace(i) ==
    /\ (\/ stamp = 0 /\ stamp' = i /\ UNCHANGED round
        \/ round = 0 /\ round' = i /\ UNCHANGED stamp)
    /\ left' = [left EXCEPT ![i] = Parts(i)] /\ held' = held \ {i}
    /\ UNCHANGED <<size, path, session, flight, answered, saved>>

Restart ==
    /\ session = 0 /\ session' = 1 /\ held' = {}
    /\ UNCHANGED <<size, path, left, stamp, round, flight, answered, saved>>

Next ==
    \/ ChangePath \/ Dispatch \/ Apply \/ Retry \/ Restart
    \/ \E i \in Items : Replace(i)
    \/ \E ok \in SUBSET flight.items : Reply(ok)

(* Failures may recur, but a request eventually gets a successful reply. *)
Spec == Init /\ [][Next]_vars /\ WF_vars(Dispatch) /\ WF_vars(Retry)
        /\ SF_vars(Reply(flight.items)) /\ WF_vars(Apply)

Admitted ==
    /\ flight.path = "offline" => flight.items = {}
    /\ flight.path = "constrained" /\ size > Limit => 2 \notin flight.items
    /\ flight.items = Items => First + size <= Budget(flight.path)

OnlySaved == [][\A i \in Items : left'[i] < left[i] =>
    answered /\ i \in saved /\ Current(i) /\ (flight.path = "normal" \/ left'[i] + 1 = left[i])]_vars

(* Small originals do not wait for large ones. Once the network permits
   all originals again, even a failed or superseded batch drains. *)
Settles == \A i \in Items :
    <>[](path # "offline" /\ (i = 1 \/ size <= Limit \/ path # "constrained")) => <>[](left[i] = 0)
=============================================================================
