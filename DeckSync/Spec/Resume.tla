-------------------------------- MODULE Resume --------------------------------
(***************************************************************************)
(* The secrets that two devices keep for their next connection. A          *)
(* connection takes one that both have, and both go one step further, so   *)
(* that a device that is stolen later opens nothing that was recorded. The *)
(* app can end between any two steps, two connections can be open at once  *)
(* over different ways, and once a day fresh secrets are mixed in.         *)
(*                                                                         *)
(* A secret is a generation and the path on which it came about. Nobody    *)
(* can go back on the path. Every action names the Swift code that takes   *)
(* the same step.                                                          *)
(***************************************************************************)
EXTENDS Integers, Sequences, FiniteSets, TLC

CONSTANTS
    Lines,          \* connections that can be open at the same time, for example {1, 2}
    MaxSessions,    \* how many connections there are in all
    MaxFresh,       \* how often fresh secrets are mixed in
    MaxRestores,    \* how often a device gets an older copy of what it keeps
    Bug             \* "none", or the name of a mistake that must be found

VARIABLES
    holds,          \* holds[d]: the secrets that device d has stored
    copy,           \* copy[d]: an older state of them
    call,           \* call[l]: the secrets that the caller has shown tags of
    used,           \* used[l]: the secret of the connection, or None
    isOn,           \* isOn[l]: devices that have gone one step further on this connection
    wire,           \* wire[l][d]: what is on its way to device d
    over,           \* secrets of connections that both have confirmed
    sessions, fresh, restores

vars == <<holds, copy, call, used, isOn, wire, over, sessions, fresh, restores>>

Devices == {"caller", "host"}
Other(d) == IF d = "caller" THEN "host" ELSE "caller"
None == [gen |-> 0, path |-> <<>>]
Root(n) == [gen |-> 1, path |-> <<n>>]

(* ChainSecret.next and ChainSecret.mixed *)
Step(s) == [gen |-> s.gen + 1, path |-> Append(s.path, 0)]
Mixed(s, n) == [gen |-> s.gen + 1, path |-> Append(s.path, n)]

(* Both devices have to agree on which of two secrets is the newer one,    *)
(* also when they got them in different orders.                            *)
RECURSIVE PathLess(_, _)
PathLess(a, b) ==
    IF a = <<>> \/ b = <<>> THEN Len(a) < Len(b)
    ELSE IF Head(a) # Head(b) THEN Head(a) < Head(b) ELSE PathLess(Tail(a), Tail(b))
Less(d, x, y) ==
    \/ x.gen < y.gen
    \/ /\ x.gen = y.gen
       /\ IF Bug = "own-order" /\ d = "host" THEN PathLess(y.path, x.path) ELSE PathLess(x.path, y.path)

Newest(d, S) == CHOOSE s \in S : \A t \in S : t = s \/ Less(d, t, s)

(* Over another connection both may have gone further already. What is     *)
(* older than all that a device has is past and does not come back.        *)
Keep(d, s) ==
    IF Bug = "bring-back" \/ \E t \in holds[d] : ~Less(d, s, t) THEN holds[d] \cup {s} ELSE holds[d]

Init ==
    /\ holds = [d \in Devices |-> {Root(1)}]
    /\ copy = [d \in Devices |-> {Root(1)}]
    /\ call = [l \in Lines |-> {}]
    /\ used = [l \in Lines |-> None]
    /\ isOn = [l \in Lines |-> {}]
    /\ wire = [l \in Lines |-> [d \in Devices |-> <<>>]]
    /\ over = {}
    /\ sessions = 0
    /\ fresh = 1
    /\ restores = 0

------------------------------------------------------------------------------
Call(l) ==
    /\ sessions < MaxSessions
    /\ used[l] = None
    /\ call[l] = {}
    /\ sessions' = sessions + 1
    /\ call' = [call EXCEPT ![l] = holds["caller"]]
    /\ UNCHANGED <<holds, copy, used, isOn, wire, over, fresh, restores>>

(* The newest that both have. Without one everything begins anew: Agree. *)
Answer(l) ==
    /\ call[l] # {}
    /\ used[l] = None
    /\ LET both == call[l] \cap holds["host"]
       IN  /\ both # {}
           /\ used' = [used EXCEPT ![l] = Newest("host", both)]
    /\ call' = [call EXCEPT ![l] = {}]
    /\ UNCHANGED <<holds, copy, isOn, wire, over, sessions, fresh, restores>>

(* DeviceChains.advance. The first frame of the other device has shown that *)
(* it has the secret. The next one is stored, then the other device hears   *)
(* that it is.                                                              *)
Advance(l, d) ==
    /\ used[l] # None
    /\ d \notin isOn[l]
    /\ isOn' = [isOn EXCEPT ![l] = @ \cup {d}]
    /\ LET kept == Keep(d, Step(used[l]))
       IN  /\ holds' = [holds EXCEPT ![d] = IF Bug = "replace-at-once" THEN kept \ {used[l]} ELSE kept]
           /\ wire' = [wire EXCEPT ![l][Other(d)] = IF Step(used[l]) \in kept THEN Append(@, Step(used[l])) ELSE @]
    /\ UNCHANGED <<copy, call, used, over, sessions, fresh, restores>>

