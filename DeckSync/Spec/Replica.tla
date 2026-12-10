------------------------------- MODULE Replica -------------------------------
(***************************************************************************)
(* One document of Deck's sync, replicated over any number of devices and  *)
(* one CloudKit record. Documents do not depend on each other, so one is   *)
(* enough. Every action names the Swift code that takes the same step.     *)
(*                                                                         *)
(* A document is a floor (`del`, the stamp of the last delete) and a map   *)
(* from field to stamp. A stamp is unique, so it stands for the value that *)
(* was written with it, and 0 stands for "no value".                       *)
(***************************************************************************)
EXTENDS Integers, FiniteSets, TLC

CONSTANTS
    Devices,        \* for example {d1, d2}
    MaxOps,         \* how many times people change the document
    Pruning,        \* TRUE: old tombstones are removed from the server
    Nearby,         \* TRUE: devices also hand documents to each other directly
    Suites,         \* TRUE: devices get a newer Deck that seals records in a new way
    Bug             \* "none", or the name of a mistake that must be found

Fields == {"content", "title"}

VARIABLES
    doc,            \* doc[d]: what device d has stored
    dirty,          \* dirty[d]: the server may lack something of doc[d]
    base,           \* base[d]: the server version that doc[d] includes, 0 = none
    flight,         \* flight[d]: the save request of device d
    server,         \* the record, with its change tag; tag 0 = there is none
    tags,           \* the last change tag that the server gave out
    cursor,         \* cursor[d]: the change that device d fetched last
    copied,         \* copied[d]: the person copied on d since d last had a base
    clock,          \* the hybrid clock, shared here: stamps only have to be unique and ordered
    ops,            \* how many changes people made
    horizon,        \* what was written at or before this stamp is old
    truth,          \* ghost: the join of everything that was ever written
    newer,          \* devices with the newer Deck
    isNew,          \* whether the record is sealed in the new way
    again           \* again[d]: the record is right, and device d would seal it in the new way

suites == <<newer, isNew, again>>
vars == <<doc, dirty, base, flight, server, tags, cursor, copied, clock, ops, horizon, truth, newer, isNew, again>>

------------------------------------------------------------------------------
(* The algebra: Document.swift *)

Max(a, b) == IF a >= b THEN a ELSE b

Empty == [del |-> 0, f |-> [x \in Fields |-> 0]]

Join(a, b) ==
    LET floor == Max(a.del, b.del)
        keep(x) == LET s == Max(a.f[x], b.f[x])
                   IN  IF Bug = "ignore-floor" \/ s > floor THEN s ELSE 0
    IN  [del |-> floor, f |-> [x \in Fields |-> keep(x)]]

Leq(a, b) == Join(a, b) = b

Alive(a) == a.f["content"] > a.del

(* `stale`: what the device knows of the server changed since the request  *)
(* left. In Swift this is a revision number beside the base.                *)
NoFlight == [state |-> "idle", doc |-> Empty, base |-> 0, tag |-> 0, stale |-> FALSE]

Counts(d) ==
    IF Bug = "compare-tags" THEN base[d] = flight[d].base ELSE ~flight[d].stale

------------------------------------------------------------------------------
Init ==
    /\ doc = [d \in Devices |-> Empty]
    /\ dirty = [d \in Devices |-> FALSE]
    /\ base = [d \in Devices |-> 0]
    /\ flight = [d \in Devices |-> NoFlight]
    /\ server = [doc |-> Empty, tag |-> 0]
    /\ tags = 0
    /\ cursor = [d \in Devices |-> 0]
    /\ copied = [d \in Devices |-> FALSE]
    /\ clock = 0
    /\ ops = 0
    /\ horizon = 0
    /\ truth = Empty
    /\ newer = {}
    /\ isNew = FALSE
    /\ again = [d \in Devices |-> FALSE]

------------------------------------------------------------------------------
(* What people do: Replica.edit *)

Write(d, new) ==
    /\ ops < MaxOps
    /\ ops' = ops + 1
    /\ clock' = clock + 1
    /\ doc' = [doc EXCEPT ![d] = new]
    /\ dirty' = [dirty EXCEPT ![d] = TRUE]
    /\ truth' = Join(truth, new)
    /\ again' = [again EXCEPT ![d] = FALSE]
    /\ UNCHANGED <<base, flight, server, tags, cursor, horizon, newer, isNew>>

Copy(d) ==
    /\ Write(d, [doc[d] EXCEPT !.f["content"] = clock + 1])
    /\ copied' = [copied EXCEPT ![d] = TRUE]

Rename(d) ==
    /\ Alive(doc[d])
    /\ Write(d, [doc[d] EXCEPT !.f["title"] = clock + 1])
    /\ UNCHANGED copied

Delete(d) ==
    /\ Alive(doc[d])
    /\ Write(d, [del |-> clock + 1, f |-> [x \in Fields |-> 0]])
    /\ copied' = [copied EXCEPT ![d] = FALSE]

------------------------------------------------------------------------------
(* Saving: CloudTransport.nextRecordZoneChangeBatch, then the server *)

Send(d) ==
    /\ dirty[d] \/ again[d]
    /\ flight[d].state = "idle"
    /\ flight' = [flight EXCEPT ![d] =
                    [NoFlight EXCEPT !.state = "sent", !.doc = doc[d], !.base = base[d]]]
    /\ UNCHANGED <<doc, dirty, base, server, tags, cursor, copied, clock, ops, horizon, truth, suites>>

