-------------------------------- MODULE Relay --------------------------------
(***************************************************************************)
(* A phone asks the AI of a Mac through records in the person's iCloud, and  *)
(* directly when both are close to each other. Messages come late, twice,   *)
(* and in any order. The AI can change things on the Mac, so a request must  *)
(* never run twice, and not long after the person gave up on it.            *)
(*                                                                         *)
(* The phone follows several requests at once, and the system can end the  *)
(* app at any time. It writes down what it sends, and which question it     *)
(* told the person of. It tells the Mac whether somebody looks at it: while *)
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
    Failures,       \* how often no channel may take a request
    Bug

Final == {"done", "failed", "stopped", "expired"}
(* Written down and on its way, taken by a channel, or taken by none. *)
Open == {"noted", "sent", "unsent"}
Questions == 1..2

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
    asked,          \* asked[r]: when the phone wrote it down, 0 = not yet
    shown,          \* shown[r]: how far the phone knows r to be. An end only once the Mac reported it
    book,           \* book[r]: what the phone wrote down about r. It survives when the app ends
    heard,          \* heard[r]: the newest question of r that the person was told of. In the book
    told,           \* told[r][n]: how often the person was told of question n of r. Never forgotten
    allowed,        \* allowed[r]: questions that the person allowed
    stopAsked,      \* the person pressed Stop
    looking,        \* somebody looks at the phone
    said,           \* how often the phone said whether somebody looks. In the book
    says,           \* what the newest word said. Before the first one the Mac believes that somebody looks
    waiting,        \* the newest word about it, while no channel has taken it. In the book
    unsure,         \* the Mac may believe that nobody looks: no channel took a newer word. In the book
    leaves,
    failures,
    phoneCrashes

mac == <<ledger, runs, running, question, acted, asks, crashes, away, latest>>
presence == <<said, says, waiting, unsure>>
phone == <<asked, shown, book, heard, told, allowed, stopAsked, looking, presence, leaves, failures, phoneCrashes>>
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
    /\ told = [r \in Requests |-> [n \in Questions |-> 0]]
    /\ allowed = [r \in Requests |-> {}]
    /\ stopAsked = {}
    /\ looking = TRUE
    /\ said = 0
    /\ says = TRUE
    /\ waiting = {}
    /\ unsure = FALSE
    /\ leaves = 0
    /\ failures = 0
    /\ phoneCrashes = 0

Tick ==
    /\ now < Patience + 3
    /\ now' = now + 1
    /\ UNCHANGED <<box, mac, phone>>

------------------------------------------------------------------------------
(* The phone *)

(* Whoever receives a copy dates it by the older of the time sealed in it, *)
(* when the person asked, and the time that its channel gives: iCloud the  *)
(* first save of the record, which Try Again does not save again, and the  *)
(* nearby link the arrival. So a copy that Try Again sends has the same id *)
(* and the same time. Only in the mistake does a copy have the time when it *)
(* left, as when Try Again saved the record again.                         *)
Request(r) == [kind |-> "ask", r |-> r, at |-> IF Bug = "channel-dates" THEN now ELSE asked[r]]

(* The person asks. The request is written down before it leaves. *)
Ask(r) ==
    /\ looking
    /\ asked[r] = 0
    /\ asked' = [asked EXCEPT ![r] = now]
    /\ shown' = [shown EXCEPT ![r] = "noted"]
    /\ book' = IF Bug = "phone-forgets" THEN book ELSE [book EXCEPT ![r] = "noted"]
    /\ UNCHANGED <<now, box, mac, heard, told, allowed, stopAsked, looking, presence, leaves, failures, phoneCrashes>>

(* A channel takes the request. When the app ends before the book says so, *)
(* the request comes back as not sent, as after Fail with the copy in iCloud. *)
Send(r) ==
    /\ shown[r] = "noted"
    /\ box' = box \cup {Request(r)}
    /\ shown' = [shown EXCEPT ![r] = "sent"]
    /\ book' = IF Bug = "phone-forgets" THEN book ELSE [book EXCEPT ![r] = "sent"]
    /\ UNCHANGED <<now, mac, asked, heard, told, allowed, stopAsked, looking, presence, leaves, failures, phoneCrashes>>

(* Only in the mistake: the book is written after the request left. *)
Note(r) ==
    /\ Bug = "phone-forgets"
    /\ shown[r] = "sent"
    /\ book[r] = "nothing"
    /\ book' = [book EXCEPT ![r] = "sent"]
    /\ UNCHANGED <<now, box, mac, asked, shown, heard, told, allowed, stopAsked, looking, presence, leaves, failures, phoneCrashes>>

(* Neither channel took the request. iCloud may have saved it all the same. *)
Fail(r) ==
    /\ shown[r] = "noted"
    /\ failures < Failures
    /\ failures' = failures + 1
    /\ box' \in {box, box \cup {Request(r)}}
    /\ shown' = [shown EXCEPT ![r] = "unsent"]
    /\ book' = [book EXCEPT ![r] = "unsent"]
    /\ UNCHANGED <<now, mac, asked, heard, told, allowed, stopAsked, looking, presence, leaves, phoneCrashes>>

(* Try Again sends the same request while it may still run. *)
Retry(r) ==
    /\ looking
    /\ shown[r] = "unsent"
    /\ r \notin stopAsked
    /\ now - asked[r] <= Patience
    /\ shown' = [shown EXCEPT ![r] = "noted"]
    /\ book' = [book EXCEPT ![r] = "noted"]
    /\ UNCHANGED <<now, box, mac, asked, heard, told, allowed, stopAsked, looking, presence, leaves, failures, phoneCrashes>>

Answer(r) ==
    \E m \in box :
        /\ m.kind = "question"
        /\ m.r = r
        /\ m.n \notin allowed[r]
        /\ allowed' = [allowed EXCEPT ![r] = @ \cup {m.n}]
        /\ box' = box \cup {[kind |-> "allow", r |-> r, n |-> m.n]}
        /\ UNCHANGED <<now, mac, asked, shown, book, heard, told, stopAsked, looking, presence, leaves, failures, phoneCrashes>>

(* The request is over only when the Mac says so, also one that no channel *)
(* took: iCloud may have saved it all the same.                           *)
Stop(r) ==
    /\ shown[r] \in Open
    /\ r \notin stopAsked
    /\ stopAsked' = stopAsked \cup {r}
    /\ box' = box \cup {[kind |-> "stop", r |-> r]}
    /\ IF Bug = "unsent-is-over" /\ shown[r] = "unsent"
       THEN /\ shown' = [shown EXCEPT ![r] = "stopped"]
            /\ book' = [book EXCEPT ![r] = "stopped"]
       ELSE UNCHANGED <<shown, book>>
    /\ UNCHANGED <<now, mac, asked, heard, told, allowed, looking, presence, leaves, failures, phoneCrashes>>

(* The phone follows only the requests that it knows. *)
See(r) ==
    \E m \in box :
        /\ m.kind = "result"
        /\ m.r = r
        /\ shown[r] \in Open
        /\ shown' = [shown EXCEPT ![r] = m.state]
        /\ book' = [book EXCEPT ![r] = m.state]
        /\ UNCHANGED <<now, box, mac, asked, heard, told, allowed, stopAsked, looking, presence, leaves, failures, phoneCrashes>>

(* A question reaches the phone, which tells the person: with the card on *)
(* the screen, or with a notification. A copy or an older one tells nothing. *)
Hear(r) ==
    \E m \in box :
        /\ m.kind = "question"
        /\ m.r = r
        /\ shown[r] \in Open
        /\ r \notin stopAsked
        /\ m.n > heard[r]
        /\ heard' = [heard EXCEPT ![r] = m.n]
        /\ told' = [told EXCEPT ![r][m.n] = @ + 1]
        /\ UNCHANGED <<now, box, mac, asked, shown, book, allowed, stopAsked, looking, presence, leaves, failures, phoneCrashes>>

(* The system ends the app, also while somebody looks at it: a crash, the  *)
(* watchdog, or a kill for memory. It starts again from the book. A request *)
(* that was written down may have left or not, so it comes back as not      *)
(* sent: Try Again sends the same request. Only in the mistake is a word    *)
(* that no channel took lost with the app.                                  *)
PhoneCrash ==
    /\ phoneCrashes < PhoneCrashes
    /\ phoneCrashes' = phoneCrashes + 1
    /\ looking' = FALSE
    /\ shown' = [r \in Requests |->
                    IF book[r] # "noted" THEN book[r]
                    ELSE IF Bug = "written-is-sent" THEN "sent" ELSE "unsent"]
    /\ heard' = IF Bug = "tell-again" THEN [r \in Requests |-> 0] ELSE heard
    /\ waiting' = IF Bug = "looking-unheard" THEN {} ELSE waiting
    /\ UNCHANGED <<now, box, mac, asked, book, told, allowed, stopAsked, said, says, unsure, leaves, failures>>

