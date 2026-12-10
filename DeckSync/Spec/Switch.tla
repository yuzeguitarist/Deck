-------------------------------- MODULE Switch --------------------------------
(***************************************************************************)
(* How the key of a person's iCloud is replaced. Vault.tla has how the     *)
(* first one comes about. In the automatic mode the key is in iCloud       *)
(* Keychain. In the other one it goes from device to device directly, so   *)
(* the one that was in the keychain cannot stay: there is a new key, and   *)
(* everything is sealed again.                                             *)
(*                                                                         *)
(* Every key has zones of its own. The claim is one record that says which *)
(* key counts, in which mode, and which keys still have zones. It changes  *)
(* only if nobody else has changed it. Every action names the Swift code   *)
(* that takes the same step.                                               *)
(*                                                                         *)
(* Somebody else may be in the iCloud account. They can write any claim and *)
(* any key into iCloud and its keychain, and know every key that was ever   *)
(* there. So a claim that replaces another one has a proof that only        *)
(* somebody with the replaced key can make, and a device follows a claim    *)
(* only over such proofs.                                                   *)
(***************************************************************************)
EXTENDS Integers, FiniteSets, TLC

CONSTANTS
    Devices,
    Clips,
    MaxKeys,        \* how many keys there can be. The first is key 1.
    Crashes,
    Chooses,        \* TRUE: the person leaves devices out when they change the mode
    Forgeries,      \* how often somebody else writes the claim
    Bug             \* "none", or the name of a mistake that must be found

Keys == 1..MaxKeys
NoKey == 0
Foreign == MaxKeys + 1      \* a key that somebody else made
None == [key |-> NoKey, mode |-> "none", guests |-> {}]

VARIABLES
    claim,          \* the record: key, mode, old keys that still have zones, and its version
    zone,           \* zone[k]: the clips in the zones of key k
    chain,          \* keys in iCloud Keychain
    was,            \* ghost: keys that were ever in iCloud Keychain
    has,            \* has[d]: keys that device d has
    docs,           \* docs[d]: clips that it has
    clean,          \* clean[d]: clips that it has saved or read in the zones of the key it uses
    uses,           \* uses[d]: the key that it seals with, or NoKey
    seen,           \* seen[d]: the version of the claim that it checked a short while ago, or 0
    final,          \* final[d]: old keys whose zones it has read for the last time
    asks,           \* asks[d]: what the person wants and is not done: key and mode, or None
    guests,         \* guests[d]: devices that d gives the key to, from when it got it
    out,            \* ghost: devices that the person left out and that have not joined with a code since
    trusts,         \* trusts[d]: the claim that d follows: key, mode and number. Only with Forgeries.
    proofs,         \* proofs that devices have made: which claim followed which
    records,        \* claims that devices have written. Somebody else can write them again.
    paired,         \* ghost: paired[d]: the last key that d has followed in the paired mode
    forged,
    made,           \* how many keys were ever made
    crashes

people == <<guests, out>>
trust == <<trusts, proofs, records, paired, forged>>
vars == <<claim, zone, chain, was, has, docs, clean, uses, seen, final, asks, guests, out, made, crashes, trust>>

Init ==
    /\ claim = [key |-> 1, mode |-> "automatic", old |-> {}, version |-> 1, number |-> 1, sealed |-> TRUE]
    /\ zone = [k \in Keys \cup {Foreign} |-> {}]
    /\ chain = {1}
    /\ was = {1}
    /\ has = [d \in Devices |-> {1}]
    /\ docs = [d \in Devices |-> {}]
    /\ clean = [d \in Devices |-> {}]
    /\ uses = [d \in Devices |-> 1]
    /\ seen = [d \in Devices |-> 1]
    /\ final = [d \in Devices |-> {}]
    /\ asks = [d \in Devices |-> None]
    /\ guests = [d \in Devices |-> {}]
    /\ out = {}
    /\ trusts = [d \in Devices |-> [key |-> 1, mode |-> "automatic", number |-> 1]]
    /\ proofs = {}
    /\ records = IF Forgeries = 0 THEN {} ELSE {claim}
    /\ paired = [d \in Devices |-> NoKey]
    /\ forged = 0
    /\ made = 1
    /\ crashes = 0

(* What somebody else knows who is in the iCloud account. *)
Theirs == was \cup {Foreign}

------------------------------------------------------------------------------
Copy(d, c) ==
    /\ \A e \in Devices : c \notin docs[e]
    /\ \A k \in Keys : c \notin zone[k]
    /\ docs' = [docs EXCEPT ![d] = @ \cup {c}]
    /\ UNCHANGED <<claim, zone, chain, was, has, clean, uses, seen, final, asks, made, crashes, people, trust>>

(* The claims that a device can get to from the one that it follows. Each   *)
(* step has a proof under the key before it, which the device checks with   *)
(* that key. Who has the key can make any proof.                            *)
RECURSIVE Follows(_, _)
Follows(d, t) ==
    {t} \cup UNION {Follows(d, [key |-> p.to, mode |-> p.toMode, number |-> p.number]) :
        p \in {q \in proofs : q.from = t.key /\ q.fromMode = t.mode /\ q.number > t.number /\ q.number <= claim.number /\ t.key \in has[d]}}

Leads(d) ==
    \/ Bug = "no-proofs"
    \/ /\ claim.number >= trusts[d].number
       /\ claim.key \in has[d] => claim.sealed
       /\ \E t \in Follows(d, trusts[d]) :
            \/ t.key = claim.key /\ t.mode = claim.mode
            \/ t.key \in Theirs /\ t.number < claim.number

(* CloudLink.verify and Vault.check. With another key nothing counts as     *)
(* saved any more: Replica.adopt. A claim without proofs changes nothing,   *)
(* and the device does not write.                                           *)
Check(d) ==
    /\ seen[d] # claim.version
    /\ IF Forgeries = 0 \/ Leads(d)
       THEN LET key == IF claim.key \in has[d] THEN claim.key ELSE NoKey
            IN  /\ seen' = [seen EXCEPT ![d] = claim.version]
                /\ uses' = [uses EXCEPT ![d] = key]
                /\ clean' = [clean EXCEPT ![d] = IF key = uses[d] THEN @ ELSE {}]
                /\ IF Forgeries = 0 THEN UNCHANGED <<trusts, paired>>
                   ELSE /\ trusts' = [trusts EXCEPT ![d] = [key |-> claim.key, mode |-> claim.mode, number |-> claim.number]]
                        /\ paired' = [paired EXCEPT ![d] = IF claim.mode = "paired" THEN claim.key ELSE @]
       ELSE /\ seen' = [seen EXCEPT ![d] = 0]
            /\ UNCHANGED <<uses, clean, trusts, paired>>
    /\ UNCHANGED <<claim, zone, chain, was, has, docs, final, asks, made, crashes, people, proofs, records, forged>>

(* A device that has not checked for a while does it before it writes. *)
Forget(d) ==
    /\ seen[d] # 0
    /\ seen[d] # claim.version
    /\ seen' = [seen EXCEPT ![d] = 0]
    /\ UNCHANGED <<claim, zone, chain, was, has, docs, clean, uses, final, asks, made, crashes, people, trust>>

(* A zone that was deleted is not made again by a device that still uses   *)
(* its key.                                                                *)
Upload(d, c) ==
    /\ seen[d] # 0
    /\ uses[d] # NoKey
    /\ uses[d] \in {claim.key} \cup claim.old
    /\ c \in docs[d] \ clean[d]
    /\ zone' = [zone EXCEPT ![uses[d]] = @ \cup {c}]
    /\ clean' = [clean EXCEPT ![d] = @ \cup {c}]
    /\ UNCHANGED <<claim, chain, was, has, docs, uses, seen, final, asks, made, crashes, people, trust>>

Download(d) ==
    /\ uses[d] # NoKey
    /\ ~(zone[uses[d]] \subseteq clean[d])
    /\ docs' = [docs EXCEPT ![d] = @ \cup zone[uses[d]]]
    /\ clean' = [clean EXCEPT ![d] = @ \cup zone[uses[d]]]
    /\ UNCHANGED <<claim, zone, chain, was, has, uses, seen, final, asks, made, crashes, people, trust>>

(* VaultMover.read: what is still in the zones of an older key. *)
ReadOld(d, k) ==
    /\ k \in claim.old
    /\ k \in has[d]
    /\ ~(zone[k] \subseteq docs[d])
    /\ docs' = [docs EXCEPT ![d] = @ \cup zone[k]]
    /\ UNCHANGED <<claim, zone, chain, was, has, clean, uses, seen, final, asks, made, crashes, people, trust>>

------------------------------------------------------------------------------
(* The person chooses the other mode: CloudLink.setMode. The wish is stored *)
(* with the new key, which is on this device before it counts, and with    *)
(* those who may have it. Who is met later is not among them.              *)
AskForPairing(d) ==
    /\ asks[d] = None
    /\ uses[d] # NoKey
    /\ seen[d] = claim.version
    /\ claim.mode = "automatic"
    /\ \E without \in (IF Chooses THEN SUBSET (Devices \ {d}) ELSE {{}}) :
        IF Bug = "keep-key"
        THEN /\ asks' = [asks EXCEPT ![d] = [key |-> claim.key, mode |-> "paired", guests |-> Devices \ without]]
             /\ UNCHANGED <<has, made>>
        ELSE /\ made < MaxKeys
             /\ made' = made + 1
             /\ asks' = [asks EXCEPT ![d] = [key |-> made + 1, mode |-> "paired", guests |-> Devices \ without]]
             /\ has' = IF Bug = "claim-first" THEN has ELSE [has EXCEPT ![d] = @ \cup {made + 1}]
    /\ UNCHANGED <<claim, zone, chain, was, docs, clean, uses, seen, final, crashes, people, trust>>

(* The key goes into the keychain before the claim says that it is there. *)
AskForAutomatic(d) ==
    /\ asks[d] = None
    /\ uses[d] # NoKey
    /\ seen[d] = claim.version
    /\ claim.mode = "paired"
    /\ asks' = [asks EXCEPT ![d] = [key |-> claim.key, mode |-> "automatic", guests |-> {}]]
    /\ chain' = chain \cup {claim.key}
    /\ was' = was \cup {claim.key}
    /\ UNCHANGED <<claim, zone, has, docs, clean, uses, seen, final, made, crashes, people, trust>>

(* VaultSwitch.claim. The record changes only if it is the one that was read. *)
Swap(d) ==
    /\ asks[d] # None
    /\ seen[d] # 0
    /\ seen[d] = claim.version \/ Bug = "overwrite"
    /\ claim.mode # asks[d].mode \/ Bug = "overwrite"
    /\ asks[d].mode = "automatic" => asks[d].key = claim.key
    /\ claim' = [key |-> asks[d].key, mode |-> asks[d].mode, version |-> claim.version + 1, number |-> claim.number + 1, sealed |-> TRUE,
                 old |-> IF asks[d].key = claim.key THEN claim.old
                         ELSE IF Bug = "overwrite" /\ seen[d] # claim.version THEN {1}
                         ELSE claim.old \cup {claim.key}]
    /\ asks' = [asks EXCEPT ![d] = None]
    /\ seen' = [seen EXCEPT ![d] = 0]
    /\ guests' = [guests EXCEPT ![d] = IF asks[d].mode = "paired" THEN asks[d].guests ELSE {}]
    /\ out' = IF asks[d].mode = "paired" THEN Devices \ asks[d].guests ELSE {}
    /\ IF Forgeries = 0 THEN UNCHANGED <<proofs, records>>
       ELSE /\ proofs' = proofs \cup {[from |-> claim.key, fromMode |-> claim.mode, to |-> asks[d].key, toMode |-> asks[d].mode, number |-> claim.number + 1]}
            /\ records' = records \cup {claim'}
    /\ UNCHANGED <<zone, chain, was, has, docs, clean, uses, final, made, crashes, trusts, paired, forged>>

