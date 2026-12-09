-------------------------------- MODULE Blobs --------------------------------
(***************************************************************************)
(* The large data of one clip. It is in records of its own, beside the     *)
(* document that Replica.tla describes, and the two are never saved        *)
(* together. Every copy of a clip has its own data, named by the stamp of  *)
(* the copy, so a device that clears away an old copy cannot hit a new one.*)
(*                                                                         *)
(* The data of a copy is a row of parts, each in a record of its own. A    *)
(* device sends one part after the other and counts in the task how many   *)
(* of them iCloud has. A reader puts a copy together part by part in a     *)
(* file of its own, and goes on with it the next time.                     *)
(*                                                                         *)
(* How documents travel is left out: a device and the server meet in one   *)
(* step. Every action names the Swift code that takes the same step.       *)
(***************************************************************************)
EXTENDS Integers, Sequences, FiniteSets, TLC

CONSTANTS
    Devices,        \* for example {d1, d2}
    MaxOps,         \* how many times people change the clip
    Parts,          \* how many parts the data of a copy has
    MaxLosses,      \* how often iCloud loses all data
    Readers,        \* the devices that put copies together, Devices or {}
    Bug             \* "none", or the name of a mistake that must be found

VARIABLES
    doc,            \* doc[d]: what device d knows of the clip
    server,         \* what the server knows of it
    owner,          \* owner[s]: the device that made the stamp s
    tasks,          \* tasks[d]: what device d still has to do, stored with the document
    done,           \* done[d][s]: how many parts of copy s the upload task of d counts as saved
    round,          \* round[d]: how often device d began all its uploads anew
    sending,        \* sending[d]: the part on its way, or NoPart
    store,          \* the parts on the server, by name and number
    stale,          \* devices that have not noticed yet that iCloud lost its data
    losses,
    partial,        \* partial[d][k]: the copies that the parts in the file k of device d came from
    clock

vars == <<doc, server, owner, tasks, done, round, sending, store, stale, losses, partial, clock>>

Stamps == 1..MaxOps
Numbers == 0..(Parts - 1)
None == [del |-> 0, copy |-> 0]
NoPart == [copy |-> 0, part |-> 0, round |-> 0, put |-> FALSE]
Max(a, b) == IF a >= b THEN a ELSE b

Join(a, b) ==
    LET floor == Max(a.del, b.del)
        copy == Max(a.copy, b.copy)
    IN  [del |-> floor, copy |-> IF copy > floor THEN copy ELSE 0]

Name(s) == IF Bug = "by-clip" THEN 1 ELSE s

(* All parts of a copy. *)
PartsOf(s) == {<<Name(s), i>> : i \in Numbers}

(* The file in which a reader puts copy s together. *)
Keys == 0..MaxOps
FileOf(s) == IF Bug = "partial-by-clip" THEN 0 ELSE s

Upload(s) == [act |-> "upload", copy |-> s]
Remove(s) == [act |-> "remove", copy |-> s]
(* An upload that ended. The device keeps it until the copy loses, and     *)
(* then deletes its parts, also when another device made the copy.         *)
Sent(s) == [act |-> "sent", copy |-> s]

(* An upload that has not ended is no longer needed when its data goes. *)
Clear(todo, s) == IF s = 0 THEN todo ELSE (todo \ {Upload(s), Sent(s)}) \cup {Remove(s)}

------------------------------------------------------------------------------
Init ==
    /\ doc = [d \in Devices |-> None]
    /\ server = None
    /\ owner = [s \in Stamps |-> CHOOSE d \in Devices : TRUE]
    /\ tasks = [d \in Devices |-> {}]
    /\ done = [d \in Devices |-> [s \in Stamps |-> 0]]
    /\ round = [d \in Devices |-> 0]
    /\ sending = [d \in Devices |-> NoPart]
    /\ store = {}
    /\ stale = {}
    /\ losses = 0
    /\ partial = [d \in Devices |-> [k \in Keys |-> <<>>]]
    /\ clock = 0