ServerAccepts(d) ==
    /\ flight[d].state = "sent"
    /\ \/ flight[d].base = server.tag
       \/ Bug = "overwrite"
       \/ Bug = "reseal-blind" /\ again[d]
    /\ tags' = tags + 1
    /\ server' = [doc |-> flight[d].doc, tag |-> tags + 1]
    /\ flight' = [flight EXCEPT ![d].state = "saved", ![d].tag = tags + 1]
    /\ isNew' = (d \in newer)
    /\ UNCHANGED <<doc, dirty, base, cursor, copied, clock, ops, horizon, truth, newer, again>>

ServerRefuses(d) ==
    /\ flight[d].state = "sent"
    /\ flight[d].base # server.tag
    /\ Bug # "overwrite"
    /\ ~(Bug = "reseal-blind" /\ again[d])
    /\ flight' = [flight EXCEPT ![d] =
                    [@ EXCEPT !.state = "conflict", !.doc = server.doc, !.tag = server.tag]]
    /\ UNCHANGED <<doc, dirty, base, server, tags, cursor, copied, clock, ops, horizon, truth, suites>>

(* The answer comes: Replica.confirm. It counts only when no fetch came    *)
(* between. Change tags have no order, so nothing else can tell an old     *)
(* answer from a new one. It is not enough to compare the bases: a record  *)
(* can be created, deleted and pruned while the answer is on its way, and  *)
(* then the base is "none" before and after.                               *)
Saved(d) ==
    /\ flight[d].state = "saved"
    /\ flight' = [flight EXCEPT ![d] = NoFlight]
    /\ IF Counts(d)
       THEN /\ base' = [base EXCEPT ![d] = flight[d].tag]
            /\ dirty' = [dirty EXCEPT ![d] =
                            IF Bug = "blind-ack" THEN FALSE ELSE doc[d] # flight[d].doc]
            /\ copied' = [copied EXCEPT ![d] = @ /\ doc[d] # flight[d].doc]
            /\ again' = [again EXCEPT ![d] = FALSE]
       ELSE UNCHANGED <<base, dirty, copied, again>>
    /\ UNCHANGED <<doc, server, tags, cursor, clock, ops, horizon, truth, newer, isNew>>

(* What is left of a document whose record is gone: Replica.bury *)
Buried(a) == [Empty EXCEPT !.del = IF Alive(a) THEN a.f["content"] ELSE a.del]