(* Somebody else was faster with the same wish, or the key to put into the *)
(* keychain does not count any more.                                       *)
Drop(d) ==
    /\ asks[d] # None
    /\ seen[d] = claim.version
    /\ \/ claim.mode = asks[d].mode
       \/ asks[d].mode = "automatic" /\ asks[d].key # claim.key
    /\ asks' = [asks EXCEPT ![d] = None]
    /\ UNCHANGED <<claim, zone, chain, was, has, docs, clean, uses, seen, final, made, crashes, people, trust>>

------------------------------------------------------------------------------
(* iCloud Keychain brings its keys to all devices of the account. *)
ChainDown(d) ==
    /\ ~(chain \subseteq has[d])
    /\ has' = [has EXCEPT ![d] = @ \cup chain]
    /\ seen' = [seen EXCEPT ![d] = 0]
    /\ UNCHANGED <<claim, zone, chain, was, docs, clean, uses, final, asks, made, crashes, people, trust>>

(* NearbyLink, over a connection with a device that is among the guests. It *)
(* hears who the others are, so that it gives the key to nobody else.      *)
Hand(d, e) ==
    /\ Bug # "nobody-hands"
    /\ claim.mode = "paired"
    /\ uses[d] = claim.key
    /\ claim.key \notin has[e]
    /\ e \in guests[d] \/ Bug = "known-is-enough"
    /\ has' = [has EXCEPT ![e] = @ \cup {claim.key}]
    /\ seen' = [seen EXCEPT ![e] = 0]
    /\ guests' = [guests EXCEPT ![e] = IF Bug = "guests-of-its-own" THEN Devices ELSE guests[d]]
    /\ UNCHANGED <<claim, zone, chain, was, docs, clean, uses, final, asks, out, made, crashes, trust>>

