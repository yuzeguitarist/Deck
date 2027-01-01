---------------------------- MODULE HistoryList ----------------------------
EXTENDS Naturals, Sequences, FiniteSets, TLC

\* The list of the panel is a stretch of the history in the database. The Important
\* clips stand in front, and each part is newest first. Pages are read at both ends
\* while clips are copied, marked, used and deleted. The database has a change first,
\* and the list hears of it later, so a page can be older or newer than what is shown.
CONSTANTS Bug, Clips, PageSize, MaxTime, MaxPending

None(c) == [clip |-> c, time |-> 0, important |-> FALSE]

VARIABLES
    stored,    \* What the database says of each clip. Time 0 is a clip that is not there.
    shown,     \* The list: numbers of clips, as they are on the screen.
    places,    \* Where the list believes that its clips stand, and nothing of other clips.
    before,    \* Whether the list says that there are clips beyond either end.
    after,
    pending,   \* Changes that are in the database and not yet in the list.
    reading    \* A page on its way: the snapshot it was read from, and what the list was then.
vars == <<stored, shown, places, before, after, pending, reading>>

Front(p) == p.important /\ Bug # "one-order"
\* Several clips can have the same second. The number of the row decides between them.
Newer(p, q) == IF p.time # q.time THEN p.time > q.time ELSE p.clip > q.clip
Above(p, q) == IF Front(p) # Front(q) THEN Front(p) ELSE Newer(p, q)
Live(db) == {c \in Clips : db[c].time > 0}

\* The real order, which a wrong one is measured with.
Before(db, c, d) == IF db[c].important # db[d].important THEN db[c].important ELSE Newer(db[c], db[d])

RECURSIVE Sort(_, _)
Sort(s, db) == IF s = {} THEN <<>>
               ELSE LET top == CHOOSE c \in s : \A d \in s \ {c} : Above(db[c], db[d])
                    IN <<top>> \o Sort(s \ {top}, db)
Range(s) == {s[i] : i \in DOMAIN s}
Take(s, n) == SubSeq(s, 1, IF Len(s) < n THEN Len(s) ELSE n)
Last(s, n) == SubSeq(s, IF Len(s) < n THEN 1 ELSE Len(s) - n + 1, Len(s))

\* The list opens with the newest clip, and with a page of what is before it.
Newest(db) == CHOOSE c \in Live(db) : \A d \in Live(db) \ {c} : Newer(db[c], db[d])
Open(db) ==
    IF Live(db) = {} THEN [items |-> <<>>, before |-> FALSE, after |-> FALSE]
    ELSE LET start == Newest(db)
             older == Sort({c \in Live(db) : ~Above(db[c], db[start])}, db)
             newer == Sort({c \in Live(db) : Above(db[c], db[start])}, db)
         IN [items |-> Last(newer, PageSize) \o Take(older, PageSize),
             before |-> Len(newer) > PageSize, after |-> Len(older) > PageSize]

Of(db, items) == [c \in Clips |-> IF c \in Range(items) THEN db[c] ELSE None(c)]

Init ==
    /\ stored \in {db \in [Clips -> [clip : Clips, time : 0..MaxTime, important : BOOLEAN]] :
                     \A c \in Clips : db[c].clip = c /\ (db[c].time = 0 => ~db[c].important)}
    /\ LET w == Open(stored) IN shown = w.items /\ before = w.before /\ after = w.after
    /\ places = Of(stored, shown)
    /\ pending = <<>>
    /\ reading = <<>>

\* The database takes a change. The list hears of it afterwards, in this order.
Write(c, row) ==
    /\ Len(pending) < MaxPending
    /\ stored' = [stored EXCEPT ![c] = row]
    /\ pending' = Append(pending, [clip |-> c, row |-> row])
    /\ UNCHANGED <<shown, places, before, after, reading>>
\* A clip that is copied again or used gets a later time, which others may have too.
Copy(c) == \E now \in (stored[c].time + 1)..MaxTime : Write(c, [stored[c] EXCEPT !.time = now])
Mark(c) == stored[c].time > 0 /\ Write(c, [stored[c] EXCEPT !.important = ~@])
Delete(c) == stored[c].time > 0 /\ Write(c, None(c))