(* The Mac may still answer a request: it has not reported the end. *)
MayAnswer == \E r \in Requests : asked[r] # 0 /\ shown[r] \notin Final

(* Each word says whether somebody looks, with a number that only grows. It *)
(* goes to each Mac that may still answer a request of the phone, and to one *)
(* that the word before has not reached yet. That somebody looks goes also  *)
(* to each Mac that may believe that nobody does. Here there is one Mac. The *)
(* newest word waits in the book until a channel takes it. Only in the      *)
(* mistake does the phone take a word that somebody looks for one that the  *)
(* Mac heard before a channel took it.                                      *)
Say(seeing) ==
    /\ said' = said + 1
    /\ says' = seeing
    /\ IF MayAnswer \/ waiting # {} \/ (seeing /\ unsure)
       THEN /\ waiting' = {[kind |-> "presence", n |-> said + 1, looking |-> seeing]}
            /\ unsure' = (~seeing \/ (unsure /\ Bug # "looking-unheard"))
       ELSE UNCHANGED <<waiting, unsure>>

(* A channel takes the word. Then the Mac is sure to hear that somebody looks. *)
Post ==
    \E m \in waiting :
        /\ box' = box \cup {m}
        /\ waiting' = {}
        /\ unsure' = (unsure /\ ~m.looking)
        /\ UNCHANGED <<now, mac, asked, shown, book, heard, told, allowed, stopAsked, looking, said, says, leaves, failures, phoneCrashes>>

