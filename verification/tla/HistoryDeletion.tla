-------------------------- MODULE HistoryDeletion --------------------------
EXTENDS Naturals, Sequences, FiniteSets

\* Three identities, two versions of each. A version stands for the row ID and
\* all its stored bytes. Recopy can replace either version at any time.
\* Two queued commands cover undo arriving before deletion finishes and a
\* stale command surviving a panel close. Time in an animation is stuttering.
CONSTANT Bug
Keys == {1, 2, 3}
Rows == Keys \X {0, 1}
Limit == 2
Identities(s) == {r[1] : r \in s}
Distinct(s) == Cardinality(s) = Cardinality(Identities(s))

VARIABLES live, history, queue, correct
vars == <<live, history, queue, correct>>

RECURSIVE Bytes(_)
Bytes(h) == IF h = <<>> THEN 0 ELSE Cardinality(Head(h)) + Bytes(Tail(h))
RECURSIVE Trim(_)
Trim(h) == IF Bytes(h) <= Limit THEN h ELSE Trim(Tail(h))

\* Independent specification: choose a suffix that fits and cannot be extended.
Maximal(h, kept) ==
    /\ Bytes(kept) <= Limit
    /\ \E i \in 1..Len(h) :
          /\ kept = SubSeq(h, i, Len(h))
          /\ \A j \in 1..(i-1) : Bytes(SubSeq(h, j, Len(h))) > Limit

Init ==
    /\ live \in {s \in SUBSET Rows : Distinct(s)}
    /\ history = <<>>
    /\ queue = <<>>
    /\ correct = TRUE

Copy(r) ==
    /\ live' = {r} \cup {x \in live : x[1] # r[1]}
    /\ UNCHANGED <<history, queue, correct>>

\* An empty selection means Command-Z. Typing in text fields never enters this queue.
Issue(s) ==
    /\ Len(queue) < 2
    /\ s # {} \/ history # <<>> \/ queue # <<>>
    /\ queue' = Append(queue, [rows |-> s, current |-> TRUE])
    /\ UNCHANGED <<live, history, correct>>

Close ==
    /\ queue' = [i \in DOMAIN queue |-> [queue[i] EXCEPT !.current = FALSE]]
    /\ history' = <<>>
    /\ UNCHANGED <<live, correct>>

Clear ==
    /\ live' = {}
    /\ history' = <<>>
    /\ queue' = <<>>
    /\ UNCHANGED correct

Delete(edit, permanent) ==
    LET target == edit.rows
        h == Append(history, target)
    IN  /\ target # {}
        /\ target \subseteq live
        /\ permanent \/ Cardinality(target) <= Limit
        /\ edit.current \/ ~permanent
        /\ live' = live \ target
        /\ history' = IF permanent THEN <<>>
                       ELSE IF edit.current \/ Bug = "stale" THEN Trim(h)
                       ELSE history
        /\ correct' = IF permanent THEN history' = <<>>
                      ELSE IF edit.current THEN Maximal(h, history')
                      ELSE history' = history

Restore(edit) ==
    /\ edit.rows = {}
    /\ edit.current
    /\ history # <<>>
    /\ LET batch == history[Len(history)]
           free == {r \in batch : r[1] \notin Identities(live)}
       IN  /\ live' = IF Bug = "replace"
                      THEN batch \cup {r \in live : r[1] \notin Identities(batch)}
                      ELSE live \cup free
           /\ history' = SubSeq(history, 1, Len(history)-1)
           /\ correct' = (/\ live \subseteq live'
                          /\ live' \ live \subseteq batch
                          /\ Identities(live') = Identities(live) \cup Identities(batch)
                          /\ Append(history', batch) = history)

\* Cancel, stale selection, denied confirmation or a transaction failure.
Reject(edit) ==
    /\ live' = live
    /\ history' = IF Bug = "consume" /\ edit.rows = {} /\ history # <<>>
                  THEN SubSeq(history, 1, Len(history)-1) ELSE history
    /\ correct' = (history' = history)

Finish ==
    /\ queue # <<>>
    /\ queue' = Tail(queue)
    /\ LET edit == Head(queue)
       IN Reject(edit) \/ Restore(edit) \/ (\E p \in BOOLEAN : Delete(edit, p))

\* Expiry waits its turn, then revokes any gesture that could bring back that row.
Expire(r) ==
    /\ queue = <<>>
    /\ UNCHANGED queue
    /\ live' = live \ {r}
    /\ history' = SelectSeq(history, LAMBDA s : r \notin s)
    /\ correct' = \A i \in DOMAIN history' : r \notin history'[i]

Next == Close \/ Clear \/ Finish \/ (\E s \in SUBSET live : Issue(s))
        \/ (\E r \in Rows : Copy(r) \/ Expire(r))
Spec == Init /\ [][Next]_vars
Invariant == correct /\ Distinct(live) /\ Bytes(history) <= Limit
=============================================================================
