------------------------ MODULE SidebarViewportPaging ------------------------
(***************************************************************************)
(* Models the vertical/horizontal history strip viewport-fill & automatic  *)
(* pagination state machine (`HistoryViewportPagingPolicy`,                *)
(* `VerticalHistoryStripView`, `HistoryListView+ScrollContent`).           *)
(*                                                                         *)
(* Models the exact failure modes from the sidebar compact-mode bug:       *)
(* 1. `no-active-recheck`: initial render fires while `isPanelActive =     *)
(*    FALSE` (during slide-in animation); flipping `isPanelActive = TRUE`  *)
(*    without re-evaluating viewport fill strands the short list forever.  *)
(* 2. `appear-before-visible`: `onAppear` delivered before                 *)
(*    `onVisibleChange` drops initial automatic paging requests.           *)
(* 3. `stale-deferred-gate`: toggling compact mode after `deferredPaging`  *)
(*    was cleared fails to load more rows to fill the taller capacity.     *)
(***************************************************************************)
EXTENDS Integers, TLC

CONSTANTS
    Bug \* "none", "no-active-recheck", "appear-before-visible", "stale-deferred-gate"

VARIABLES
    isPanelActive,     \* BOOLEAN: FALSE during slide-in animation, TRUE once presented
    isCompact,         \* BOOLEAN: normal rows (pitch=2) vs compact rows (pitch=1)
    loaded,            \* 1..DBTotal items currently in store
    isLoading,         \* BOOLEAN: loadNextPage task in flight
    pagingReady,       \* BOOLEAN: pagingReadyPublication == publication
    deferredPaging,    \* BOOLEAN: deferredPagingPublication == publication
    pendingEvaluation, \* BOOLEAN: visibility/layout/state change queued evaluation
    compactToggled     \* BOOLEAN: whether compact toggle already occurred

vars == <<isPanelActive, isCompact, loaded, isLoading, pagingReady,
          deferredPaging, pendingEvaluation, compactToggled>>

DBTotal == 6
Viewport == 5 \* Needs >= 5 units of content to strictly fill/scroll (pitch 2 -> 3 rows, pitch 1 -> 5 rows)

Pitch == IF isCompact THEN 1 ELSE 2
ContentExtent == loaded * Pitch
HasMore == loaded < DBTotal
Underfilled == ContentExtent < Viewport

Init ==
    /\ isPanelActive = FALSE
    /\ isCompact \in IF Bug = "none" THEN {TRUE, FALSE}
                     ELSE IF Bug = "stale-deferred-gate" THEN {FALSE}
                     ELSE {TRUE}
    /\ loaded = 2
    /\ isLoading = FALSE
    /\ pagingReady = FALSE
    /\ deferredPaging = FALSE
    /\ pendingEvaluation = TRUE
    /\ compactToggled = FALSE

\* Strip delivers its first layout visibility callback while slide-in animation is running.
DeliverInitialVisibility ==
    /\ pendingEvaluation
    /\ ~pagingReady
    /\ IF Bug = "appear-before-visible" THEN
           \* onAppear ran before pagingReady unlocked, and no follow-up evaluation is queued.
           /\ pagingReady' = TRUE
           /\ deferredPaging' = FALSE
           /\ pendingEvaluation' = FALSE
       ELSE
           \* onVisibleChange unlocks pagingReady first and records deferred paging while inactive.
           /\ pagingReady' = TRUE
           /\ deferredPaging' = HasMore
           /\ pendingEvaluation' = (isPanelActive /\ ~isLoading /\ HasMore /\ Underfilled)
    /\ UNCHANGED <<isPanelActive, isCompact, loaded, isLoading, compactToggled>>

\* Panel slide-in animation finishes and sets `dataStore.isPanelActive = true`.
FinishPresentationAnimation ==
    /\ ~isPanelActive
    /\ pagingReady
    /\ isPanelActive' = TRUE
    /\ IF Bug = "no-active-recheck" THEN
           \* Pre-fix bug: flipping isPanelActive does NOT trigger viewport re-evaluation.
           /\ pendingEvaluation' = pendingEvaluation
       ELSE
           /\ pendingEvaluation' = TRUE
    /\ UNCHANGED <<isCompact, loaded, isLoading, pagingReady, deferredPaging, compactToggled>>

\* User toggles compact mode ON after normal mode finished filling (so deferredPaging was cleared).
ToggleCompactModeOn ==
    /\ isPanelActive
    /\ ~isCompact
    /\ ~compactToggled
    /\ ~isLoading
    /\ ~Underfilled
    /\ isCompact' = TRUE
    /\ compactToggled' = TRUE
    /\ pendingEvaluation' = TRUE
    /\ UNCHANGED <<isPanelActive, loaded, isLoading, pagingReady, deferredPaging>>

\* Evaluate automatic paging (models HistoryViewportPagingPolicy.evaluateAutomaticPaging).
StartNextPageLoad ==
    /\ pendingEvaluation
    /\ pagingReady
    /\ isPanelActive
    /\ ~isLoading
    /\ HasMore
    /\ Underfilled
    /\ ((Bug # "stale-deferred-gate" /\ Bug # "appear-before-visible") \/ deferredPaging)
    /\ isLoading' = TRUE
    /\ deferredPaging' = FALSE
    /\ pendingEvaluation' = FALSE
    /\ UNCHANGED <<isPanelActive, isCompact, loaded, pagingReady, compactToggled>>

\* Page fetch completes; if viewport is still underfilled, safe code re-evaluates automatically.
FinishPageLoad ==
    /\ isLoading
    /\ loaded' = IF loaded + 2 <= DBTotal THEN loaded + 2 ELSE DBTotal
    /\ isLoading' = FALSE
    /\ pendingEvaluation' = TRUE
    /\ UNCHANGED <<isPanelActive, isCompact, pagingReady, deferredPaging, compactToggled>>

\* Scroll bounce on an underfilled viewport: safe code never suppresses underfill re-evaluation.
ScrollBounce ==
    /\ isPanelActive
    /\ ~isLoading
    /\ Underfilled
    /\ HasMore
    /\ Bug = "none"
    /\ pendingEvaluation' = TRUE
    /\ UNCHANGED <<isPanelActive, isCompact, loaded, isLoading, pagingReady, deferredPaging, compactToggled>>

Next ==
    \/ DeliverInitialVisibility
    \/ FinishPresentationAnimation
    \/ ToggleCompactModeOn
    \/ StartNextPageLoad
    \/ FinishPageLoad
    \/ ScrollBounce

Fairness ==
    /\ WF_vars(DeliverInitialVisibility)
    /\ WF_vars(FinishPresentationAnimation)
    /\ WF_vars(ToggleCompactModeOn)
    /\ WF_vars(StartNextPageLoad)
    /\ WF_vars(FinishPageLoad)

Spec == Init /\ [][Next]_vars /\ Fairness

TypeOK ==
    /\ isPanelActive \in BOOLEAN
    /\ isCompact \in BOOLEAN
    /\ loaded \in 1..DBTotal
    /\ isLoading \in BOOLEAN
    /\ pagingReady \in BOOLEAN
    /\ deferredPaging \in BOOLEAN
    /\ pendingEvaluation \in BOOLEAN
    /\ compactToggled \in BOOLEAN

NoLoadWhileInactive ==
    ~isPanelActive => ~isLoading

ViewportEventuallyFilled ==
    []((Underfilled /\ HasMore) => <>(~Underfilled \/ ~HasMore))

=============================================================================
