---------------------------- MODULE HistoryList ----------------------------
EXTENDS Naturals, Sequences, FiniteSets, TLC

\* The list of the panel is a stretch of the history in the database. The Important
\* clips stand in front, and each part is newest first. Pages are read at both ends
\* while clips are copied, marked, used and deleted. The database has a change first,
\* and the list hears of it later, so a page can be older or newer than what is shown.
CONSTANTS Bug, Clips, PageSize, MaxTime, MaxPending

None == [time |-> 0, important |-> FALSE]
ASSUME None.time = 0

VARIABLES
    stored,    \* What the database says of each clip. Time 0 is a clip that is not there.
    clock,
    shown,     \* The list: numbers of clips, as they are on the screen.
    places,    \* Where the list believes that its clips stand.
    before,    \* Whether the list says that there are clips beyond either end.
    after,
    pending,   \* Changes that are in the database and not yet in the list.
    reading    \* A page on its way: the snapshot it was read from, and whether the list changed since.
vars == <<stored, clock, shown, places, before, after, pending, reading>>

Front(p) == p.important /\ Bug # "one-order"
Above(p, q) == IF Front(p) # Front(q) THEN Front(p) ELSE p.time > q.time
Live(db) == {c \in Clips : db[c].time > 0}

\* The real order, which a wrong one is measured with.
Before(db, c, d) == IF db[c].important # db[d].important THEN db[c].important ELSE db[c].time > db[d].time

RECURSIVE Sort(_, _)
Sort(s, db) == IF s = {} THEN <<>>
               ELSE LET top == CHOOSE c \in s : \A d \in s \ {c} : Above(db[c], db[d])
                    IN <<top>> \o Sort(s \ {top}, db)
Range(s) == {s[i] : i \in DOMAIN s}
Take(s, n) == SubSeq(s, 1, IF Len(s) < n THEN Len(s) ELSE n)
Last(s, n) == SubSeq(s, IF Len(s) < n THEN 1 ELSE Len(s) - n + 1, Len(s))

\* The list opens with the newest clip, and with a page of what is before it.
Newest(db) == CHOOSE c \in Live(db) : \A d \in Live(db) : db[c].time >= db[d].time
Open(db) ==
    IF Live(db) = {} THEN [items |-> <<>>, before |-> FALSE, after |-> FALSE]
    ELSE LET start == Newest(db)
             older == Sort({c \in Live(db) : ~Above(db[c], db[start])}, db)
             newer == Sort({c \in Live(db) : Above(db[c], db[start])}, db)
         IN [items |-> Last(newer, PageSize) \o Take(older, PageSize),
             before |-> Len(newer) > PageSize, after |-> Len(older) > PageSize]

Init ==
    /\ stored \in {db \in [Clips -> [time : 0..Cardinality(Clips), important : BOOLEAN]] :
                     /\ \A c \in Clips : db[c].time \in {0, c}
                     /\ \A c \in Clips : db[c].time = 0 => ~db[c].important}
    /\ clock = Cardinality(Clips)
    /\ LET w == Open(stored) IN shown = w.items /\ before = w.before /\ after = w.after
    /\ places = stored
    /\ pending = <<>>
    /\ reading = <<>>

\* The database takes a change. The list hears of it afterwards, in this order.
Write(c, row) ==
    /\ Len(pending) < MaxPending
    /\ stored' = [stored EXCEPT ![c] = row]
    /\ pending' = Append(pending, [clip |-> c, row |-> row])
    /\ UNCHANGED <<shown, places, before, after, reading>>
Copy(c) == clock < MaxTime /\ clock' = clock + 1 /\ Write(c, [time |-> clock + 1, important |-> stored[c].important])
Mark(c) == stored[c].time > 0 /\ Write(c, [stored[c] EXCEPT !.important = ~@]) /\ UNCHANGED clock
Delete(c) == stored[c].time > 0 /\ Write(c, None) /\ UNCHANGED clock

