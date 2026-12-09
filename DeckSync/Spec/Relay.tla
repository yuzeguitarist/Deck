-------------------------------- MODULE Relay --------------------------------
(***************************************************************************)
(* A phone asks the AI of a Mac through records in the person's iCloud, and  *)
(* directly when both are close to each other. Messages come late, twice,   *)
(* and in any order. The AI can change things on the Mac, so a request must  *)
(* never run twice, and not long after the person gave up on it.            *)
(*                                                                         *)
(* The phone follows several requests at once, and the system can end the  *)
(* app at any time. It writes down what it sent, and which question it told *)
(* the person of. It tells the Mac whether somebody looks at it: while      *)
(* nobody does, the Mac holds back what is not worth waking the phone for.  *)
(* Swift: RelayLedger on the Mac, RelayTrack on the phone.                  *)
(***************************************************************************)
EXTENDS Naturals, FiniteSets, TLC

CONSTANTS
    Requests,       \* for example {r1, r2}
    Patience,       \* how long a request may wait before it is void
    Crashes,        \* how often the Mac may crash
    PhoneCrashes,   \* how often the system may end the app on the phone
    Leaves,         \* how often the person may leave the app
    Bug

Final == {"done", "failed", "stopped", "expired"}

VARIABLES
    now,
    box,            \* messages that exist. They are never used up: that is how copies are modelled
    \* The Mac
    ledger,         \* ledger[r]: what the Mac has written down about r. It survives a crash
    runs,           \* runs[r]: how often the AI started on r
    running,        \* requests that run in this moment
    question,       \* question[r]: number of the open question of r, 0 = none
    acted,          \* acted[r]: questions of r after which the Mac did the thing
    asks,           \* asks[r]: how many questions r has had
    crashes,
    away,           \* the Mac was told that nobody looks at the phone
    latest,         \* the number of the newest such message that the Mac took
    \* The phone
    asked,          \* asked[r]: when the phone sent it, 0 = not yet
    shown,          \* shown[r]: what the phone shows
    book,           \* book[r]: what the phone wrote down about r. It survives when the app ends
    heard,          \* heard[r]: the newest question of r that the person was told of. In the book
    told,           \* told[r]: the same, but never forgotten
    allowed,        \* allowed[r]: questions that the person allowed
    stopAsked,      \* the person pressed Stop
    looking,        \* somebody looks at the phone
    said,           \* how often the phone said whether somebody looks. In the book
    leaves,
    phoneCrashes

mac == <<ledger, runs, running, question, acted, asks, crashes, away, latest>>
phone == <<asked, shown, book, heard, told, allowed, stopAsked, looking, said, leaves, phoneCrashes>>
vars == <<now, box, mac, phone>>

Init ==
    /\ now = 1
    /\ box = {}
    /\ ledger = [r \in Requests |-> "unknown"]
    /\ runs = [r \in Requests |-> 0]
    /\ running = {}
    /\ question = [r \in Requests |-> 0]
    /\ acted = [r \in Requests |-> {}]
    /\ asks = [r \in Requests |-> 0]
    /\ crashes = 0
    /\ away = FALSE
    /\ latest = 0
    /\ asked = [r \in Requests |-> 0]
    /\ shown = [r \in Requests |-> "nothing"]
    /\ book = [r \in Requests |-> "nothing"]
    /\ heard = [r \in Requests |-> 0]
    /\ told = [r \in Requests |-> 0]
    /\ allowed = [r \in Requests |-> {}]
    /\ stopAsked = {}
    /\ looking = TRUE
    /\ said = 0
    /\ leaves = 0
    /\ phoneCrashes = 0

Tick ==
    /\ now < Patience + 3
    /\ now' = now + 1
    /\ UNCHANGED <<box, mac, phone>>

------------------------------------------------------------------------------
(* The phone *)

(* The request is written down in the same step in which it leaves. *)
Ask(r) ==
    /\ asked[r] = 0
    /\ asked' = [asked EXCEPT ![r] = now]
    /\ box' = box \cup {[kind |-> "ask", r |-> r, at |-> now]}
    /\ shown' = [shown EXCEPT ![r] = "sent"]
    /\ book' = IF Bug = "phone-forgets" THEN book ELSE [book EXCEPT ![r] = "sent"]
    /\ UNCHANGED <<now, mac, heard, told, allowed, stopAsked, looking, said, leaves, phoneCrashes>>

(* Only in the mistake: the book is written after the request left. *)
Note(r) ==
    /\ Bug = "phone-forgets"
    /\ shown[r] = "sent"
    /\ book[r] = "nothing"
    /\ book' = [book EXCEPT ![r] = "sent"]
    /\ UNCHANGED <<now, box, mac, asked, shown, heard, told, allowed, stopAsked, looking, said, leaves, phoneCrashes>>

Answer(r) ==
    \E m \in box :
        /\ m.kind = "question"
        /\ m.r = r
        /\ m.n \notin allowed[r]
        /\ allowed' = [allowed EXCEPT ![r] = @ \cup {m.n}]
        /\ box' = box \cup {[kind |-> "allow", r |-> r, n |-> m.n]}
        /\ UNCHANGED <<now, mac, asked, shown, book, heard, told, stopAsked, looking, said, leaves, phoneCrashes>>

Stop(r) ==
    /\ asked[r] # 0
    /\ shown[r] \notin Final
    /\ r \notin stopAsked
    /\ stopAsked' = stopAsked \cup {r}
    /\ box' = box \cup {[kind |-> "stop", r |-> r]}
    /\ UNCHANGED <<now, mac, asked, shown, book, heard, told, allowed, looking, said, leaves, phoneCrashes>>

(* The phone follows only the requests that it knows. *)
See(r) ==
    \E m \in box :
        /\ m.kind = "result"
        /\ m.r = r
        /\ shown[r] = "sent"
        /\ shown' = [shown EXCEPT ![r] = m.state]
        /\ book' = [book EXCEPT ![r] = m.state]
        /\ UNCHANGED <<now, box, mac, asked, heard, told, allowed, stopAsked, looking, said, leaves, phoneCrashes>>

(* A question reaches the phone, which tells the person: with the card on *)
(* the screen, or with a notification. A copy or an older one tells nothing. *)
Hear(r) ==
    \E m \in box :
        /\ m.kind = "question"
        /\ m.r = r
        /\ shown[r] = "sent"
        /\ m.n > heard[r]
        /\ heard' = [heard EXCEPT ![r] = m.n]
        /\ told' = [told EXCEPT ![r] = IF m.n > @ THEN m.n ELSE @]
        /\ UNCHANGED <<now, box, mac, asked, shown, book, allowed, stopAsked, looking, said, leaves, phoneCrashes>>

(* The system ends the app. It starts again from the book, and nobody looks at it. *)
PhoneCrash ==
    /\ phoneCrashes < PhoneCrashes
    /\ phoneCrashes' = phoneCrashes + 1
    /\ shown' = book
    /\ heard' = IF Bug = "tell-again" THEN [r \in Requests |-> 0] ELSE heard
    /\ looking' = FALSE
    /\ UNCHANGED <<now, box, mac, asked, book, told, allowed, stopAsked, said, leaves>>

(* Each message says whether somebody looks, with a number that only grows. *)
Say(seeing) ==
    /\ said' = said + 1
    /\ box' = box \cup {[kind |-> "presence", n |-> said + 1, looking |-> seeing]}

Leave ==
    /\ looking
    /\ leaves < Leaves
    /\ leaves' = leaves + 1
    /\ looking' = FALSE
    /\ Say(FALSE)
    /\ UNCHANGED <<now, mac, asked, shown, book, heard, told, allowed, stopAsked, phoneCrashes>>

Return ==
    /\ ~looking
    /\ looking' = TRUE
    /\ Say(TRUE)
    /\ UNCHANGED <<now, mac, asked, shown, book, heard, told, allowed, stopAsked, leaves, phoneCrashes>>

------------------------------------------------------------------------------
(* The Mac *)

Finish(r, state) ==
    /\ ledger' = [ledger EXCEPT ![r] = state]
    /\ running' = running \ {r}
    /\ question' = [question EXCEPT ![r] = 0]
    /\ box' = box \cup {[kind |-> "result", r |-> r, state |-> state]}

(* The request is written down before the AI starts on it. *)
Accept(r) ==
    \E m \in box :
        /\ m.kind = "ask"
        /\ m.r = r
        /\ ledger[r] = "unknown" \/ (Bug = "no-ledger" /\ r \notin running)
        /\ IF now - m.at > Patience /\ Bug # "late"
           THEN /\ Finish(r, "expired")
                /\ UNCHANGED runs
           ELSE /\ ledger' = [ledger EXCEPT ![r] = "started"]
                /\ running' = running \cup {r}
                /\ runs' = [runs EXCEPT ![r] = @ + 1]
                /\ UNCHANGED <<question, box>>
        /\ UNCHANGED <<now, acted, asks, crashes, away, latest, phone>>

(* A stop can arrive before the request that it is meant for. *)
StopFirst(r) ==
    /\ ledger[r] = "unknown"
    /\ \E m \in box : m.kind = "stop" /\ m.r = r
    /\ Finish(r, "stopped")
    /\ UNCHANGED <<now, runs, acted, asks, crashes, away, latest, phone>>

(* A question is always sent, also while nobody looks at the phone. *)
Question(r) ==
    /\ r \in running
    /\ question[r] = 0
    /\ asks[r] < 2
    /\ asks' = [asks EXCEPT ![r] = @ + 1]
    /\ question' = [question EXCEPT ![r] = asks[r] + 1]
    /\ box' = IF away /\ Bug = "away-hides" THEN box
              ELSE box \cup {[kind |-> "question", r |-> r, n |-> asks[r] + 1]}
    /\ UNCHANGED <<now, ledger, runs, running, acted, crashes, away, latest, phone>>

(* An answer counts for the question that is open and for no other. *)
Act(r) ==
    \E m \in box :
        /\ m.kind = "allow"
        /\ m.r = r
        /\ r \in running
        /\ question[r] # 0
        /\ m.n = question[r] \/ Bug = "any-answer"
        /\ acted' = [acted EXCEPT ![r] = @ \cup {question[r]}]
        /\ question' = [question EXCEPT ![r] = 0]
        /\ UNCHANGED <<now, box, ledger, runs, running, asks, crashes, away, latest, phone>>

(* Nobody answered: the question counts as denied. *)
Deny(r) ==
    /\ r \in running
    /\ question[r] # 0
    /\ question' = [question EXCEPT ![r] = 0]
    /\ UNCHANGED <<now, box, ledger, runs, running, acted, asks, crashes, away, latest, phone>>

Done(r) ==
    /\ r \in running
    /\ question[r] = 0
    /\ Finish(r, "done")
    /\ UNCHANGED <<now, runs, acted, asks, crashes, away, latest, phone>>

Halt(r) ==
    /\ r \in running
    /\ \E m \in box : m.kind = "stop" /\ m.r = r
    /\ Finish(r, "stopped")
    /\ UNCHANGED <<now, runs, acted, asks, crashes, away, latest, phone>>

(* What the Mac knows of the phone is in memory only. *)
Crash ==
    /\ crashes < Crashes
    /\ crashes' = crashes + 1
    /\ running' = {}
    /\ question' = [r \in Requests |-> 0]
    /\ away' = FALSE
    /\ latest' = 0
    /\ UNCHANGED <<now, box, ledger, runs, acted, asks, phone>>

(* After a crash the Mac says that it did not finish. It does not try again. *)
Recover(r) ==
    /\ ledger[r] = "started"
    /\ r \notin running
    /\ Bug # "no-ledger"
    /\ Finish(r, "failed")
    /\ UNCHANGED <<now, runs, acted, asks, crashes, away, latest, phone>>

(* Only a newer message counts: they can come in any order. *)
Notice ==
    \E m \in box :
        /\ m.kind = "presence"
        /\ IF Bug = "presence-order" THEN m.n # latest ELSE m.n > latest
        /\ latest' = m.n
        /\ away' = ~m.looking
        /\ UNCHANGED <<now, box, ledger, runs, running, question, acted, asks, crashes, phone>>

------------------------------------------------------------------------------
Mac(r) == Accept(r) \/ StopFirst(r) \/ Question(r) \/ Act(r) \/ Deny(r) \/ Done(r) \/ Halt(r) \/ Recover(r)

Phone(r) == Ask(r) \/ Note(r) \/ Answer(r) \/ Stop(r) \/ See(r) \/ Hear(r)

Next ==
    \/ Tick
    \/ Crash
    \/ PhoneCrash
    \/ Leave
    \/ Return
    \/ Notice
    \/ \E r \in Requests : Phone(r) \/ Mac(r)

Spec ==
    /\ Init
    /\ [][Next]_vars
    /\ \A r \in Requests : WF_vars(Mac(r)) /\ WF_vars(See(r))
    /\ WF_vars(Notice)

------------------------------------------------------------------------------
AtMostOnce == \A r \in Requests : runs[r] <= 1

(* The AI does what needs a yes only after a yes to this very question. *)
OnlyWhatWasAllowed == \A r \in Requests : acted[r] \subseteq allowed[r]

StartsInTime == [][\A r \in Requests : runs'[r] > runs[r] => now - asked[r] <= Patience]_vars

(* The phone never shows an end and then something else. *)
EndsStay == [][\A r \in Requests : shown[r] \in Final => shown'[r] = shown[r]]_vars

(* Every request has an end that the person sees, also after the app ended. *)
EveryoneIsAnswered == \A r \in Requests : (asked[r] # 0) ~> (shown[r] \in Final)

(* What the Mac waits for is in a message, whether somebody looks or not. *)
QuestionIsOut ==
    \A r \in Requests : question[r] # 0 => [kind |-> "question", r |-> r, n |-> question[r]] \in box

(* The person is told of each question once, also after the app ended. *)
ToldOnce == [][\A r \in Requests : heard'[r] # heard[r] => heard'[r] > told[r]]_vars

(* When the person stops coming and going, the Mac knows that they look. *)
PresenceSettles == <>[](looking => ~away)

Symmetry == Permutations(Requests)
==============================================================================
