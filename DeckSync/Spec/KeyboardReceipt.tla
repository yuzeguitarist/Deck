------------------------ MODULE KeyboardReceipt ------------------------
EXTENDS TLC
CONSTANT Early
VARIABLES pending, received, saved, ack
vars == <<pending, received, saved, ack>>

Init == pending = TRUE /\ received = FALSE /\ saved = FALSE /\ ack = FALSE
Deliver == /\ pending /\ ~received
           /\ received' = TRUE
           /\ ack' = Early
           /\ UNCHANGED <<pending, saved>>
Commit == /\ received
          /\ saved' = TRUE /\ ack' = TRUE
          /\ UNCHANGED <<pending, received>>
Suspend == /\ received /\ received' = FALSE
           /\ UNCHANGED <<pending, saved, ack>>
Confirm == /\ ack /\ pending' = FALSE /\ ack' = FALSE
           /\ UNCHANGED <<received, saved>>

Spec == Init /\ [][Deliver \/ Commit \/ Suspend \/ Confirm]_vars
Durable == ~pending => saved
=============================================================================