(* DeviceChains.confirm. What is older than something that the other device *)
(* has too is not needed any more.                                          *)
Confirm(l, d) ==
    /\ wire[l][d] # <<>>
    /\ LET x == Head(wire[l][d])
           isKnown == IF Bug = "count-only" THEN \E y \in holds[d] : y.gen = x.gen ELSE x \in holds[d]
       IN  /\ holds' = [holds EXCEPT ![d] = IF isKnown THEN {y \in @ : IF Bug = "count-only" THEN y.gen >= x.gen ELSE ~Less(d, y, x)} ELSE @]
           /\ over' = IF isKnown /\ x = Step(used[l]) THEN over \cup {<<d, used[l]>>} ELSE over
    /\ wire' = [wire EXCEPT ![l][d] = Tail(@)]
    /\ UNCHANGED <<copy, call, used, isOn, sessions, fresh, restores>>

(* Once a day: the host stores the result and answers, then the caller does *)
(* the same.                                                                *)
Refresh(l) ==
    /\ fresh <= MaxFresh
    /\ isOn[l] = Devices
    /\ Step(used[l]) \in holds["host"]
    /\ LET m == Mixed(Step(used[l]), fresh)
       IN  /\ holds' = [holds EXCEPT !["host"] = @ \cup {m}]
           /\ wire' = [wire EXCEPT ![l]["caller"] = Append(@, [m EXCEPT !.gen = 0 - m.gen])]
    /\ fresh' = fresh + 1
    /\ UNCHANGED <<copy, call, used, isOn, over, sessions, restores>>

(* A negative generation stands for the answer that has the fresh secrets. *)
Refreshed(l) ==
    /\ wire[l]["caller"] # <<>>
    /\ Head(wire[l]["caller"]).gen < 0
    /\ LET x == Head(wire[l]["caller"])
           m == [x EXCEPT !.gen = 0 - x.gen]
           kept == Keep("caller", m)
       IN  /\ holds' = [holds EXCEPT !["caller"] = IF m \in kept THEN {y \in kept : ~Less("caller", y, m)} ELSE kept]
           /\ wire' = [wire EXCEPT ![l]["caller"] = Tail(@), ![l]["host"] = IF m \in kept THEN Append(@, m) ELSE @]
    /\ UNCHANGED <<copy, call, used, isOn, over, sessions, fresh, restores>>

Close(l) ==
    /\ used[l] # None \/ call[l] # {}
    /\ call' = [call EXCEPT ![l] = {}]
    /\ used' = [used EXCEPT ![l] = None]
    /\ isOn' = [isOn EXCEPT ![l] = {}]
    /\ wire' = [wire EXCEPT ![l] = [d \in Devices |-> <<>>]]
    /\ UNCHANGED <<holds, copy, over, sessions, fresh, restores>>

Backup(d) ==
    /\ restores < MaxRestores
    /\ copy[d] # holds[d]
    /\ copy' = [copy EXCEPT ![d] = holds[d]]
    /\ UNCHANGED <<holds, call, used, isOn, wire, over, sessions, fresh, restores>>

Restore(d) ==
    /\ restores < MaxRestores
    /\ restores' = restores + 1
    /\ holds' = [holds EXCEPT ![d] = copy[d]]
    /\ call' = [l \in Lines |-> {}]
    /\ used' = [l \in Lines |-> None]
    /\ isOn' = [l \in Lines |-> {}]
    /\ wire' = [l \in Lines |-> [x \in Devices |-> <<>>]]
    /\ UNCHANGED <<copy, over, sessions, fresh>>

(* There is none that both have: the whole agreement, with pinned           *)
(* identities. Its secret is newer than all that the two had.               *)
Agree(l) ==
    /\ call[l] # {}
    /\ call[l] \cap holds["host"] = {}
    /\ LET all == holds["caller"] \cup holds["host"]
           new == Mixed(CHOOSE s \in all : \A t \in all : t.gen <= s.gen, 100 + sessions)
       IN  /\ holds' = [d \in Devices |-> {new}]
    /\ call' = [call EXCEPT ![l] = {}]
    /\ UNCHANGED <<copy, used, isOn, wire, over, sessions, fresh, restores>>

Next ==
    \/ \E l \in Lines : \/ Call(l) \/ Answer(l) \/ Refresh(l) \/ Refreshed(l) \/ Close(l) \/ Agree(l)
                        \/ \E d \in Devices : Advance(l, d)
                        \/ \E d \in Devices : wire[l][d] # <<>> /\ Head(wire[l][d]).gen > 0 /\ Confirm(l, d)
    \/ \E d \in Devices : Backup(d) \/ Restore(d)

Spec == Init /\ [][Next]_vars

------------------------------------------------------------------------------
(* The whole agreement is not needed again after the first time, whatever   *)
(* ends when.                                                               *)
CommonSecret == restores = 0 => holds["caller"] \cap holds["host"] # {}

(* When a device has heard that the other one went on, it does not have the *)
(* secret of the connection any more, nor anything before it.               *)
PastIsClosed ==
    restores = 0 => \A <<d, s>> \in over : \A y \in holds[d] : y # s /\ ~(y.gen <= s.gen /\ SubSeq(s.path, 1, Len(y.path)) = y.path)

(* What a device keeps does not grow.                                       *)
Few == \A d \in Devices : Cardinality(holds[d]) <= 8
==============================================================================