(* The person lets a device join with a code: NearbyLink.host. *)
Join(d, e) ==
    /\ claim.mode = "paired"
    /\ uses[d] = claim.key
    /\ e \in out
    /\ claim.key \notin has[e]
    /\ guests' = [guests EXCEPT ![d] = @ \cup {e}]
    /\ out' = out \ {e}
    /\ UNCHANGED <<claim, zone, chain, was, has, docs, clean, uses, seen, final, asks, made, crashes, trust>>

(* VaultMover.finish. Nobody writes into these zones any more: who still    *)
(* uses the key has not checked the claim for longer than one may without  *)
(* it. Only now the zones are read for the last time.                      *)
ReadLast(d, k) ==
    /\ k \in claim.old
    /\ k \in has[d]
    /\ k \notin final[d]
    /\ seen[d] = claim.version
    /\ \/ Bug = "retire-early"
       \/ \A e \in Devices : seen[e] \in {0, claim.version}
    /\ docs' = IF Bug = "retire-unread" THEN docs ELSE [docs EXCEPT ![d] = @ \cup zone[k]]
    /\ final' = [final EXCEPT ![d] = @ \cup {k}]
    /\ UNCHANGED <<claim, zone, chain, was, has, clean, uses, seen, asks, made, crashes, people, trust>>

