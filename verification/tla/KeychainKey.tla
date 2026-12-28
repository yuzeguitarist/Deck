---------------------------- MODULE KeychainKey ----------------------------
EXTENDS Naturals, FiniteSets

CONSTANTS Bug, Callers, MaxKey, MaxLocks, MaxAsks, MaxLaunches, MaxOutside

\* `KeychainKeySource`: how Deck gets the key of the history from the Keychain. Every step is one call to the Keychain or one
\* change of the memory, and everything else may happen between two steps: other callers, the screen locks, the person answers
\* or does not, removes items by hand, quits or force quits Deck, and an older Deck runs in between.
\*
\* macOS asks the person before it hands out an item that a build of another team made, and never lets this team remove one. It may
\* also keep an item of this team, which a Deck in another folder made. It never asks for the attributes of an item, nor for an item that this team made.
\*
\* Bug = "none"               : this version
\* Bug = "forgets-refusal"    : asks again after a refusal, as in 1.4.9
\* Bug = "main-reads"         : the main thread asks the Keychain itself, as in 1.4.9
\* Bug = "capture-waits"      : recording a copy waits for the answer of the person
\* Bug = "two-readers"        : readings do not wait for each other
\* Bug = "no-copy"            : keeps no copy, so that "Allow" lasts until the screen locks
\* Bug = "trusts-copy"        : does not compare the copy with its original
\* Bug = "trusts-removal"     : takes the original for removed when macOS kept it, as 1.4.9
\* Bug = "ignores-copy"       : makes a new key when only the original is gone
\* Bug = "new-key-on-failure" : takes an item that it may not read for a missing one
\* Bug = "replaces-original"  : makes the original anew instead of a copy
\* Bug = "never-reads-back"   : encrypts the history without a look whether the Keychain still has the key
\* Bug = "keeps-after-lock"   : keeps what a reading found that began before the screen locked

None == [key |-> 0, stamp |-> 0, isOurs |-> TRUE]

VARIABLES
    original, copy,   \* The items. The copy has the stamp of its original.
    sealed,           \* The key that the history is encrypted with, or 0
    isLost,           \* The person removed the last item with that key
    isAlive, key, isRefused, generation,        \* The process and its memory
    step, local,      \* Where each caller is, and what it knows
    main,             \* The main thread, "free" or "blocked"
    capture,          \* Recording a copy that has a hidden message: "none", "waiting" or "done"
    nextKey, nextStamp, locks, asks, launches, outside,             \* Bounds
    denied,           \* The person refused and has not wanted to be asked since
    allowed,          \* Stamps of originals that the person let Deck read, and Deck came to keep a copy
    keyGeneration,    \* When the reading began that found the key in the memory
    wrongKey,         \* A reading ended with another key than the one of the history
    violations        \* What must never happen

vars == <<original, copy, sealed, isLost, isAlive, key, isRefused, generation, step, local, main, capture, nextKey, nextStamp,
          locks, asks, launches, outside, denied, allowed, keyGeneration, wrongKey, violations>>

items == <<original, copy>>
memory == <<isAlive, key, isRefused, generation, keyGeneration, wrongKey>>
bounds == <<nextKey, nextStamp, locks, asks, launches, outside>>
ghosts == <<denied, allowed, violations>>

Fresh == [creating |-> FALSE, generation |-> 0, stamp |-> 0, key |-> 0, attempt |-> 1, result |-> "none"]
Steps == {"idle", "queued", "stamp", "copy", "original", "asking", "save", "copyOnly", "add", "removed", "done"}
Running == {"stamp", "copy", "original", "asking", "save", "copyOnly", "add", "removed"}
IsReading(c) == step[c] \in Running

Init ==
    \* Every history that a person can come with: no key, one of this team, or one that an older Deck made with the other team.
    /\ \E isOurs \in BOOLEAN, has \in BOOLEAN, isSealed \in BOOLEAN :
        /\ original = IF has THEN [key |-> 1, stamp |-> 1, isOurs |-> isOurs] ELSE None
        /\ sealed = IF has /\ isSealed THEN 1 ELSE 0
    /\ copy = None
    /\ isLost = FALSE
    /\ isAlive = TRUE /\ key = 0 /\ isRefused = FALSE /\ generation = 1 /\ keyGeneration = 1 /\ wrongKey = FALSE
    /\ step = [c \in Callers |-> "idle"] /\ local = [c \in Callers |-> Fresh]
    /\ main = "free" /\ capture = "none"
    /\ nextKey = 2 /\ nextStamp = 2 /\ locks = 0 /\ asks = 0 /\ launches = 0 /\ outside = 0
    /\ denied = FALSE /\ allowed = {} /\ violations = {}

