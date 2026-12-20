----------------------------- MODULE SourceIcon -----------------------------
(* A clip and its optional app icon are independent last-writer-wins fields.
   An older client can copy the same content from another app without ever
   touching the icon. A delayed replica can also restore only the icon field. *)
EXTENDS Naturals
CONSTANT Bug
VARIABLES content, icon, floor
vars == <<content, icon, floor>>
Init == /\ content = 0 /\ icon = 0 /\ floor = 0
Merge ==
    \E stamp \in 1..3, hasIcon \in BOOLEAN :
        /\ stamp > floor
        /\ content' = IF stamp > content THEN stamp ELSE content
        /\ icon' = IF hasIcon /\ stamp > icon THEN stamp ELSE icon
        /\ UNCHANGED floor
Delete ==
    \E stamp \in 1..3 :
        /\ stamp > floor /\ floor' = stamp
        /\ content' = IF content <= stamp THEN 0 ELSE content
        /\ icon' = IF icon <= stamp THEN 0 ELSE icon
Spec == Init /\ [][Merge \/ Delete]_vars
Visible == content > 0 /\ icon > 0 /\ (Bug \/ icon = content)
SameSource == Visible => icon = content /\ content > floor
=============================================================================
