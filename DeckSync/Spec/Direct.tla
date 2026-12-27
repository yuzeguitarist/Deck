------------------------------- MODULE Direct --------------------------------
(***************************************************************************)
(* Catching up over a direct connection. Every device numbers its changes. *)
(* A device stores how far it has read the changes of another one, in the  *)
(* same transaction as the documents, and the next connection goes on from *)
(* there. What is in a document does not matter here: it is a set of       *)
(* stamps that only grows. Replica.tla has the real algebra.               *)
(*                                                                         *)
(* The list of changes is not a log: a document that changes again leaves  *)
(* its old place and gets a new one at the end. A file can be replaced by  *)
(* an older copy of itself, or by a new one. Every action names the Swift  *)
(* code that takes the same step.                                          *)
(***************************************************************************)
EXTENDS Integers, Sequences, FiniteSets, TLC

CONSTANTS
    Devices,
    Keys,
    MaxOps,         \* how many times people change a document
    MaxRestores,    \* how many times a file is replaced by a copy
    Bug             \* "none", or the name of a mistake that must be found

VARIABLES
    file,           \* file[d]: the database of device d
    copy,           \* copy[d]: an older copy of it, at first an empty one
    isFresh,        \* isFresh[d]: the app has not changed anything since it started
    line,           \* pairs of devices that are connected
    sent,           \* sent[d][e]: what d has sent to e over this connection
    heard,          \* heard[d][e]: changes of d that e told it about over this connection
    wire,           \* wire[d][e]: messages from d to e
    ops, restores, runs

vars == <<file, copy, isFresh, line, sent, heard, wire, ops, restores, runs>>

Nowhere == [run |-> 0, last |-> 0, upTo |-> 0]

(* doc[k]: the stamps of document k. at[k]: the number of its last change. *)
(* runs: when which run of the app began to write. seen[e]: how far the    *)
(* changes of device e are here.                                           *)
NewFile == [doc |-> [k \in Keys |-> {}], at |-> [k \in Keys |-> 0], last |-> 0,
            runs |-> <<>>, seen |-> [e \in Devices |-> Nowhere]]

Nothing == [done |-> 0, gap |-> 0, live |-> 0]

Min(a, b) == IF a <= b THEN a ELSE b

Init ==
    /\ file = [d \in Devices |-> NewFile]
    /\ copy = [d \in Devices |-> NewFile]
    /\ isFresh = [d \in Devices |-> TRUE]
    /\ line = {}
    /\ sent = [d \in Devices |-> [e \in Devices |-> Nothing]]
    /\ heard = [d \in Devices |-> [e \in Devices |-> {}]]
    /\ wire = [d \in Devices |-> [e \in Devices |-> <<>>]]
    /\ ops = 0
    /\ restores = 0
    /\ runs = 0

------------------------------------------------------------------------------
(* Replica.nextSequence: the first change of a run is marked. *)
Changed(d, k, stamps) ==
    LET f == file[d]
        marked == IF isFresh[d] THEN Append(f.runs, [id |-> runs + 1, start |-> f.last]) ELSE f.runs
    IN  [f EXCEPT !.doc[k] = stamps, !.at[k] = f.last + 1, !.last = f.last + 1, !.runs = marked]

Mark(d) ==
    /\ isFresh' = [isFresh EXCEPT ![d] = FALSE]
    /\ runs' = IF isFresh[d] THEN runs + 1 ELSE runs

(* Replica.place: says in which state of the file something was true. *)
Place(d, upTo) ==
    LET f == file[d]
    IN  IF f.last = 0 THEN Nowhere ELSE [run |-> f.runs[Len(f.runs)].id, last |-> f.last, upTo |-> upTo]

(* Replica.resume: a place counts when the file has come from the state    *)
(* that it was given out in. It is not enough that the file was at this    *)
(* number: an older copy may have put another change there. And it is not  *)
(* enough that the place is older than the copy: a document may have left  *)
(* its old place in between, and is there again in the copy.               *)
Resume(d, place) ==
    LET f == file[d]
        mine == {i \in 1..Len(f.runs) : f.runs[i].id = place.run}
        end(i) == IF i < Len(f.runs) THEN f.runs[i + 1].start ELSE f.last
    IN  CASE place = Nowhere -> 0
          [] Bug = "count-only" -> Min(place.upTo, f.last)
          [] Bug = "compare-place" -> IF \E i \in mine : place.upTo <= end(i) THEN place.upTo ELSE 0
          [] OTHER -> IF \E i \in mine : place.last <= end(i) THEN place.upTo ELSE 0