Go(c, s) == step' = [step EXCEPT ![c] = s]
Set(c, l) == local' = [local EXCEPT ![c] = l]

----------------------------------------------------------------------------
\* A caller

Call(c) ==
    /\ isAlive /\ step[c] = "idle"
    \* Whatever writes may want a new key, also into an encrypted history.
    /\ \E creating \in BOOLEAN :
        /\ IF key # 0 \/ isRefused
           THEN /\ Go(c, "done")
                /\ Set(c, [Fresh EXCEPT !.creating = creating, !.key = key, !.result = IF key # 0 THEN "key" ELSE "refused"])
           ELSE /\ Go(c, "queued") /\ Set(c, [Fresh EXCEPT !.creating = creating])
    /\ UNCHANGED <<items, sealed, isLost, memory, main, capture, bounds, ghosts>>

\* The end of a turn: the reading and the memory change in one step.
Finish(c, found, result) ==
    /\ Go(c, "done")
    /\ Set(c, [local[c] EXCEPT !.key = found, !.result = result])
    /\ IF result = "key" /\ (local[c].generation = generation \/ Bug = "keeps-after-lock")
       THEN key' = found /\ keyGeneration' = local[c].generation
       ELSE UNCHANGED <<key, keyGeneration>>
    /\ isRefused' = (isRefused \/ (result = "refused" /\ Bug # "forgets-refusal"))
    /\ wrongKey' = (wrongKey \/ (result = "key" /\ sealed # 0 /\ ~isLost /\ found # sealed))
    /\ UNCHANGED <<isAlive, generation>>

Begin(c) ==
    /\ step[c] = "queued"
    /\ Bug = "two-readers" \/ \A other \in Callers : ~IsReading(other)
    /\ IF key # 0 THEN Finish(c, key, "key")
       ELSE IF isRefused THEN Finish(c, 0, "refused")
       ELSE Go(c, "stamp") /\ Set(c, [local[c] EXCEPT !.generation = generation]) /\ UNCHANGED memory
    /\ UNCHANGED <<items, sealed, isLost, main, capture, bounds, ghosts>>

ReadStamp(c) ==
    /\ step[c] = "stamp"
    /\ IF original = None THEN Go(c, "copyOnly") /\ UNCHANGED local
       ELSE Go(c, "copy") /\ Set(c, [local[c] EXCEPT !.stamp = original.stamp])
    /\ UNCHANGED <<items, sealed, isLost, memory, main, capture, bounds, ghosts>>

ReadCopy(c) ==
    /\ step[c] = "copy"
    /\ IF copy # None /\ (copy.stamp = local[c].stamp \/ Bug = "trusts-copy")
       THEN Finish(c, copy.key, "key")
       ELSE Go(c, "original") /\ UNCHANGED <<local, memory>>
    /\ UNCHANGED <<items, sealed, isLost, main, capture, bounds, ghosts>>

Again(c) ==
    IF local[c].attempt = 1
    THEN Go(c, "stamp") /\ Set(c, [local[c] EXCEPT !.attempt = 2, !.key = 0]) /\ UNCHANGED memory
    ELSE Finish(c, 0, "unavailable")

ReadOriginal(c) ==
    /\ step[c] = "original"
    /\ \/ /\ original = None
          /\ Again(c) /\ UNCHANGED ghosts
       \/ /\ original # None /\ original.isOurs
          /\ Go(c, "save") /\ Set(c, [local[c] EXCEPT !.key = original.key]) /\ UNCHANGED <<memory, ghosts>>
       \/ /\ original # None /\ ~original.isOurs
          /\ Go(c, "asking") /\ UNCHANGED <<local, memory>>
          /\ violations' = violations
                \cup (IF denied THEN {"asks after a refusal"} ELSE {})
                \cup (IF original.stamp \in allowed THEN {"asks for what was allowed"} ELSE {})
          /\ UNCHANGED <<denied, allowed>>
    /\ UNCHANGED <<items, sealed, isLost, main, capture, bounds>>

\* "Allow" and "Always Allow". The second one makes the item count as ours.
Allow(c) ==
    /\ step[c] = "asking" /\ original # None
    /\ Go(c, "save") /\ Set(c, [local[c] EXCEPT !.key = original.key])
    /\ \E always \in BOOLEAN : original' = [original EXCEPT !.isOurs = @ \/ always]
    /\ UNCHANGED <<copy, sealed, isLost, memory, main, capture, bounds, ghosts>>

Deny(c) ==
    /\ step[c] = "asking"
    /\ IF Bug = "new-key-on-failure" /\ nextKey <= MaxKey
       THEN Go(c, "removed") /\ Set(c, [local[c] EXCEPT !.key = 0]) /\ UNCHANGED memory
       ELSE Finish(c, 0, "refused")
    /\ denied' = TRUE
    /\ UNCHANGED <<items, sealed, isLost, main, capture, bounds, allowed, violations>>

Save(c) ==
    /\ step[c] = "save"
    /\ allowed' = allowed \cup {local[c].stamp}
    /\ CASE Bug = "no-copy" -> UNCHANGED items /\ Finish(c, local[c].key, "key")
         [] Bug = "replaces-original" -> original' = None /\ UNCHANGED copy /\ Go(c, "removed") /\ UNCHANGED <<local, memory>>
         [] OTHER -> /\ copy' = [key |-> local[c].key, stamp |-> local[c].stamp, isOurs |-> TRUE]
                     /\ UNCHANGED original /\ Finish(c, local[c].key, "key")
    /\ UNCHANGED <<sealed, isLost, main, capture, bounds, denied, violations>>

\* Only in versions with a bug: the original was removed to make it anew.
AddAnew(c) ==
    /\ step[c] = "removed" /\ nextStamp <= MaxKey
    /\ LET k == IF local[c].key = 0 THEN nextKey ELSE local[c].key IN
        /\ original' = [key |-> k, stamp |-> nextStamp, isOurs |-> TRUE]
        /\ nextKey' = IF local[c].key = 0 THEN nextKey + 1 ELSE nextKey
        /\ nextStamp' = nextStamp + 1
        /\ Finish(c, k, "key")
    /\ UNCHANGED <<copy, sealed, isLost, main, capture, locks, asks, launches, outside, ghosts>>

ReadCopyOnly(c) ==
    /\ step[c] = "copyOnly"
    /\ IF copy # None /\ Bug # "ignores-copy"
       THEN Go(c, "add") /\ Set(c, [local[c] EXCEPT !.key = copy.key]) /\ UNCHANGED <<memory, nextKey>>
       ELSE IF local[c].creating /\ nextKey <= MaxKey
       THEN Go(c, "add") /\ Set(c, [local[c] EXCEPT !.key = nextKey]) /\ nextKey' = nextKey + 1 /\ UNCHANGED memory
       ELSE Finish(c, 0, "missing") /\ UNCHANGED nextKey
    /\ UNCHANGED <<items, sealed, isLost, main, capture, nextStamp, locks, asks, launches, outside, ghosts>>

Add(c) ==
    /\ step[c] = "add"
    /\ IF original # None THEN Again(c) /\ UNCHANGED <<original, nextStamp>>
       ELSE /\ nextStamp <= MaxKey
            /\ original' = [key |-> local[c].key, stamp |-> nextStamp, isOurs |-> TRUE]
            /\ nextStamp' = nextStamp + 1
            /\ Finish(c, local[c].key, "key")
    /\ UNCHANGED <<copy, sealed, isLost, main, capture, nextKey, locks, asks, launches, outside, ghosts>>

Reading(c) ==
    \/ Begin(c) \/ ReadStamp(c) \/ ReadCopy(c) \/ ReadOriginal(c) \/ Save(c) \/ AddAnew(c) \/ ReadCopyOnly(c) \/ Add(c)

\* What the caller does with the answer: it only reads, or the history is encrypted from here on. Before the plain history goes,
\* the key is read from the Keychain once more.
Use(c) ==
    /\ step[c] = "done" /\ isAlive
    /\ IF local[c].result = "key" /\ local[c].creating /\ sealed = 0 /\ ~isLost
          /\ (original.key = local[c].key \/ (Bug = "never-reads-back" /\ copy.key = local[c].key))
       THEN sealed' \in {0, local[c].key}
       ELSE UNCHANGED sealed
    /\ Go(c, "idle") /\ Set(c, Fresh)
    /\ UNCHANGED <<items, isLost, memory, main, capture, bounds, ghosts>>

----------------------------------------------------------------------------
\* Everything else in Deck

\* The main thread takes the key from the memory in one step, whatever the readings do. With the bug it reads by itself.
MainUsesKey ==
    /\ isAlive /\ main = "free"
    /\ main' = IF Bug = "main-reads" /\ key = 0 /\ original # None /\ ~original.isOurs THEN "blocked" ELSE "free"
    /\ UNCHANGED <<items, sealed, isLost, memory, step, local, capture, bounds, ghosts>>

CaptureBegins ==
    /\ isAlive /\ capture = "none" /\ capture' = "waiting"
    /\ UNCHANGED <<items, sealed, isLost, memory, step, local, main, bounds, ghosts>>

\* It goes on with the key, when the time is up, or when nobody reads for it.
CaptureEnds ==
    /\ isAlive /\ capture = "waiting"
    /\ Bug = "capture-waits" => \A c \in Callers : step[c] # "asking"
    /\ capture' = "done"
    /\ UNCHANGED <<items, sealed, isLost, memory, step, local, main, bounds, ghosts>>

ScreenLocks ==
    /\ isAlive /\ locks < MaxLocks /\ locks' = locks + 1
    /\ key' = 0 /\ generation' = generation + 1 /\ UNCHANGED <<isAlive, isRefused, keyGeneration, wrongKey>>
    /\ UNCHANGED <<items, sealed, isLost, step, local, main, capture, nextKey, nextStamp, asks, launches, outside, ghosts>>

AskAgain ==
    /\ isAlive /\ asks < MaxAsks /\ asks' = asks + 1
    /\ isRefused' = FALSE /\ denied' = FALSE /\ UNCHANGED <<isAlive, key, generation, keyGeneration, wrongKey>>
    /\ UNCHANGED <<items, sealed, isLost, step, local, main, capture, nextKey, nextStamp, locks, launches, outside, allowed, violations>>

\* Encryption is turned off. The history is plain before the key goes, in the turn of a reading. An original that macOS keeps
\* stays the key, with its copy: an older Deck would go on with it.
TurnOff ==
    /\ isAlive /\ sealed # 0 /\ key = sealed /\ outside < MaxOutside /\ outside' = outside + 1
    /\ \A c \in Callers : ~IsReading(c)
    /\ sealed' = 0 /\ original' \in IF original.isOurs THEN {None, original} ELSE {original}
    /\ copy' = IF original' = None \/ Bug = "trusts-removal" THEN None ELSE copy
    /\ key' = 0 /\ generation' = generation + 1 /\ UNCHANGED <<isAlive, isRefused, keyGeneration, wrongKey>>
    /\ UNCHANGED <<isLost, step, local, main, capture, nextKey, nextStamp, locks, asks, launches, ghosts>>

\* Also a crash, at any step of a reading. An open question goes away with the process.
Quits ==
    /\ isAlive /\ launches < MaxLaunches /\ launches' = launches + 1
    /\ isAlive' = FALSE /\ key' = 0 /\ isRefused' = FALSE /\ generation' = generation + 1 /\ UNCHANGED <<keyGeneration, wrongKey>>
    /\ step' = [c \in Callers |-> "idle"] /\ local' = [c \in Callers |-> Fresh]
    /\ main' = "free" /\ capture' = "none" /\ denied' = FALSE
    /\ UNCHANGED <<items, sealed, isLost, nextKey, nextStamp, locks, asks, outside, allowed, violations>>

Launches ==
    /\ ~isAlive /\ isAlive' = TRUE /\ UNCHANGED <<key, isRefused, generation, keyGeneration, wrongKey>>
    /\ UNCHANGED <<items, sealed, isLost, step, local, main, capture, bounds, ghosts>>

\* An older Deck knows only the original. It turns encryption off and on: the key is another one, with another stamp.
OlderDeckMakesNewKey ==
    /\ ~isAlive /\ outside < MaxOutside /\ outside' = outside + 1
    /\ nextKey <= MaxKey /\ nextStamp <= MaxKey /\ nextKey' = nextKey + 1 /\ nextStamp' = nextStamp + 1
    /\ \E isOurs \in BOOLEAN : original' = [key |-> nextKey, stamp |-> nextStamp, isOurs |-> isOurs]
    /\ sealed' \in {0, nextKey} /\ isLost' = FALSE
    /\ UNCHANGED <<copy, memory, step, local, main, capture, locks, asks, launches, ghosts>>

OlderDeckTurnsOff ==
    /\ ~isAlive /\ outside < MaxOutside /\ outside' = outside + 1
    /\ original' = None /\ sealed' = 0 /\ isLost' = FALSE
    /\ UNCHANGED <<copy, memory, step, local, main, capture, nextKey, nextStamp, locks, asks, launches, ghosts>>

\* Another process makes a key while this one looks for it.
OtherProcessAdds ==
    /\ isAlive /\ key = 0 /\ sealed = 0 /\ original = None /\ outside < MaxOutside /\ outside' = outside + 1
    /\ nextKey <= MaxKey /\ nextStamp <= MaxKey /\ nextKey' = nextKey + 1 /\ nextStamp' = nextStamp + 1
    /\ \E isOurs \in BOOLEAN : original' = [key |-> nextKey, stamp |-> nextStamp, isOurs |-> isOurs]
    /\ UNCHANGED <<copy, sealed, isLost, memory, step, local, main, capture, locks, asks, launches, ghosts>>

\* In Keychain Access.
RemovesByHand ==
    /\ outside < MaxOutside /\ outside' = outside + 1
    /\ \/ original # None /\ original' = None /\ UNCHANGED copy
       \/ copy # None /\ copy' = None /\ UNCHANGED original
    /\ isLost' = (isLost \/ (sealed # 0 /\ original'.key # sealed /\ copy'.key # sealed))
    /\ allowed' = IF copy' = None THEN {} ELSE allowed
    /\ UNCHANGED <<sealed, memory, step, local, main, capture, nextKey, nextStamp, locks, asks, launches, denied, violations>>

Next ==
    \/ \E c \in Callers : Call(c) \/ Reading(c) \/ Allow(c) \/ Deny(c) \/ Use(c)
    \/ MainUsesKey \/ CaptureBegins \/ CaptureEnds \/ ScreenLocks \/ AskAgain \/ TurnOff \/ Quits \/ Launches
    \/ OlderDeckMakesNewKey \/ OlderDeckTurnsOff \/ OtherProcessAdds \/ RemovesByHand

\* Deck goes on. The person need not answer.
Spec == Init /\ [][Next]_vars /\ (\A c \in Callers : WF_vars(Reading(c))) /\ WF_vars(CaptureEnds)
SpecWithAnswers == Spec /\ \A c \in Callers : WF_vars(Allow(c) \/ Deny(c))

----------------------------------------------------------------------------
Keeps(k) == original.key = k \/ copy.key = k

Invariant ==
    /\ violations = {} /\ ~wrongKey
    /\ Cardinality({c \in Callers : step[c] = "asking"}) <= 1
    /\ main = "free"
    \* The key is never lost, but by the hand of the person.
    /\ sealed # 0 /\ ~isLost => Keeps(sealed)
    \* The memory has the right key, and none from before the screen locked.
    /\ key # 0 /\ sealed # 0 /\ ~isLost => key = sealed
    /\ key # 0 => keyGeneration = generation

\* Recording goes on, also while a question stays open for good.
CaptureGoesOn == [](capture = "waiting" => <>(capture # "waiting"))
\* Who waits for the key gets an answer once the person answers, unless the original keeps being asked about after they removed it.
CallersGoOn == \A c \in Callers : [](step[c] = "queued" => <>(step[c] \in {"done", "idle"} \/ original = None))
=============================================================================