(* Everything that the device has is in the new zones. *)
Retire(d, k) ==
    /\ k \in claim.old
    /\ k \in final[d]
    /\ seen[d] = claim.version
    /\ uses[d] = claim.key
    /\ docs[d] \subseteq clean[d]
    /\ zone' = [zone EXCEPT ![k] = {}]
    /\ claim' = [claim EXCEPT !.old = @ \ {k}, !.version = @ + 1, !.number = @ + 1]
    /\ records' = IF Forgeries = 0 THEN records ELSE records \cup {claim'}
    /\ chain' = chain \ {k}
    /\ seen' = [seen EXCEPT ![d] = claim.version + 1]
    /\ UNCHANGED <<was, has, docs, clean, uses, final, asks, made, crashes, people, trusts, proofs, paired, forged>>

(* Somebody else is in the account. They write a claim of their own with a  *)
(* seal, if they have the key, or one that was there before. Their key is   *)
(* in the keychain.                                                         *)
Forge ==
    /\ forged < Forgeries
    /\ forged' = forged + 1
    /\ \/ \E k \in Keys \cup {Foreign}, m \in {"automatic", "paired"}, n \in 1..(claim.number + 1) :
            claim' = [key |-> k, mode |-> m, old |-> {}, version |-> claim.version + 1, number |-> n, sealed |-> k \in Theirs]
       \/ \E r \in records : claim' = [r EXCEPT !.version = claim.version + 1]
    /\ chain' = chain \cup {Foreign}
    /\ was' = was \cup {Foreign}
    /\ UNCHANGED <<zone, has, docs, clean, uses, seen, final, asks, made, crashes, people, trusts, proofs, records, paired>>

