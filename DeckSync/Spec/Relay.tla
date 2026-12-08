-------------------------------- MODULE Relay --------------------------------
(***************************************************************************)
(* A phone asks the AI of a Mac through records in the person's iCloud, and  *)
(* directly when both are close to each other. Messages come late, twice,   *)
(* and in any order. The AI can change things on the Mac, so a request must  *)
(* never run twice, and not long after the person gave up on it.            *)
(* Swift: RelayPhone and RelayMac.                                           *)
(***************************************************************************)
EXTENDS Naturals, FiniteSets, TLC

CONSTANTS
    Requests,       \* for example {r1, r2}
    Patience,       \* how long a request may wait before it is void
    Crashes,
    Bug

Final == {"done", "failed", "stopped", "expired"}

VARIABLES
    now,
    asked,          \* asked[r]: when the phone sent it, 0 = not yet
    box,            \* messages that exist. They are never used up: that is how copies are modelled
    ledger,         \* ledger[r]: what the Mac has written down about r. It survives a crash
    runs,           \* runs[r]: how often the AI started on r
    running,        \* requests that run in this moment
    question,       \* question[r]: number of the open question of r, 0 = none
    acted,          \* acted[r]: questions of r after which the Mac did the thing
    allowed,        \* allowed[r]: questions that the person allowed
    asks,           \* asks[r]: how many questions r has had
    shown,          \* shown[r]: what the phone shows
    stopAsked,      \* the person pressed Stop
    crashes

vars == <<now, asked, box, ledger, runs, running, question, acted, allowed, asks, shown, stopAsked, crashes>>

Init ==
    /\ now = 1
    /\ asked = [r \in Requests |-> 0]
    /\ box = {}
    /\ ledger = [r \in Requests |-> "unknown"]
    /\ runs = [r \in Requests |-> 0]
    /\ running = {}
    /\ question = [r \in Requests |-> 0]
    /\ acted = [r \in Requests |-> {}]
    /\ allowed = [r \in Requests |-> {}]
    /\ asks = [r \in Requests |-> 0]
    /\ shown = [r \in Requests |-> "nothing"]
    /\ stopAsked = {}
    /\ crashes = 0

Tick ==
    /\ now < Patience + 3
    /\ now' = now + 1
    /\ UNCHANGED <<asked, box, ledger, runs, running, question, acted, allowed, asks, shown, stopAsked, crashes>>

------------------------------------------------------------------------------
(* The phone *)

Ask(r) ==
    /\ asked[r] = 0
    /\ asked' = [asked EXCEPT ![r] = now]
    /\ box' = box \cup {[kind |-> "ask", r |-> r, at |-> now]}
    /\ shown' = [shown EXCEPT ![r] = "sent"]
    /\ UNCHANGED <<now, ledger, runs, running, question, acted, allowed, asks, stopAsked, crashes>>

Answer(r) ==
    \E m \in box :
        /\ m.kind = "question"
        /\ m.r = r
        /\ m.n \notin allowed[r]
        /\ allowed' = [allowed EXCEPT ![r] = @ \cup {m.n}]
        /\ box' = box \cup {[kind |-> "allow", r |-> r, n |-> m.n]}
        /\ UNCHANGED <<now, asked, ledger, runs, running, question, acted, asks, shown, stopAsked, crashes>>

Stop(r) ==
    /\ asked[r] # 0
    /\ shown[r] \notin Final
    /\ r \notin stopAsked
    /\ stopAsked' = stopAsked \cup {r}
    /\ box' = box \cup {[kind |-> "stop", r |-> r]}
    /\ UNCHANGED <<now, asked, ledger, runs, running, question, acted, allowed, asks, shown, crashes>>

See(r) ==
    \E m \in box :
        /\ m.kind = "result"
        /\ m.r = r
        /\ shown[r] \notin Final
        /\ shown' = [shown EXCEPT ![r] = m.state]
        /\ UNCHANGED <<now, asked, box, ledger, runs, running, question, acted, allowed, asks, stopAsked, crashes>>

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
        /\ UNCHANGED <<now, asked, acted, allowed, asks, shown, stopAsked, crashes>>

(* A stop can arrive before the request that it is meant for. *)
StopFirst(r) ==
    /\ ledger[r] = "unknown"
    /\ \E m \in box : m.kind = "stop" /\ m.r = r
    /\ Finish(r, "stopped")
    /\ UNCHANGED <<now, asked, runs, acted, allowed, asks, shown, stopAsked, crashes>>

Question(r) ==
    /\ r \in running
    /\ question[r] = 0
    /\ asks[r] < 2
    /\ asks' = [asks EXCEPT ![r] = @ + 1]
    /\ question' = [question EXCEPT ![r] = asks[r] + 1]
    /\ box' = box \cup {[kind |-> "question", r |-> r, n |-> asks[r] + 1]}
    /\ UNCHANGED <<now, asked, ledger, runs, running, acted, allowed, shown, stopAsked, crashes>>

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
        /\ UNCHANGED <<now, asked, box, ledger, runs, running, allowed, asks, shown, stopAsked, crashes>>

(* Nobody answered: the question counts as denied. *)
Deny(r) ==
    /\ r \in running
    /\ question[r] # 0
    /\ question' = [question EXCEPT ![r] = 0]
    /\ UNCHANGED <<now, asked, box, ledger, runs, running, acted, allowed, asks, shown, stopAsked, crashes>>

Done(r) ==
    /\ r \in running
    /\ question[r] = 0
    /\ Finish(r, "done")
    /\ UNCHANGED <<now, asked, runs, acted, allowed, asks, shown, stopAsked, crashes>>

Halt(r) ==
    /\ r \in running
    /\ \E m \in box : m.kind = "stop" /\ m.r = r
    /\ Finish(r, "stopped")
    /\ UNCHANGED <<now, asked, runs, acted, allowed, asks, shown, stopAsked, crashes>>

Crash ==
    /\ crashes < Crashes
    /\ crashes' = crashes + 1
    /\ running' = {}
    /\ question' = [r \in Requests |-> 0]
    /\ UNCHANGED <<now, asked, box, ledger, runs, acted, allowed, asks, shown, stopAsked>>

(* After a crash the Mac says that it did not finish. It does not try again. *)
Recover(r) ==
    /\ ledger[r] = "started"
    /\ r \notin running
    /\ Bug # "no-ledger"
    /\ Finish(r, "failed")
    /\ UNCHANGED <<now, asked, runs, acted, allowed, asks, shown, stopAsked, crashes>>

------------------------------------------------------------------------------
Mac(r) == Accept(r) \/ StopFirst(r) \/ Question(r) \/ Act(r) \/ Deny(r) \/ Done(r) \/ Halt(r) \/ Recover(r)

Next ==
    \/ Tick
    \/ Crash
    \/ \E r \in Requests : Ask(r) \/ Answer(r) \/ Stop(r) \/ See(r) \/ Mac(r)

Spec ==
    /\ Init
    /\ [][Next]_vars
    /\ \A r \in Requests : WF_vars(Mac(r)) /\ WF_vars(See(r))

------------------------------------------------------------------------------
AtMostOnce == \A r \in Requests : runs[r] <= 1

(* The AI does what needs a yes only after a yes to this very question. *)
OnlyWhatWasAllowed == \A r \in Requests : acted[r] \subseteq allowed[r]

StartsInTime == [][\A r \in Requests : runs'[r] > runs[r] => now - asked[r] <= Patience]_vars

(* The phone never shows an end and then something else. *)
EndsStay == [][\A r \in Requests : shown[r] \in Final => shown'[r] = shown[r]]_vars

(* Every request has an end that the person sees. *)
EveryoneIsAnswered == \A r \in Requests : (asked[r] # 0) ~> (shown[r] \in Final)

Symmetry == Permutations(Requests)
==============================================================================