(* Neither channel took the word, which waits for the next try. iCloud may  *)
(* have saved it all the same. Only in the mistake is the word gone.        *)
Unheard ==
    \E m \in waiting :
        /\ failures < Failures
        /\ failures' = failures + 1
        /\ box' \in {box, box \cup {m}}
        /\ waiting' = IF Bug = "looking-unheard" THEN {} ELSE waiting
        /\ UNCHANGED <<now, mac, asked, shown, book, heard, told, allowed, stopAsked, looking, said, says, unsure, leaves, phoneCrashes>>

Leave ==
    /\ looking
    /\ leaves < Leaves
    /\ leaves' = leaves + 1
    /\ looking' = FALSE
    /\ Say(FALSE)
    /\ UNCHANGED <<now, box, mac, asked, shown, book, heard, told, allowed, stopAsked, failures, phoneCrashes>>

Return ==
    /\ ~looking
    /\ looking' = TRUE
    /\ Say(TRUE)
    /\ UNCHANGED <<now, box, mac, asked, shown, book, heard, told, allowed, stopAsked, leaves, failures, phoneCrashes>>

(* The newest word says that somebody looks, but nobody does: the app ended *)
(* while somebody looked. A push or the doorbell launches it in the         *)
(* background, and it says that nobody looks. Not in the mistake.           *)
Wake ==
    /\ ~looking
    /\ says
    /\ Bug # "silent-launch"
    /\ Say(FALSE)
    /\ UNCHANGED <<now, box, mac, asked, shown, book, heard, told, allowed, stopAsked, looking, leaves, failures, phoneCrashes>>