(* Replica.merge. `tag` = 0 says that the record is gone. *)
Absorb(d, new, tag) ==
    LET merged == Join(doc[d], new)
    IN  IF tag # 0
        THEN /\ doc' = [doc EXCEPT ![d] = merged]
             /\ base' = [base EXCEPT ![d] = tag]
             /\ dirty' = [dirty EXCEPT ![d] = merged # new]
             /\ copied' = [copied EXCEPT ![d] = @ /\ merged # new]
             /\ again' = [again EXCEPT ![d] = d \in newer /\ ~isNew /\ merged = new]
        ELSE (* Only old tombstones are removed. A clip that was copied since, *)
             (* or that is not old, was not meant: it stays and is sent again. *)
             /\ base' = [base EXCEPT ![d] = 0]
             /\ again' = [again EXCEPT ![d] = FALSE]
             /\ IF \/ copied[d]
                   \/ base[d] = 0 /\ dirty[d]
                   \/ Alive(doc[d]) /\ doc[d].f["content"] > horizon /\ Bug # "trust-gone"
                THEN /\ dirty' = [dirty EXCEPT ![d] = TRUE]
                     /\ UNCHANGED <<doc, copied>>
                ELSE (* The floor stays, so that a device that was away for long   *)
                     (* cannot bring back over a direct connection what was        *)
                     (* deleted. A device that had not heard of the delete knows   *)
                     (* only that it came after what it has.                       *)
                     /\ doc' = [doc EXCEPT ![d] = IF Bug = "forget-floor" THEN Empty ELSE Buried(doc[d])]
                     /\ dirty' = [dirty EXCEPT ![d] = FALSE]
                     /\ copied' = [copied EXCEPT ![d] = FALSE]

Conflict(d) ==
    /\ flight[d].state = "conflict"
    /\ flight' = [flight EXCEPT ![d] = NoFlight]
    /\ IF Counts(d)
       THEN Absorb(d, flight[d].doc, flight[d].tag)
       ELSE UNCHANGED <<doc, dirty, base, copied, again>>
    /\ UNCHANGED <<server, tags, cursor, clock, ops, horizon, truth, newer, isNew>>

(* The network or the app ends while a request is under way. Whether the  *)
(* server had already saved it is not known.                               *)
LoseAnswer(d) ==
    /\ flight[d].state # "idle"
    /\ flight' = [flight EXCEPT ![d] = NoFlight]
    /\ UNCHANGED <<doc, dirty, base, server, tags, cursor, copied, clock, ops, horizon, truth, suites>>

------------------------------------------------------------------------------
(* Fetching: CloudTransport, fetchedRecordZoneChanges. The document and the *)
(* cursor are stored in one transaction.                                    *)
Fetch(d) ==
    /\ cursor[d] < tags
    /\ cursor' = [cursor EXCEPT ![d] = tags]
    /\ Absorb(d, server.doc, server.tag)
    /\ flight' = [flight EXCEPT ![d].stale = flight[d].state # "idle"]
    /\ UNCHANGED <<server, tags, clock, ops, horizon, truth, newer, isNew>>

Newest(a) == Max(a.del, Max(a.f["content"], a.f["title"]))

