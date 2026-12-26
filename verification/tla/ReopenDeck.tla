----------------------------- MODULE ReopenDeck -----------------------------
CONSTANTS Bug

\* A person opens Deck again while it runs, because no shortcut works or the menu bar icon is hidden. Something has to be
\* there afterwards, whatever Deck is doing at that moment. A click on a notification of Deck sends the same event, and must
\* not open the panel.
\*
\* Bug = "none"          : this version
\* Bug = "no-handler"    : does not answer, as in 1.4.9
\* Bug = "early-lost"    : forgets a request that comes before Deck is ready
\* Bug = "visible-only"  : takes a panel that is just closing for an open one
\* Bug = "every-request" : does not wait for the click that the event may come from

VARIABLES
    isReady,    \* `initializeApp` has run
    isEarly,    \* The request came before
    panel,      \* "closed", "opening", "open", "closing"
    pending,    \* The panel opens once its animation has ended
    window,     \* Another window: "none", "behind" other apps, "front"
    request,    \* The event that waits for an answer: "none", "opened", "clicked"
    isClickKnown, \* macOS has told about the click, which it does before the wait ends
    isWaiting,  \* The person opened Deck and has seen nothing yet
    isIntrusive \* A click on a notification opened the panel

vars == <<isReady, isEarly, panel, pending, window, request, isClickKnown, isWaiting, isIntrusive>>

Init ==
    /\ isReady \in BOOLEAN
    /\ isEarly = FALSE
    /\ panel \in {"closed", "opening", "open", "closing"}
    /\ window \in {"none", "behind", "front"}
    /\ ~isReady => panel = "closed" /\ window = "none"
    /\ pending = FALSE
    /\ request = "none"
    /\ isClickKnown = FALSE
    /\ isWaiting = FALSE
    /\ isIntrusive = FALSE

IsSeen(p, w) == p = "open" \/ w = "front"

Reopen ==
    /\ ~isWaiting /\ request = "none"
    /\ \E kind \in {"opened", "clicked"} :
         /\ request' = IF window = "none" /\ Bug # "no-handler" THEN kind ELSE "none"
         /\ window' = IF window = "behind" THEN "front" ELSE window
         /\ isWaiting' = (kind = "opened" /\ ~IsSeen(panel, window'))
         /\ isClickKnown' \in IF kind = "clicked" THEN BOOLEAN ELSE {FALSE}
    /\ UNCHANGED <<isReady, isEarly, panel, pending, isIntrusive>>

LearnOfClick ==
    /\ request = "clicked" /\ ~isClickKnown
    /\ isClickKnown' = TRUE
    /\ UNCHANGED <<isReady, isEarly, panel, pending, window, request, isWaiting, isIntrusive>>

Answer ==
    /\ request # "none"
    /\ Bug = "every-request" \/ (request = "clicked" => isClickKnown)
    /\ LET shows == ~isClickKnown
           lost == Bug = "visible-only" /\ panel = "closing"
       IN
         /\ isEarly' = (isEarly \/ (shows /\ ~isReady /\ Bug # "early-lost"))
         /\ panel' = IF shows /\ isReady /\ panel = "closed" THEN "opening" ELSE panel
         /\ pending' = (pending \/ (shows /\ isReady /\ panel = "closing" /\ ~lost))
         /\ isIntrusive' = (isIntrusive \/ (shows /\ request = "clicked"))
    /\ request' = "none"
    /\ isClickKnown' = FALSE
    /\ UNCHANGED <<isReady, window, isWaiting>>

Initialize ==
    /\ ~isReady
    /\ isReady' = TRUE
    /\ panel' = IF isEarly THEN "opening" ELSE panel
    /\ isEarly' = FALSE
    /\ UNCHANGED <<pending, window, request, isClickKnown, isWaiting, isIntrusive>>

Animate ==
    /\ panel \in {"opening", "closing"}
    /\ panel' = IF panel = "opening" THEN "open" ELSE IF pending THEN "opening" ELSE "closed"
    /\ pending' = FALSE
    /\ isWaiting' = (isWaiting /\ ~IsSeen(panel', window))
    /\ UNCHANGED <<isReady, isEarly, window, request, isClickKnown, isIntrusive>>

\* What the person does while not waiting for Deck.
Close ==
    /\ ~isWaiting /\ panel = "open" /\ panel' = "closing"
    /\ UNCHANGED <<isReady, isEarly, pending, window, request, isClickKnown, isWaiting, isIntrusive>>
Open ==
    /\ ~isWaiting /\ isReady /\ panel = "closed" /\ panel' = "opening"
    /\ UNCHANGED <<isReady, isEarly, pending, window, request, isClickKnown, isWaiting, isIntrusive>>
MoveWindow ==
    /\ ~isWaiting /\ isReady
    /\ window' \in {"none", "behind", "front"}
    /\ UNCHANGED <<isReady, isEarly, panel, pending, request, isClickKnown, isWaiting, isIntrusive>>

Next == Reopen \/ LearnOfClick \/ Answer \/ Initialize \/ Animate \/ Close \/ Open \/ MoveWindow

Spec ==
    /\ Init /\ [][Next]_vars
    /\ WF_vars(LearnOfClick) /\ WF_vars(Answer) /\ WF_vars(Initialize) /\ WF_vars(Animate)

ClicksOpenNoPanel == ~isIntrusive
SomethingAppears == isWaiting ~> ~isWaiting
=============================================================================