(* Vault.isBelieved: another device gives the key that counts directly.     *)
(* Without proofs a device that follows a paired key believes it only over  *)
(* a connection under that key, which only a device uses that has followed  *)
(* it too. To know the other device is not enough, and neither is that it   *)
(* was given the key: it may have been led astray with an old one.          *)
Believe(d, e) ==
    /\ Forgeries > 0
    /\ d # e
    /\ seen[d] = claim.version
    /\ uses[d] = claim.key
    /\ claim.sealed
    /\ trusts[e].key \in has[e]
    /\ trusts[e].mode = "paired"
    /\ \/ trusts[e].key = paired[d]
       \/ Bug = "given-is-believed" /\ trusts[e].key \in has[d]
       \/ Bug = "known-is-believed" /\ d \in guests[e]
    /\ ~Leads(e)
    /\ has' = [has EXCEPT ![e] = @ \cup {claim.key}]
    /\ trusts' = [trusts EXCEPT ![e] = [key |-> claim.key, mode |-> claim.mode, number |-> claim.number]]
    /\ paired' = [paired EXCEPT ![e] = IF claim.mode = "paired" THEN claim.key ELSE @]
    /\ seen' = [seen EXCEPT ![e] = 0]
    /\ UNCHANGED <<claim, zone, chain, was, docs, clean, uses, final, asks, made, crashes, people, proofs, records, forged>>

(* The app ends. What is stored stays. *)
Crash(d) ==
    /\ crashes < Crashes
    /\ crashes' = crashes + 1
    /\ seen' = [seen EXCEPT ![d] = 0]
    /\ asks' = [asks EXCEPT ![d] = IF Bug = "claim-first" /\ @.key \notin has[d] THEN None ELSE @]
    /\ final' = [final EXCEPT ![d] = {}]
    /\ UNCHANGED <<claim, zone, chain, was, has, docs, clean, uses, made, people, trust>>

Work(d) ==
    \/ Check(d) \/ Forget(d) \/ Download(d) \/ Swap(d) \/ Drop(d) \/ ChainDown(d)
    \/ \E c \in Clips : Upload(d, c)
    \/ \E k \in Keys : ReadOld(d, k) \/ ReadLast(d, k) \/ Retire(d, k)
    \/ \E e \in Devices : Hand(d, e) \/ Believe(d, e)

Next ==
    \/ Forge
    \/ \E d, e \in Devices : Join(d, e)
    \/ \E d \in Devices : Work(d) \/ AskForPairing(d) \/ AskForAutomatic(d) \/ Crash(d)
    \/ \E d \in Devices, c \in Clips : Copy(d, c)

Spec == Init /\ [][Next]_vars

(* As long as there is something to do, some device goes on. Nothing is     *)
(* assumed about which one, or with what.                                   *)
FairSpec == Spec /\ WF_vars(\E d \in Devices : Work(d))

------------------------------------------------------------------------------
(* A clip that a device has saved is where a device with the key that      *)
(* counts finds it, so the device can be lost.                             *)
Reachable == \A d \in Devices : clean[d] \subseteq UNION {zone[k] : k \in {claim.key} \cup claim.old}

(* The key that counts cannot be lost with an app that ends. *)
KeyIsHeld == \E d \in Devices : claim.key \in has[d]

(* In the paired mode the key was never in iCloud Keychain, except when    *)
(* somebody is about to put it there because the person wants it.          *)
NeverInTheKeychain ==
    (claim.mode = "paired" /\ claim.key \in was) => \E d \in Devices : asks[d].mode = "automatic"

(* A device that the person left out does not get the key by itself.        *)
OnlyGuests == claim.mode = "paired" /\ claim.key \notin was => \A d \in out : claim.key \notin has[d]

(* A device that has followed the paired mode never seals with a key that   *)
(* somebody else in the account knows, until the person puts the paired key *)
(* into the keychain themselves. It seals only while seen is not 0: Upload. *)
NotForOthers ==
    \A d \in Devices : paired[d] # NoKey /\ paired[d] \notin was /\ seen[d] # 0 => uses[d] \notin Theirs

(* Two devices never seal with different keys when both know what counts.  *)
OneKey == \A d, e \in Devices : (seen[d] = claim.version /\ seen[e] = claim.version /\ uses[d] # NoKey /\ uses[e] # NoKey) => uses[d] = uses[e]

(* In the end all devices use one key, have the same clips, and nothing    *)
(* is left of the old keys.                                                *)
Settles ==
    <>[](/\ claim.old = {}
         /\ \A d \in Devices : asks[d] = None /\ uses[d] = claim.key /\ docs[d] = zone[claim.key])

Symmetry == Permutations(Devices) \cup Permutations(Clips)

(* Enough for two changes of the mode and back, a forgery and what is cleared away. *)
FewVersions == claim.version <= 6
==============================================================================
