---------------------------- MODULE HistoryExpiry ----------------------------
EXTENDS TLC

\* One SQLite row number can refer to a different history by the time the
\* writer executes. A timer belongs to the row, a paste to its exact content.
CONSTANT Bug
VARIABLES cause, delivered, sameHistory, sameContent, tag, temporary, pending, present
vars == <<cause, delivered, sameHistory, sameContent, tag, temporary, pending, present>>
Tags == {"plain", "sensitive", "important", "personal"}
Automatic == {"plain", "sensitive"}

Init ==
    /\ cause \in {"timer", "paste"}
    /\ delivered \in BOOLEAN
    /\ sameHistory = TRUE
    /\ sameContent = TRUE
    /\ temporary = TRUE
    /\ pending = TRUE
    /\ present = TRUE
    /\ tag \in Automatic

\* Each operation can interleave with queued work until SQL evaluates its predicate.
Reopen ==
    /\ pending /\ sameHistory
    /\ sameHistory' = FALSE
    /\ UNCHANGED <<cause, delivered, sameContent, tag, temporary, pending, present>>

Edit ==
    /\ pending
    /\ sameContent' \in BOOLEAN
    /\ tag' \in Tags
    /\ temporary' \in BOOLEAN
    /\ UNCHANGED <<cause, delivered, sameHistory, pending, present>>

Delete ==
    /\ sameHistory \/ Bug = "row-number"
    /\ IF cause = "timer"
       THEN tag \in Automatic \/ Bug = "scheduled-tag"
       ELSE /\ delivered \/ Bug = "omitted"
            /\ sameContent \/ Bug = "old-content"
            /\ (temporary /\ tag # "important") \/ Bug = "stale-temporary"

Finish ==
    /\ pending
    /\ pending' = FALSE
    /\ present' = ~(Delete /\ Bug # "never-delete")
    /\ UNCHANGED <<cause, delivered, sameHistory, sameContent, tag, temporary>>

Spec == Init /\ [][Reopen \/ Edit \/ Finish]_vars /\ WF_vars(Finish)

OnlyOriginalHistory == present \/ sameHistory
TaggedRowsSurviveTimers == cause = "timer" /\ tag \notin Automatic => present
OnlyPastedCopyExpires == cause = "paste" /\ ~present => delivered /\ sameContent
ProtectedPasteSurvives == cause = "paste" /\ (~temporary \/ tag = "important") => present
EligibleWorkCompletes ==
    <> (/\ ~pending
        /\ (sameHistory /\ cause = "timer" /\ tag \in Automatic => ~present)
        /\ (sameHistory /\ cause = "paste" /\ delivered /\ sameContent /\
            temporary /\ tag # "important" => ~present))
=============================================================================