(* Replica.edit *)
Copy(d) ==
    /\ clock < MaxOps
    /\ clock' = clock + 1
    /\ owner' = [owner EXCEPT ![clock + 1] = d]
    /\ doc' = [doc EXCEPT ![d].copy = clock + 1]
    /\ tasks' = [tasks EXCEPT ![d] = Clear(@, doc[d].copy) \cup {Upload(clock + 1)}]
    /\ UNCHANGED <<server, done, round, sending, store, stale, losses, partial>>

Delete(d) ==
    /\ clock < MaxOps
    /\ doc[d].copy # 0
    /\ clock' = clock + 1
    /\ doc' = [doc EXCEPT ![d] = [del |-> clock + 1, copy |-> 0]]
    /\ tasks' = [tasks EXCEPT ![d] = Clear(@, doc[d].copy)]
    /\ UNCHANGED <<server, owner, done, round, sending, store, stale, losses, partial>>

(* Replica.merge: a copy that lost is cleared away by the device that made *)
(* it or sent it, and by the device whose own version takes its place on   *)
(* the server.                                                             *)
Meet(d) ==
    LET both == Join(doc[d], server)
        mine == IF doc[d].copy # 0 /\ both.copy # doc[d].copy
                   /\ (owner[doc[d].copy] = d \/ (Sent(doc[d].copy) \in tasks[d] /\ Bug # "forget-sent"))
                   /\ Bug # "leave-mine"
                THEN doc[d].copy ELSE 0
        theirs == IF both.copy # server.copy THEN server.copy ELSE 0
    IN  /\ both # doc[d] \/ both # server
        /\ doc' = [doc EXCEPT ![d] = both]
        /\ server' = both
        /\ tasks' = [tasks EXCEPT ![d] = Clear(Clear(@, mine), theirs)]
        /\ UNCHANGED <<owner, done, round, sending, store, stale, losses, partial, clock>>

(* CloudLink.moveBlobs: the next part of an upload *)
Begin(d) ==
    /\ sending[d] = NoPart
    /\ \E s \in Stamps :
        /\ Upload(s) \in tasks[d]
        /\ done[d][s] < Parts
        /\ sending' = [sending EXCEPT ![d] = [copy |-> s, part |-> done[d][s], round |-> round[d], put |-> FALSE]]
    /\ UNCHANGED <<doc, server, owner, tasks, done, round, store, stale, losses, partial, clock>>

(* CloudBlobs.upload: iCloud has the part. *)
Put(d) ==
    /\ sending[d] # NoPart
    /\ ~sending[d].put
    /\ store' = store \cup {<<Name(sending[d].copy), sending[d].part>>}
    /\ sending' = [sending EXCEPT ![d].put = TRUE]
    /\ UNCHANGED <<doc, server, owner, tasks, done, round, stale, losses, partial, clock>>

(* Replica.saved: counts the part, unless the task was replaced or begun   *)
(* anew while the part was on its way.                                     *)
Record(d) ==
    LET s == sending[d].copy
        i == sending[d].part
    IN  /\ sending[d] # NoPart
        /\ sending[d].put
        /\ sending' = [sending EXCEPT ![d] = NoPart]
        /\ done' = IF Upload(s) \in tasks[d] /\ done[d][s] = i /\ round[d] = sending[d].round
                   THEN [done EXCEPT ![d][s] = i + 1] ELSE done
        /\ UNCHANGED <<doc, server, owner, tasks, round, store, stale, losses, partial, clock>>

(* The app ends, or the answer is lost. The part may be there. *)
Fail(d) ==
    /\ sending[d] # NoPart
    /\ sending' = [sending EXCEPT ![d] = NoPart]
    /\ store' \in {store, store \cup {<<Name(sending[d].copy), sending[d].part>>}}
    /\ UNCHANGED <<doc, server, owner, tasks, done, round, stale, losses, partial, clock>>

(* Replica.finish: the clip may have changed while the data was under way. *)
End(d) ==
    /\ sending[d] = NoPart
    /\ \E s \in Stamps :
        /\ Upload(s) \in tasks[d]
        /\ done[d][s] = Parts
        /\ tasks' = [tasks EXCEPT ![d] =
                        LET left == @ \ {Upload(s)}
                        IN  left \cup IF doc[d].copy = s THEN {Sent(s)} ELSE {Remove(s)}]
    /\ UNCHANGED <<doc, server, owner, done, round, sending, store, stale, losses, partial, clock>>

(* CloudBlobs.delete: every part of the copy, also those that were saved  *)
(* and never counted.                                                      *)
Clean(d) ==
    /\ sending[d] = NoPart
    /\ \E s \in Stamps :
        /\ Remove(s) \in tasks[d]
        /\ tasks' = [tasks EXCEPT ![d] = @ \ {Remove(s)}]
        /\ store' = store \ IF Bug = "remove-done"
                            THEN {<<Name(s), i>> : i \in 0..(done[d][s] - 1)}
                            ELSE PartsOf(s)
    /\ UNCHANGED <<doc, server, owner, done, round, sending, stale, losses, partial, clock>>

(* The zone is deleted, or every device moves to a new key. *)
Lose ==
    /\ losses < MaxLosses
    /\ losses' = losses + 1
    /\ store' = {}
    /\ stale' = Devices
    /\ UNCHANGED <<doc, server, owner, tasks, done, round, sending, partial, clock>>

(* Replica.queueAllBlobs: the upload of the copy that is there begins anew. *)
(* The parts of every other copy are deleted, since one of them may still   *)
(* be on its way.                                                           *)
Notice(d) ==
    LET current == doc[d].copy
        others == {Remove(t.copy) : t \in {t \in tasks[d] : t.copy # current}}
    IN  /\ d \in stale
        /\ stale' = stale \ {d}
        /\ tasks' = [tasks EXCEPT ![d] = others \cup IF current = 0 THEN {} ELSE {Upload(current)}]
        /\ done' = IF Bug = "keep-done" THEN done ELSE [done EXCEPT ![d] = [s \in Stamps |-> 0]]
        /\ round' = [round EXCEPT ![d] = @ + 1]
        /\ UNCHANGED <<doc, server, owner, sending, store, losses, partial, clock>>

(* CloudBlobs.download: the next part of the copy that the device knows,  *)
(* added to the file of that copy when iCloud has it.                     *)
Read(d) ==
    LET s == doc[d].copy
        k == FileOf(s)
    IN  /\ d \in Readers
        /\ s # 0
        /\ Len(partial[d][k]) < Parts
        /\ <<Name(s), Len(partial[d][k])>> \in store
        /\ partial' = [partial EXCEPT ![d][k] = Append(@, s)]
        /\ UNCHANGED <<doc, server, owner, tasks, done, round, sending, store, stale, losses, clock>>

Next ==
    \/ Lose
    \/ \E d \in Devices :
        \/ Copy(d) \/ Delete(d) \/ Meet(d) \/ Begin(d) \/ Put(d) \/ Record(d) \/ Fail(d)
        \/ End(d) \/ Clean(d) \/ Notice(d) \/ Read(d)

Spec == Init /\ [][Next]_vars

------------------------------------------------------------------------------
Quiet ==
    /\ stale = {}
    /\ \A d \in Devices :
        /\ doc[d] = server
        /\ sending[d] = NoPart
        /\ \A t \in tasks[d] : t.act = "sent"

(* When all is done, the data of the clip is there, and nothing else is.   *)
Exact == Quiet => store = IF server.copy = 0 THEN {} ELSE PartsOf(server.copy)

(* A file that is complete has every part of one copy and of no other.    *)
Whole == \A d \in Devices, k \in Keys :
            Len(partial[d][k]) = Parts =>
                \A i \in 1..Parts : partial[d][k][i] = partial[d][k][1]

Symmetry == Permutations(Devices)
==============================================================================
