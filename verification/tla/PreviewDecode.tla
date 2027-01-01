---------------------------- MODULE PreviewDecode ----------------------------
(***************************************************************************)
(* The permits to decode a picture (ClipItemThumbnailDecodeGate), shared   *)
(* by the cards of the panel and by the previews of the panel and of the   *)
(* Paste Stack. The stack shows its previews while the panel is open, as   *)
(* it closes and after that.                                               *)
(*                                                                         *)
(* Safety:                                                                 *)
(*   PermitConservation: no permit is lost or made.                        *)
(*   PreviewsAdmitted: no preview is refused, whatever the panel does.     *)
(*   CardsEndWithPanel: no card waits once the panel closes.               *)
(*   PreviewsGoOn: no preview waits while there is a permit.               *)
(***************************************************************************)
EXTENDS Integers, FiniteSets

CONSTANTS
    Cards,     \* Cards that read a picture
    Previews,  \* One preview of each owner
    Limit,     \* Permits
    Bug        \* "none", "closed-refuses", "close-drains", "release-skips"

VARIABLES panelOpen, scrolling, permits, waiting, decoding, refused

vars == <<panelOpen, scrolling, permits, waiting, decoding, refused>>

Init ==
    /\ panelOpen = TRUE
    /\ scrolling = FALSE
    /\ permits = Limit
    /\ waiting = {}
    /\ decoding = {}
    /\ refused = {}

Admits(w) ==
    \/ w \in Previews /\ (Bug = "closed-refuses" => panelOpen)
    \/ panelOpen /\ ~scrolling

Ask(w) ==
    /\ w \notin waiting \cup decoding
    /\ w \in Cards => panelOpen
    /\ IF ~Admits(w) THEN
           refused' = refused \cup {w} /\ UNCHANGED <<permits, waiting, decoding>>
       ELSE IF permits > 0 THEN
           permits' = permits - 1 /\ decoding' = decoding \cup {w} /\ UNCHANGED <<waiting, refused>>
       ELSE
           waiting' = waiting \cup {w} /\ UNCHANGED <<permits, decoding, refused>>
    /\ UNCHANGED <<panelOpen, scrolling>>

(* A card leaves the screen, or a preview closes or shows something else. *)
Cancel(w) ==
    /\ w \in waiting
    /\ waiting' = waiting \ {w}
    /\ UNCHANGED <<panelOpen, scrolling, permits, decoding, refused>>

(* The permit goes to somebody who waits and may have it. *)
Release(w) ==
    LET next == {n \in waiting : Admits(n) /\ (Bug = "release-skips" => panelOpen)} IN
    /\ w \in decoding
    /\ IF next = {} THEN
           permits' = permits + 1 /\ decoding' = decoding \ {w} /\ waiting' = waiting
       ELSE
           \E n \in next :
               permits' = permits /\ decoding' = (decoding \ {w}) \cup {n} /\ waiting' = waiting \ {n}
    /\ UNCHANGED <<panelOpen, scrolling, refused>>

StartScroll ==
    /\ panelOpen /\ ~scrolling
    /\ scrolling' = TRUE
    /\ waiting' = waiting \ Cards
    /\ UNCHANGED <<panelOpen, permits, decoding, refused>>

EndScroll ==
    /\ scrolling
    /\ scrolling' = FALSE
    /\ UNCHANGED <<panelOpen, permits, waiting, decoding, refused>>

ClosePanel ==
    /\ panelOpen
    /\ panelOpen' = FALSE
    /\ scrolling' = FALSE
    /\ IF Bug = "close-drains" THEN
           waiting' = {} /\ refused' = refused \cup waiting
       ELSE
           waiting' = waiting \ Cards /\ refused' = refused
    /\ UNCHANGED <<permits, decoding>>

OpenPanel ==
    /\ ~panelOpen
    /\ panelOpen' = TRUE
    /\ UNCHANGED <<scrolling, permits, waiting, decoding, refused>>

Next ==
    \/ \E w \in Cards \cup Previews : Ask(w) \/ Cancel(w) \/ Release(w)
    \/ StartScroll \/ EndScroll \/ ClosePanel \/ OpenPanel

Spec == Init /\ [][Next]_vars

PermitConservation == permits >= 0 /\ permits + Cardinality(decoding) = Limit
PreviewsAdmitted == refused \cap Previews = {}
CardsEndWithPanel == ~panelOpen => waiting \cap Cards = {}
PreviewsGoOn == permits > 0 => waiting \cap Previews = {}
=============================================================================
