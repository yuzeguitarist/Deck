-------------------------------- MODULE Blobs --------------------------------
(***************************************************************************)
(* The large data of one clip. It is in a record of its own, beside the    *)
(* document that Replica.tla describes, and the two are never saved        *)
(* together. Every copy of a clip has its own data, named by the stamp of  *)
(* the copy, so a device that clears away an old copy cannot hit a new one.*)
(*                                                                         *)
(* How documents travel is left out: a device and the server meet in one   *)
(* step. Every action names the Swift code that takes the same step.       *)
(***************************************************************************)
EXTENDS Integers, FiniteSets, TLC

CONSTANTS
    Devices,        \* for example {d1, d2}
    MaxOps,         \* how many times people change the clip
    Bug             \* "none", or the name of a mistake that must be found

VARIABLES
    doc,            \* doc[d]: what device d knows of the clip
    server,         \* what the server knows of it
    owner,          \* owner[s]: the device that made the stamp s
    tasks,          \* tasks[d]: what device d still has to do, stored with the document
    sending,        \* sending[d]: the stamp whose data is on its way, 0 = none
    store,          \* the data on the server, by name
    clock

vars == <<doc, server, owner, tasks, sending, store, clock>>

Stamps == 1..MaxOps
None == [del |-> 0, copy |-> 0]
Max(a, b) == IF a >= b THEN a ELSE b

Join(a, b) ==
    LET floor == Max(a.del, b.del)
        copy == Max(a.copy, b.copy)
    IN  [del |-> floor, copy |-> IF copy > floor THEN copy ELSE 0]

Name(s) == IF Bug = "by-clip" THEN 1 ELSE s

Upload(s) == [act |-> "upload", copy |-> s]
Remove(s) == [act |-> "remove", copy |-> s]

(* An upload that has not begun is no longer needed when its data goes. *)
Clear(todo, s) == IF s = 0 THEN todo ELSE (todo \ {Upload(s)}) \cup {Remove(s)}

------------------------------------------------------------------------------
Init ==
    /\ doc = [d \in Devices |-> None]
    /\ server = None
    /\ owner = [s \in Stamps |-> CHOOSE d \in Devices : TRUE]
    /\ tasks = [d \in Devices |-> {}]
    /\ sending = [d \in Devices |-> 0]
    /\ store = {}
    /\ clock = 0

(* Replica.edit *)
Copy(d) ==
    /\ clock < MaxOps
    /\ clock' = clock + 1
    /\ owner' = [owner EXCEPT ![clock + 1] = d]
    /\ doc' = [doc EXCEPT ![d].copy = clock + 1]
    /\ tasks' = [tasks EXCEPT ![d] = Clear(@, doc[d].copy) \cup {Upload(clock + 1)}]
    /\ UNCHANGED <<server, sending, store>>

Delete(d) ==
    /\ clock < MaxOps
    /\ doc[d].copy # 0
    /\ clock' = clock + 1
    /\ doc' = [doc EXCEPT ![d] = [del |-> clock + 1, copy |-> 0]]
    /\ tasks' = [tasks EXCEPT ![d] = Clear(@, doc[d].copy)]
    /\ UNCHANGED <<server, owner, sending, store>>

(* Replica.merge: a copy that lost is cleared away by the device that made *)
(* it, and by the device whose own version takes its place on the server.  *)
Meet(d) ==
    LET both == Join(doc[d], server)
        mine == IF doc[d].copy # 0 /\ both.copy # doc[d].copy
                   /\ owner[doc[d].copy] = d /\ Bug # "leave-mine"
                THEN doc[d].copy ELSE 0
        theirs == IF both.copy # server.copy THEN server.copy ELSE 0
    IN  /\ both # doc[d] \/ both # server
        /\ doc' = [doc EXCEPT ![d] = both]
        /\ server' = both
        /\ tasks' = [tasks EXCEPT ![d] = Clear(Clear(@, mine), theirs)]
        /\ UNCHANGED <<owner, sending, store, clock>>

(* CloudLink.moveBlobs: one after another *)
Begin(d) ==
    /\ sending[d] = 0
    /\ \E s \in Stamps : Upload(s) \in tasks[d] /\ sending' = [sending EXCEPT ![d] = s]
    /\ UNCHANGED <<doc, server, owner, tasks, store, clock>>

(* Replica.finishBlob: the clip may have changed while the data was under way. *)
End(d) ==
    /\ sending[d] # 0
    /\ sending' = [sending EXCEPT ![d] = 0]
    /\ store' = store \cup {Name(sending[d])}
    /\ tasks' = [tasks EXCEPT ![d] =
                    LET left == @ \ {Upload(sending[d])}
                    IN  IF doc[d].copy = sending[d] THEN left ELSE left \cup {Remove(sending[d])}]
    /\ UNCHANGED <<doc, server, owner, clock>>

(* The app ends, or the answer is lost. The data may be there. *)
Fail(d) ==
    /\ sending[d] # 0
    /\ sending' = [sending EXCEPT ![d] = 0]
    /\ store' \in {store, store \cup {Name(sending[d])}}
    /\ UNCHANGED <<doc, server, owner, tasks, clock>>

Clean(d) ==
    /\ sending[d] = 0
    /\ \E s \in Stamps :
        /\ Remove(s) \in tasks[d]
        /\ tasks' = [tasks EXCEPT ![d] = @ \ {Remove(s)}]
        /\ store' = store \ {Name(s)}
    /\ UNCHANGED <<doc, server, owner, sending, clock>>

Next == \E d \in Devices : Copy(d) \/ Delete(d) \/ Meet(d) \/ Begin(d) \/ End(d) \/ Fail(d) \/ Clean(d)

Spec == Init /\ [][Next]_vars

------------------------------------------------------------------------------
Quiet == \A d \in Devices : doc[d] = server /\ tasks[d] = {} /\ sending[d] = 0

(* When all is done, the data of the clip is there, and nothing else is.   *)
Exact == Quiet => store = IF server.copy = 0 THEN {} ELSE {Name(server.copy)}

Symmetry == Permutations(Devices)
==============================================================================