------------------------------------------------------------------------------
(* The Mac *)

Finish(r, state) ==
    /\ ledger' = [ledger EXCEPT ![r] = state]
    /\ running' = running \ {r}
    /\ question' = [question EXCEPT ![r] = 0]
    /\ box' = box \cup {[kind |-> "result", r |-> r, state |-> state]}

(* The request is written down before the AI starts on it. Only in the     *)
(* mistake does the Mac take a recent one as a sign that somebody looks: it *)
(* may have been sent before the phone said that nobody does.              *)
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
        /\ away' = IF Bug = "ask-looks" /\ now - m.at <= Patience THEN FALSE ELSE away
        /\ UNCHANGED <<now, acted, asks, crashes, latest, phone>>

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
    /\ asks[r] + 1 \in Questions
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

Phone(r) == Ask(r) \/ Send(r) \/ Note(r) \/ Fail(r) \/ Retry(r) \/ Answer(r) \/ Stop(r) \/ See(r) \/ Hear(r)

Next ==
    \/ Tick
    \/ Crash
    \/ PhoneCrash
    \/ Leave
    \/ Return
    \/ Wake
    \/ Post
    \/ Unheard
    \/ Notice
    \/ \E r \in Requests : Phone(r) \/ Mac(r)

(* The Mac goes on, a channel takes a request or fails, and the phone hears *)
(* what arrives. A channel takes the word about presence in the end, and   *)
(* an app that ended is launched again.                                     *)
Spec ==
    /\ Init
    /\ [][Next]_vars
    /\ \A r \in Requests : WF_vars(Mac(r)) /\ WF_vars(Send(r) \/ Fail(r)) /\ WF_vars(See(r))
    /\ WF_vars(Notice) /\ WF_vars(Post) /\ WF_vars(Wake)

------------------------------------------------------------------------------
AtMostOnce == \A r \in Requests : runs[r] <= 1

(* The AI does what needs a yes only after a yes to this very question. *)
OnlyWhatWasAllowed == \A r \in Requests : acted[r] \subseteq allowed[r]

StartsInTime == [][\A r \in Requests : runs'[r] > runs[r] => now - asked[r] <= Patience]_vars

(* The phone never shows an end and then something else. *)
EndsStay == [][\A r \in Requests : shown[r] \in Final => shown'[r] = shown[r]]_vars

(* The phone counts a request as over only when the Mac does not answer it *)
(* any more: what waits behind it in the chat goes then.                   *)
EndsAreReal == \A r \in Requests : shown[r] \in Final => r \notin running

(* Every request ends for the person, or shows that no channel took it, so *)
(* that the person can try again. Also after the app ended, and one that   *)
(* the person stopped ends also when it was not sent.                      *)
EveryoneIsAnswered ==
    \A r \in Requests :
        (asked[r] # 0) ~> (shown[r] \in Final \/ (shown[r] = "unsent" /\ r \notin stopAsked))

(* What the Mac waits for is in a message, whether somebody looks or not. *)
QuestionIsOut ==
    \A r \in Requests : question[r] # 0 => [kind |-> "question", r |-> r, n |-> question[r]] \in box

(* The person is told of each question once, also after the app ended. *)
ToldOnce == \A r \in Requests, n \in Questions : told[r][n] <= 1

(* When the person stops coming and going, the Mac knows that somebody looks *)
(* when they do, and that nobody does while it may answer a request. Also   *)
(* when the app ended while somebody looked.                                *)
PresenceSettles == <>[]((looking => ~away) /\ (~looking /\ MayAnswer => away))

(* The Mac believes the newest word that it took and nothing else, not even *)
(* a request: it may have been sent before the phone said that nobody looks. *)
OnlyTheWord == away = \E m \in box : m.kind = "presence" /\ m.n = latest /\ ~m.looking

Symmetry == Permutations(Requests)
==============================================================================
