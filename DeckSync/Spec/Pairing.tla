------------------------------- MODULE Pairing -------------------------------
(***************************************************************************)
(* A device joins without iCloud. The host shows a code with a secret that *)
(* counts once and the fingerprint of a key that only the host has. Who    *)
(* knows the secret can connect. The first guest that says its number gets *)
(* the key of the host, and nobody else does.                              *)
(*                                                                         *)
(* Connections end at any point, so a guest has to be able to try again.   *)
(* The thief has seen the code as well. It can connect to the host, and    *)
(* the guest can find the thief instead of the host. Swift: PairingOffer,  *)
(* PairingHost and PairingGuest.                                           *)
(*                                                                         *)
(* The host was not paired before. It makes and stores the key when the    *)
(* first guest takes the code, so a code that nobody took pairs nothing.   *)
(* One that was paired gives the key that it has. The host cannot tell     *)
(* whether the key arrived, so it stays paired also when the connection    *)
(* ends before that and the guest gives up.                                *)
(***************************************************************************)
EXTENDS Integers, FiniteSets, TLC

CONSTANTS
    Guests,         \* devices that scanned the code, for example {g1, g2}
    Thief,          \* TRUE: one more device has seen it
    Bug             \* "none", or the name of a mistake that must be found

thief == "thief"
Others == Guests \cup (IF Thief THEN {thief} ELSE {})
Nobody == "nobody"

VARIABLES
    offer,          \* "open", "closed", or the number of the guest that it belongs to
    knows,          \* knows[d]: numbers that d can say to the host. Every device has its own.
    asks,           \* asks[d]: the number that the host got over its connection to d
    answer,         \* answer[d]: what is on its way from the host to d
    has,            \* devices that have the key
    done,           \* guests whose screen says that it worked
    paired,         \* the host keeps a key that it shares, and can end the pairing
    taken           \* a guest has taken the code: the host answered it with the key

vars == <<offer, knows, asks, answer, has, done, paired, taken>>

Init ==
    /\ offer = "open"
    /\ knows = [d \in Others |-> {d}]
    /\ asks = [d \in Others |-> Nobody]
    /\ answer = [d \in Others |-> "none"]
    /\ has = {}
    /\ done = {}
    /\ paired = (Bug = "key-at-offer")
    /\ taken = FALSE

(* The host proves first that it is the one that showed the code: it signs *)
(* the beginning of this connection. A guest says its number only then. A  *)
(* guest that has the key may still ask over another connection that was  *)
(* on its way, so that the host hears its thanks.                          *)
Ask(d) ==
    /\ asks[d] = Nobody
    /\ answer[d] = "none"
    /\ \E n \in knows[d] : asks' = [asks EXCEPT ![d] = n]
    /\ UNCHANGED <<offer, knows, answer, has, done, paired, taken>>

(* A guest found the thief instead of the host. *)
MeetThief(g) ==
    /\ Thief
    /\ g \in Guests
    /\ g \notin done
    /\ Bug = "no-proof"
    /\ knows' = [knows EXCEPT ![thief] = @ \cup {g}]
    /\ UNCHANGED <<offer, asks, answer, has, done, paired, taken>>

(* PairingOffer.take. The offer belongs to the guest, and the host has    *)
(* stored the key, before the key leaves.                                 *)
Answer(d) ==
    /\ asks[d] # Nobody
    /\ LET mayHave == \/ offer \in {"open", asks[d]}
                      \/ Bug = "anybody-again" /\ offer # "closed"
       IN  /\ answer' = [answer EXCEPT ![d] = IF mayHave THEN "key" ELSE "refused"]
           /\ offer' = IF mayHave /\ Bug # "take-late" THEN asks[d] ELSE offer
           /\ paired' = (paired \/ (mayHave /\ Bug # "key-at-thanks") \/ Bug = "key-at-refusal")
           /\ taken' = (taken \/ mayHave)
    /\ asks' = [asks EXCEPT ![d] = Nobody]
    /\ UNCHANGED <<knows, has, done>>

(* The guest stores the key, or has it already, and says so. The host     *)
(* closes the offer.                                                       *)
Get(d) ==
    /\ answer[d] = "key"
    /\ has' = has \cup {d}
    /\ done' = done \cup {d}
    /\ answer' = [answer EXCEPT ![d] = "thanks"]
    /\ UNCHANGED <<offer, knows, asks, paired, taken>>

Close(d) ==
    /\ answer[d] = "thanks"
    /\ offer' = "closed"
    /\ answer' = [answer EXCEPT ![d] = "none"]
    /\ paired' = (paired \/ Bug = "key-at-thanks")
    /\ UNCHANGED <<knows, asks, has, done, taken>>

GiveUp(d) ==
    /\ answer[d] = "refused"
    /\ answer' = [answer EXCEPT ![d] = "none"]
    /\ UNCHANGED <<offer, knows, asks, has, done, paired, taken>>

(* A connection ends. *)
Lose(d) ==
    /\ asks[d] # Nobody \/ answer[d] # "none"
    /\ asks' = [asks EXCEPT ![d] = Nobody]
    /\ answer' = [answer EXCEPT ![d] = "none"]
    /\ UNCHANGED <<offer, knows, has, done, paired, taken>>

(* Time is up, the person closes the code, or the app ends. *)
Expire ==
    /\ offer' = "closed"
    /\ UNCHANGED <<knows, asks, answer, has, done, paired, taken>>

Next == Expire \/ \E d \in Others : Ask(d) \/ MeetThief(d) \/ Answer(d) \/ Get(d) \/ Close(d) \/ GiveUp(d) \/ Lose(d)

Spec == Init /\ [][Next]_vars

------------------------------------------------------------------------------
AtMostOne == Cardinality(has \cup {d \in Others : answer[d] = "key"}) <= 1

(* When somebody else has the key, the person sees that their device did   *)
(* not get it.                                                             *)
ThiefIsNoticed == thief \in has => done \cap Guests = {}

(* Showing a code pairs nothing, and neither does a guest that is refused *)
(* when the code is closed or belongs to another one. Until a guest has   *)
(* taken it, the host has no key that it could share.                     *)
NoPairingByShowing == paired => taken

(* The host keeps every key that left it, also when it never hears the    *)
(* thanks. Otherwise the guest would keep a key that nobody shares.       *)
KeyIsKept == (has \cup {d \in Others : answer[d] = "key"}) # {} => paired

(* A code that was closed gives nothing away. *)
ClosedIsClosed == [][offer = "closed" => \A d \in Others : answer'[d] = "key" => answer[d] = "key"]_vars

(* A guest that lost the answer is not refused when it asks again. *)
CanTryAgain == [][\A g \in Guests : offer = g => ~(answer[g] = "none" /\ answer'[g] = "refused")]_vars
==============================================================================