------------------------------------------------------------------------------
Write(d, k) ==
    /\ ops < MaxOps
    /\ ops' = ops + 1
    /\ file' = [file EXCEPT ![d] = Changed(d, k, @.doc[k] \cup {ops + 1})]
    /\ Mark(d)
    /\ UNCHANGED <<copy, line, sent, heard, wire, restores>>

(* Both say how far they have read. The newest changes go first: everything *)
(* from `gap` on is sent before what is between `done` and `gap`.           *)
Connect(d, e) ==
    /\ {d, e} \notin line
    /\ line' = line \cup {{d, e}}
    /\ \E a \in Resume(d, file[e].seen[d])..file[d].last, b \in Resume(e, file[d].seen[e])..file[e].last :
        sent' = [sent EXCEPT ![d][e] = [done |-> Resume(d, file[e].seen[d]), gap |-> a, live |-> a],
                             ![e][d] = [done |-> Resume(e, file[d].seen[e]), gap |-> b, live |-> b]]
    /\ UNCHANGED <<file, copy, isFresh, heard, wire, ops, restores, runs>>

Cut(pairs) ==
    LET ends(d, e) == {d, e} \in pairs
    IN  /\ line' = line \ pairs
        /\ sent' = [d \in Devices |-> [e \in Devices |-> IF ends(d, e) THEN Nothing ELSE sent[d][e]]]
        /\ heard' = [d \in Devices |-> [e \in Devices |-> IF ends(d, e) THEN {} ELSE heard[d][e]]]
        /\ wire' = [d \in Devices |-> [e \in Devices |-> IF ends(d, e) THEN <<>> ELSE wire[d][e]]]

Disconnect(d, e) ==
    /\ {d, e} \in line
    /\ Cut({{d, e}})
    /\ UNCHANGED <<file, copy, isFresh, ops, restores, runs>>

(* News.next. What e told d about is not sent back, but counts as sent. A  *)
(* place goes along when everything before it was sent.                    *)
Next1(d, after, through) ==
    {k \in Keys : /\ file[d].at[k] > after
                  /\ file[d].at[k] <= through
                  /\ \A l \in Keys : file[d].at[l] > after => file[d].at[k] <= file[d].at[l]}

Message(d, e, k, place) ==
    [docs |-> IF file[d].at[k] \in heard[d][e] THEN {} ELSE {[key |-> k, stamps |-> file[d].doc[k]]}, place |-> place]

Send(d, e) ==
    /\ {d, e} \in line
    /\ d # e
    /\ wire[d][e] = <<>>
    /\ LET s == sent[d][e]
           isWhole == s.done = s.gap
       IN \/ \E k \in Next1(d, s.live, file[d].last) :
              LET n == file[d].at[k]
              IN  /\ wire' = [wire EXCEPT ![d][e] = <<Message(d, e, k, IF isWhole \/ Bug = "live-place" THEN Place(d, n) ELSE Nowhere)>>]
                  /\ sent' = [sent EXCEPT ![d][e] = IF isWhole THEN [done |-> n, gap |-> n, live |-> n] ELSE [s EXCEPT !.live = n]]
          \/ /\ ~isWhole
             /\ \E k \in Next1(d, s.done, s.gap) :
                  LET n == file[d].at[k]
                  IN  /\ wire' = [wire EXCEPT ![d][e] = <<Message(d, e, k, Place(d, n))>>]
                      /\ sent' = [sent EXCEPT ![d][e].done = n]
          \/ /\ ~isWhole
             /\ Next1(d, s.done, s.gap) = {}
             /\ wire' = [wire EXCEPT ![d][e] = <<[docs |-> {}, place |-> Place(d, s.live)]>>]
             /\ sent' = [sent EXCEPT ![d][e] = [done |-> s.live, gap |-> s.live, live |-> s.live]]
    /\ UNCHANGED <<file, copy, isFresh, line, heard, ops, restores, runs>>

(* Exchange.askForConfirmation: e goes to the background, and d has it say *)
(* that it has everything. With a gap the place would promise too much.    *)
Confirm(d, e) ==
    /\ {d, e} \in line
    /\ d # e
    /\ wire[d][e] = <<>>
    /\ LET s == sent[d][e]
       IN  /\ s.live = file[d].last
           /\ s.done = s.gap \/ Bug = "confirm-gap"
           /\ file[e].seen[d] # Place(d, s.live)
           /\ wire' = [wire EXCEPT ![d][e] = <<[docs |-> {}, place |-> Place(d, s.live)]>>]
    /\ UNCHANGED <<file, copy, isFresh, line, sent, heard, ops, restores, runs>>