(* Replica.receive: the server still has to learn it from somewhere if the *)
(* other device never comes back, so what is new is also marked as unsent. *)
(* An old delete of something that is not here has no record any more.     *)
Hand(d, e) ==
    LET joined == Join(doc[e], doc[d])
        isBuried == /\ base[e] = 0 /\ ~dirty[e]
                    /\ joined = [Empty EXCEPT !.del = joined.del] /\ joined.del <= horizon
    IN  /\ Nearby
        /\ d # e
        /\ joined # doc[e]
        /\ doc' = [doc EXCEPT ![e] = joined]
        /\ dirty' = [dirty EXCEPT ![e] = ~isBuried]
        /\ copied' = [copied EXCEPT ![e] =
                        Alive(joined) /\ (@ \/ joined.f["content"] # doc[e].f["content"])]
        /\ again' = [again EXCEPT ![e] = FALSE]
        /\ UNCHANGED <<base, flight, server, tags, cursor, clock, ops, horizon, truth, newer, isNew>>

(* Time goes by. *)
Age ==
    /\ Pruning
    /\ horizon < clock
    /\ horizon' = horizon + 1
    /\ UNCHANGED <<doc, dirty, base, flight, server, tags, cursor, copied, clock, ops, truth, suites>>

(* A tombstone that is old enough is removed: CloudLink.prune. The server   *)
(* deletes by name and not by version, so it may remove a newer version    *)
(* that device d does not know. That version is not old: d fetches before  *)
(* it prunes.                                                              *)
Prune(d) ==
    /\ Pruning
    /\ server.tag # 0
    /\ base[d] # 0
    /\ ~Alive(doc[d])
    /\ doc[d].del > 0
    /\ Newest(doc[d]) <= horizon
    /\ ~dirty[d]
    /\ base[d] = server.tag \/ Newest(server.doc) > horizon
    /\ flight[d].state = "idle"
    /\ tags' = tags + 1
    /\ server' = [doc |-> Empty, tag |-> 0]
    /\ UNCHANGED <<doc, dirty, base, flight, cursor, copied, clock, ops, horizon, truth, suites>>

(* Replica.adopt: what this device knows of the cloud is sealed in the old *)
(* way, or somebody else has done it already. It finds out.                *)
Update(d) ==
    /\ Suites
    /\ d \notin newer
    /\ newer' = newer \cup {d}
    /\ again' = [again EXCEPT ![d] = base[d] # 0 /\ ~dirty[d]]
    /\ UNCHANGED <<doc, dirty, base, flight, server, tags, cursor, copied, clock, ops, horizon, truth, isNew>>

------------------------------------------------------------------------------
System(d) == Send(d) \/ ServerAccepts(d) \/ ServerRefuses(d) \/ Saved(d) \/ Conflict(d) \/ Fetch(d)

Next ==
    \/ \E d \in Devices : \/ Copy(d) \/ Rename(d) \/ Delete(d)
                          \/ System(d) \/ LoseAnswer(d) \/ Prune(d) \/ Update(d)
    \/ \E d, e \in Devices : Hand(d, e)
    \/ Age

Spec == Init /\ [][Next]_vars

(* Answers are lost now and then, not always. *)
FairSpec ==
    /\ Spec
    /\ \A d \in Devices :
        /\ WF_vars(Send(d))
        /\ SF_vars(ServerAccepts(d))
        /\ WF_vars(ServerRefuses(d))
        /\ SF_vars(Saved(d))
        /\ SF_vars(Conflict(d))
        /\ SF_vars(Fetch(d))

------------------------------------------------------------------------------
(* What must always hold *)

Docs == {doc[d] : d \in Devices} \cup {server.doc}

TypeOK ==
    /\ \A d \in Devices : doc[d].del \in 0..MaxOps /\ base[d] \in 0..tags /\ cursor[d] \in 0..tags
    /\ server.tag \in 0..tags

(* A stored document never holds a value at or below its floor. *)
Canonical == \A a \in Docs : \A x \in Fields : a.f[x] = 0 \/ a.f[x] > a.del

RECURSIVE JoinAll(_)
JoinAll(S) == IF S = {} THEN Empty ELSE LET a == CHOOSE a \in S : TRUE IN Join(a, JoinAll(S \ {a}))

(* Nothing that was written is lost and nothing is invented: what all      *)
(* devices and the server have together is what people did.                *)
NothingLost == ~Pruning => JoinAll(Docs) = truth

(* A device that has nothing to send can be lost without losing anything:  *)
(* the server has all that it knows.                                       *)
CleanMeansSaved ==
    \A d \in Devices : (~Pruning /\ ~dirty[d]) => Leq(doc[d], server.doc)

Quiet ==
    /\ \A d \in Devices : ~dirty[d] /\ ~again[d] /\ flight[d].state = "idle" /\ cursor[d] = tags

(* When all is sent and fetched, all devices show the same.                *)
Shown(a) == IF Alive(a) THEN a ELSE Empty
Agreement == Quiet => \A d, e \in Devices : Shown(doc[d]) = Shown(doc[e])

(* A clip that is not old does not disappear with a tombstone.              *)
RecentStays ==
    (Quiet /\ Alive(truth) /\ truth.f["content"] > horizon) => \A d \in Devices : Alive(doc[d])

(* A deleted clip does not come back by itself: when all is quiet, it is   *)
(* there only if somebody copied it after the delete.                      *)
NoResurrection == (Quiet /\ ~Alive(truth)) => \A d \in Devices : ~Alive(doc[d])

(* And a clip that nobody deleted is there. *)
AllThere == (Quiet /\ ~Pruning /\ Alive(truth)) => \A d \in Devices : Alive(doc[d])

(* When all devices have the newer Deck, nothing is left in the old way.    *)
AllSealedAgain == (Quiet /\ newer = Devices /\ server.tag # 0) => isNew

------------------------------------------------------------------------------
(* What must happen in the end *)

Settles == <>[](Quiet /\ \A d, e \in Devices : Shown(doc[d]) = Shown(doc[e]))

(* Documents only grow, except when a record was pruned. *)
Grows == [][\A d \in Devices : Pruning \/ Leq(doc[d], doc'[d])]_vars

Symmetry == Permutations(Devices)

(* A bound for the model checker: without it a record can be pruned and    *)
(* saved again for ever.                                                   *)
FewVersions == tags <= 7
==============================================================================