\* A change makes the list read a page again that is on its way, whatever it has.
Stale == [changed |-> TRUE]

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
       IN  /\ shown' = IF inside \/ (Bug = "no-ends" /\ change.row.time > 0) THEN Sort(Range(rest) \cup {c}, known) ELSE rest
           /\ places' = Of(known, shown')
    /\ pending' = Tail(pending)
    /\ reading' = IF Bug = "stale-page" THEN reading ELSE [i \in DOMAIN reading |-> Stale]
    /\ UNCHANGED <<stored, before, after>>

\* A page is read from one snapshot. What it starts from is known when it is asked for.
Ask(forward) ==
    /\ reading = <<>> /\ shown # <<>>
    /\ IF forward THEN after ELSE before
    /\ reading' = <<[forward |-> forward, from |-> places[IF forward THEN shown[Len(shown)] ELSE Head(shown)],
                     besides |-> Range(shown), db |-> stored, changed |-> FALSE]>>
    /\ UNCHANGED <<stored, shown, places, before, after, pending>>

\* A new copy, a filter that ends or a jump opens the list anew, also while a page is on its way.
Reopen ==
    /\ pending = <<>>
    /\ LET w == Open(stored) IN shown' = w.items /\ before' = w.before /\ after' = w.after
    /\ places' = Of(stored, shown')
    /\ UNCHANGED <<stored, pending, reading>>

\* Whether the list still ends where the page starts.
Fits(page) == shown # <<>> /\ page.from = places[IF page.forward THEN shown[Len(shown)] ELSE Head(shown)]

Receive ==
    /\ reading # <<>>
    /\ reading' = <<>>
    /\ UNCHANGED <<stored, pending>>
    /\ LET page == reading[1]
           \* A clip that the list shows elsewhere stays there until the list hears of its new place. The scan goes on past it.
           elsewhere == IF Bug \in {"twice", "stuck"} THEN {} ELSE page.besides
           beyond == Sort({c \in Live(page.db) \ elsewhere :
                              IF page.forward THEN Above(page.from, page.db[c]) ELSE Above(page.db[c], page.from)}, page.db)
           part == IF page.forward THEN Take(beyond, PageSize) ELSE Last(beyond, PageSize)
           clips == SelectSeq(part, LAMBDA c : Bug # "stuck" \/ c \notin page.besides)
           more == Len(beyond) > PageSize
       IN  \* A change that came meanwhile, or a list that ends elsewhere now, makes it read the page again.
           IF page.changed \/ (~Fits(page) /\ Bug # "other-list")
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
    /\ reading' = IF Bug = "stale-page" THEN reading ELSE [i \in DOMAIN reading |-> Stale]
    /\ UNCHANGED <<stored, before, after>>

Next == \/ \E c \in Clips : Copy(c) \/ Mark(c) \/ Delete(c) \/ Early(c)
        \/ Hear \/ Receive \/ Reopen \/ Ask(TRUE) \/ Ask(FALSE)
Spec == Init /\ [][Next]_vars

\* Never twice, whatever is on its way.
Once == Cardinality(Range(shown)) = Len(shown)

\* A page brings a clip, or the list ends there. Otherwise it would be read for ever.
Progress ==
    [][(reading # <<>> /\ reading' = <<>> /\ ~reading[1].changed /\ Fits(reading[1])) =>
           Len(shown') > Len(shown) \/ ~(IF reading[1].forward THEN after' ELSE before')]_vars

\* Once the list has heard of everything, it is one stretch of the real order, and its ends are true.
Stretch ==
    (pending = <<>> /\ shown # <<>>) =>
        /\ Range(shown) \subseteq Live(stored)
        /\ \A i, j \in DOMAIN shown : i < j => Before(stored, shown[i], shown[j])
        /\ \A c \in Live(stored) \ Range(shown) :
              \/ before /\ Before(stored, c, Head(shown))
              \/ after /\ Before(stored, shown[Len(shown)], c)
=============================================================================