(* Replica.receive: documents and place in one transaction. *)
Receive(d, e) ==
    /\ wire[d][e] # <<>>
    /\ LET m == Head(wire[d][e])
           place == IF m.place = Nowhere THEN file[e].seen[d] ELSE m.place
           new == {x \in m.docs : ~(x.stamps \subseteq file[e].doc[x.key])}
       IN  IF new = {}
           THEN /\ file' = [file EXCEPT ![e].seen[d] = place]
                /\ UNCHANGED <<isFresh, runs, heard>>
           ELSE LET x == CHOOSE x \in new : TRUE
                    joined == file[e].doc[x.key] \cup x.stamps
                IN  /\ file' = [file EXCEPT ![e] = [Changed(e, x.key, joined) EXCEPT !.seen[d] = place]]
                    /\ Mark(e)
                    /\ heard' = IF joined = x.stamps \/ Bug = "never-back"
                                THEN [heard EXCEPT ![e][d] = @ \cup {file[e].last + 1}] ELSE heard
    /\ wire' = [wire EXCEPT ![d][e] = Tail(@)]
    /\ UNCHANGED <<copy, line, sent, ops, restores>>

(* The mistake of storing the place first: the app ends before the rest. *)
ReceiveHalf(d, e) ==
    /\ Bug = "place-first"
    /\ wire[d][e] # <<>>
    /\ Head(wire[d][e]).place # Nowhere
    /\ file' = [file EXCEPT ![e].seen[d] = Head(wire[d][e]).place]
    /\ Cut({p \in line : e \in p})
    /\ isFresh' = [isFresh EXCEPT ![e] = TRUE]
    /\ UNCHANGED <<copy, ops, restores, runs>>

Backup(d) ==
    /\ restores < MaxRestores
    /\ copy[d] # file[d]
    /\ copy' = [copy EXCEPT ![d] = file[d]]
    /\ UNCHANGED <<file, isFresh, line, sent, heard, wire, ops, restores, runs>>

Restore(d) ==
    /\ restores < MaxRestores
    /\ restores' = restores + 1
    /\ file' = [file EXCEPT ![d] = copy[d]]
    /\ isFresh' = [isFresh EXCEPT ![d] = TRUE]
    /\ Cut({p \in line : d \in p})
    /\ UNCHANGED <<copy, ops, runs>>

Next ==
    \/ \E d \in Devices : \/ Backup(d) \/ Restore(d)
                          \/ \E k \in Keys : Write(d, k)
    \/ \E d, e \in Devices : d # e /\ (Connect(d, e) \/ Disconnect(d, e) \/ Send(d, e) \/ Confirm(d, e) \/ Receive(d, e) \/ ReceiveHalf(d, e))

Spec == Init /\ [][Next]_vars

(* Connections end now and then, not always before something was sent. *)
FairSpec ==
    /\ Spec
    /\ \A d, e \in Devices : d # e => SF_vars(Send(d, e)) /\ SF_vars(Receive(d, e)) /\ WF_vars(Connect(d, e))

------------------------------------------------------------------------------
(* A device has everything up to the place that the other one would go on  *)
(* from. This also says that nothing is missed by the next connection.     *)
SeenMeansHas ==
    \A d, e \in Devices : d # e =>
        \A k \in Keys : file[d].at[k] <= Resume(d, file[e].seen[d]) => file[d].doc[k] \subseteq file[e].doc[k]

(* When two connected devices have nothing more to send, they have the same. *)
IsDone(d, e) == wire[d][e] = <<>> /\ sent[d][e].done = file[d].last /\ sent[d][e].live = file[d].last
Agreement ==
    \A d, e \in Devices : ({d, e} \in line /\ d # e /\ IsDone(d, e) /\ IsDone(e, d)) => file[d].doc = file[e].doc

(* All devices have the same in the end, and what one told another does    *)
(* not go round in circles.                                                *)
Settles ==
    /\ <>[](\A d, e \in Devices : file[d].doc = file[e].doc)
    /\ <>[][UNCHANGED file]_vars

Symmetry == Permutations(Devices) \cup Permutations(Keys)

(* A bound for the model checker: devices meet one after another. *)
OneLine == Cardinality(line) <= 1
==============================================================================
