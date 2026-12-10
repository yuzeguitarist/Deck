-------------------------------- MODULE Vault --------------------------------
(***************************************************************************)
(* How several devices of one person come to one key without a server that *)
(* knows it. The key travels through iCloud Keychain, which is end-to-end   *)
(* encrypted and slow. Which key counts is decided in CloudKit by a record  *)
(* that only the first device can create. It names the key and does not     *)
(* contain it. Swift: VaultOpener.                                          *)
(***************************************************************************)
EXTENDS Naturals, FiniteSets, TLC

CONSTANTS
    Devices,
    Crashes,        \* how often an app ends in the middle
    Bug             \* "none", or the name of a mistake that must be found

NoKey == 0

VARIABLES
    chain,          \* chain[d]: keys in the keychain of device d
    cloudChain,     \* keys that iCloud Keychain has
    claim,          \* the record: the key that counts, or NoKey
    made,           \* made[d]: the key that d made in this run of the app and has not yet stored
    step,           \* step[d]: where device d is
    using,          \* using[d]: the key that d seals with
    sealed,         \* keys that records in the cloud were sealed with
    keys,           \* how many keys were ever made
    crashes

vars == <<chain, cloudChain, claim, made, step, using, sealed, keys, crashes>>

Init ==
    /\ chain = [d \in Devices |-> {}]
    /\ cloudChain = {}
    /\ claim = NoKey
    /\ made = [d \in Devices |-> NoKey]
    /\ step = [d \in Devices |-> "start"]
    /\ using = [d \in Devices |-> NoKey]
    /\ sealed = {}
    /\ keys = 0
    /\ crashes = 0

(* Ask the cloud first. Without an answer nothing is made. *)
Ask(d) ==
    /\ step[d] = "start"
    /\ step' = [step EXCEPT ![d] = IF claim = NoKey THEN "free" ELSE "taken"]
    /\ UNCHANGED <<chain, cloudChain, claim, made, using, sealed, keys, crashes>>

(* Nobody has claimed yet. A key that is already in the keychain is used   *)
(* again: it can be left over from a run that ended before the claim.      *)
Make(d) ==
    /\ step[d] = "free"
    /\ IF chain[d] # {} /\ Bug # "always-new"
       THEN /\ made' = [made EXCEPT ![d] = CHOOSE k \in chain[d] : \A l \in chain[d] : k <= l]
            /\ keys' = keys
       ELSE /\ made' = [made EXCEPT ![d] = keys + 1]
            /\ keys' = keys + 1
    /\ step' = [step EXCEPT ![d] = IF Bug = "claim-first" THEN "stored" ELSE "made"]
    /\ UNCHANGED <<chain, cloudChain, claim, using, sealed, crashes>>

Store(d) ==
    /\ step[d] = "made"
    /\ chain' = [chain EXCEPT ![d] = @ \cup {made[d]}]
    /\ step' = [step EXCEPT ![d] = "stored"]
    /\ UNCHANGED <<cloudChain, claim, made, using, sealed, keys, crashes>>

(* CloudKit creates a record only once. Whoever is second is told so. *)
Claim(d) ==
    /\ step[d] = "stored"
    /\ IF claim = NoKey
       THEN /\ claim' = made[d]
            /\ using' = [using EXCEPT ![d] = made[d]]
            /\ step' = [step EXCEPT ![d] = IF Bug = "claim-first" THEN "late-store" ELSE "ready"]
       ELSE /\ step' = [step EXCEPT ![d] = "taken"]
            /\ UNCHANGED <<claim, using>>
    /\ UNCHANGED <<chain, cloudChain, made, sealed, keys, crashes>>

LateStore(d) ==
    /\ step[d] = "late-store"
    /\ chain' = [chain EXCEPT ![d] = @ \cup {made[d]}]
    /\ step' = [step EXCEPT ![d] = "ready"]
    /\ UNCHANGED <<cloudChain, claim, made, using, sealed, keys, crashes>>

(* Somebody else's key counts. Wait until the keychain has it. *)
Open(d) ==
    /\ step[d] = "taken"
    /\ claim \in chain[d]
    /\ using' = [using EXCEPT ![d] = claim]
    /\ step' = [step EXCEPT ![d] = "ready"]
    /\ UNCHANGED <<chain, cloudChain, claim, made, sealed, keys, crashes>>

(* The mistake of not waiting. *)
Impatient(d) ==
    /\ Bug = "impatient"
    /\ step[d] = "taken"
    /\ claim \notin chain[d]
    /\ keys' = keys + 1
    /\ chain' = [chain EXCEPT ![d] = @ \cup {keys + 1}]
    /\ using' = [using EXCEPT ![d] = keys + 1]
    /\ step' = [step EXCEPT ![d] = "ready"]
    /\ UNCHANGED <<cloudChain, claim, made, sealed, crashes>>

Seal(d) ==
    /\ step[d] \in {"ready", "late-store"}
    /\ using[d] \notin sealed
    /\ sealed' = sealed \cup {using[d]}
    /\ UNCHANGED <<chain, cloudChain, claim, made, step, using, keys, crashes>>

ChainUp(d) ==
    /\ ~(chain[d] \subseteq cloudChain)
    /\ cloudChain' = cloudChain \cup chain[d]
    /\ UNCHANGED <<chain, claim, made, step, using, sealed, keys, crashes>>

ChainDown(d) ==
    /\ ~(cloudChain \subseteq chain[d])
    /\ chain' = [chain EXCEPT ![d] = @ \cup cloudChain]
    /\ UNCHANGED <<cloudChain, claim, made, step, using, sealed, keys, crashes>>

Crash(d) ==
    /\ crashes < Crashes
    /\ step[d] # "start"
    /\ crashes' = crashes + 1
    /\ step' = [step EXCEPT ![d] = "start"]
    /\ made' = [made EXCEPT ![d] = NoKey]
    /\ using' = [using EXCEPT ![d] = NoKey]
    /\ UNCHANGED <<chain, cloudChain, claim, sealed, keys>>

Progress(d) ==
    Ask(d) \/ Make(d) \/ Store(d) \/ Claim(d) \/ LateStore(d) \/ Open(d) \/ Impatient(d) \/ Seal(d)
        \/ ChainUp(d) \/ ChainDown(d)

Next == \E d \in Devices : Progress(d) \/ Crash(d)

Spec == Init /\ [][Next]_vars /\ \A d \in Devices : WF_vars(Progress(d))

------------------------------------------------------------------------------
OneKey == \A d, e \in Devices : (using[d] # NoKey /\ using[e] # NoKey) => using[d] = using[e]

(* Everything in the cloud is sealed with the key that counts. *)
OnlyTheClaimedKey == sealed \subseteq {claim} \ {NoKey}

(* The key that counts cannot be lost with the app that made it. *)
ClaimedKeyIsStored == claim # NoKey => \E d \in Devices : claim \in chain[d]

EveryDeviceOpens == <>[](\A d \in Devices : step[d] = "ready")

Symmetry == Permutations(Devices)
==============================================================================