Without(s, c) == SelectSeq(s, LAMBDA d : d # c)

\* A clip goes where it belongs when that is inside the window, and leaves the list otherwise.
Hear ==
    /\ pending # <<>>
    /\ LET change == Head(pending)
           c == change.clip
           known == [places EXCEPT ![c] = change.row]
           rest == Without(shown, c)
           inside == /\ change.row.time > 0
                     /\ shown # <<>> \/ (~before /\ ~after)
                     /\ shown # <<>> => /\ ~(before /\ Above(change.row, places[Head(shown)]))
                                        /\ ~(after /\ Above(places[shown[Len(shown)]], change.row))
       IN  /\ places' = known
           /\ shown' = IF inside \/ (Bug = "no-ends" /\ change.row.time > 0) THEN Sort(Range(rest) \cup {c}, known) ELSE rest
    /\ pending' = Tail(pending)
    /\ reading' = [i \in DOMAIN reading |-> [reading[i] EXCEPT !.changed = TRUE]]
    /\ UNCHANGED <<stored, clock, before, after>>

\* A page is read from one snapshot. What it starts from is known when it is asked for.
Ask(forward) ==
    /\ reading = <<>> /\ shown # <<>>
    /\ IF forward THEN after ELSE before
    /\ reading' = <<[forward |-> forward, from |-> places[IF forward THEN shown[Len(shown)] ELSE Head(shown)],
                     db |-> stored, changed |-> FALSE]>>
    /\ UNCHANGED <<stored, clock, shown, places, before, after, pending>>

\* A new copy, a filter that ends or a jump opens the list anew, also while a page is on its way.
Reopen ==
    /\ pending = <<>>
    /\ LET w == Open(stored) IN shown' = w.items /\ before' = w.before /\ after' = w.after
    /\ places' = stored
    /\ UNCHANGED <<stored, clock, pending, reading>>

Receive ==
    /\ reading # <<>>
    /\ reading' = <<>>
    /\ UNCHANGED <<stored, clock, pending>>
    /\ LET page == reading[1]
           beyond == Sort({c \in Live(page.db) : IF page.forward THEN Above(page.from, page.db[c]) ELSE Above(page.db[c], page.from)}, page.db)
           part == IF page.forward THEN Take(beyond, PageSize) ELSE Last(beyond, PageSize)
           \* A clip that the list shows elsewhere stays there until the list hears of its new place.
           clips == SelectSeq(part, LAMBDA c : c \notin Range(shown) \/ Bug = "twice")
           more == Len(beyond) > PageSize
           same == shown # <<>> /\ page.from = places[IF page.forward THEN shown[Len(shown)] ELSE Head(shown)]
       IN  \* A change that came meanwhile, or a list that ends elsewhere now, makes it read the page again.
           IF (page.changed /\ Bug # "stale-page") \/ (~same /\ Bug # "other-list")
           THEN UNCHANGED <<shown, places, before, after>>
           ELSE /\ shown' = IF page.forward THEN shown \o clips ELSE clips \o shown
                /\ places' = [c \in Clips |-> IF c \in Range(clips) THEN page.db[c] ELSE places[c]]
                /\ after' = IF page.forward THEN more ELSE after
                /\ before' = IF page.forward THEN before ELSE more

\* The same changes, with the list told before the database has them.
Early(c) ==
    /\ Bug = "list-first"
    /\ stored[c].time > 0 /\ pending = <<>> /\ c \in Range(shown)
    /\ LET row == [stored[c] EXCEPT !.important = ~@]
           known == [places EXCEPT ![c] = row]
       IN  /\ places' = known
           /\ shown' = Sort(Range(shown), known)
           /\ pending' = <<[clip |-> c, row |-> row]>>
    /\ reading' = [i \in DOMAIN reading |-> [reading[i] EXCEPT !.changed = TRUE]]
    /\ UNCHANGED <<stored, clock, before, after>>

Next == \/ \E c \in Clips : Copy(c) \/ Mark(c) \/ Delete(c) \/ Early(c)
        \/ Hear \/ Receive \/ Reopen \/ Ask(TRUE) \/ Ask(FALSE)
Spec == Init /\ [][Next]_vars

\* Never twice, whatever is on its way.
Once == Cardinality(Range(shown)) = Len(shown)

\* Once the list has heard of everything, it is one stretch of the real order, and its ends are true.
Stretch ==
    (pending = <<>> /\ shown # <<>>) =>
        /\ Range(shown) \subseteq Live(stored)
        /\ \A i, j \in DOMAIN shown : i < j => Before(stored, shown[i], shown[j])
        /\ \A c \in Live(stored) \ Range(shown) :
              \/ before /\ Before(stored, c, Head(shown))
              \/ after /\ Before(stored, shown[Len(shown)], c)
=============================================================================
