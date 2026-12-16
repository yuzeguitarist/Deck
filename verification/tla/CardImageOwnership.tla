------------------------ MODULE CardImageOwnership ------------------------
(***************************************************************************)
(* Formal model of Deck's two-level card-view / IOSurface-pool ownership:  *)
(* - Recycled UI card views (`Cells`) separated from mutable `IOSurface`   *)
(*   backing buffers (`Surfaces`) in `CardSurfacePool`.                    *)
(* - Monotonic per-cell `bindGen` synchronized with `CardSurfacePool`      *)
(*   (`bindCard` / `unbind`) so detached background `commitImage` calls    *)
(*   from a previous item binding can never hijack a recycled cell's slot. *)
(* - Strict non-eviction of owned slots and non-mutation of surfaces       *)
(*   currently composited by WindowServer (`wsInUse`).                     *)
(* - Synchronous `CALayer.contents = nil` clear on every cell recycle.     *)
(*                                                                         *)
(* Guarantees verified by TLC:                                             *)
(*   1. DisplayedImageMatchesBoundItem: every non-blank card displays      *)
(*      pixels and contentsRect belonging strictly to its bound item.      *)
(*   2. NoCrossCardAliasing: distinct cards never reference the same       *)
(*      IOSurface.                                                         *)
(*   3. NoWriteToDisplayedSurface: no CPU blit ever writes into an         *)
(*      IOSurface currently displayed by any card.                         *)
(*   4. NoWindowServerTornRead: no CPU blit ever writes into an IOSurface  *)
(*      still read by WindowServer.                                        *)
(*   5. DisplayedSurfaceIsOwnedByCell: every displayed surface is owned    *)
(*      exclusively by the card displaying it.                             *)
(*   6. CleanPanelClose + PanelCloseAlwaysCompletes.                       *)
(***************************************************************************)
EXTENDS Integers, FiniteSets, TLC

CONSTANTS
    Cells,      \* Finite set of recycled UI card views, e.g. {1, 2}
    Items,      \* Finite set of clipboard image IDs, e.g. {1, 2, 3}
    Surfaces,   \* Finite set of mutable IOSurface slots, e.g. {1, 2, 3, 4}
    MaxBindGen, \* Bound on per-cell recycle generations, e.g. 2
    Bug         \* "none", "evict-owned", "stale-card-commit",
                \* "no-layer-clear", "overwrite-ws-inuse"

VARIABLES
    panelState,           \* "open", "closing", "closed"
    cellItem,             \* [Cells -> Items \cup {0}]
    cellBindGen,          \* [Cells -> 0..MaxBindGen]
    cellLayerSurf,        \* [Cells -> Surfaces \cup {0}]
    cellLayerRectItem,    \* [Cells -> Items \cup {0}]
    cellNeedsCommit,      \* [Cells -> BOOLEAN]
    poolActiveBindItem,   \* [Cells -> Items \cup {0}]
    poolActiveBindGen,    \* [Cells -> 0..MaxBindGen]
    surfOwner,            \* [Surfaces -> Cells \cup {0}]
    surfItem,             \* [Surfaces -> Items \cup {0}]
    surfPixels,           \* [Surfaces -> Items \cup {0}]
    surfWriting,          \* [Surfaces -> BOOLEAN]
    wsInUse,              \* [Surfaces -> BOOLEAN]
    pendingCommits,       \* SUBSET (Cells \X Items \X (1..MaxBindGen))
    activeBlits,          \* SUBSET (Cells \X Items \X (1..MaxBindGen) \X Surfaces)
    readyLeases,          \* SUBSET (Cells \X Items \X (1..MaxBindGen) \X Surfaces)
    wsTornRead,           \* BOOLEAN
    wrongPixelsDisplayed  \* BOOLEAN

vars == <<panelState, cellItem, cellBindGen, cellLayerSurf, cellLayerRectItem,
          cellNeedsCommit, poolActiveBindItem, poolActiveBindGen, surfOwner, surfItem,
          surfPixels, surfWriting, wsInUse, pendingCommits, activeBlits, readyLeases,
          wsTornRead, wrongPixelsDisplayed>>

Init ==
    /\ panelState = "open"
    /\ cellItem = [c \in Cells |-> 0]
    /\ cellBindGen = [c \in Cells |-> 0]
    /\ cellLayerSurf = [c \in Cells |-> 0]
    /\ cellLayerRectItem = [c \in Cells |-> 0]
    /\ cellNeedsCommit = [c \in Cells |-> FALSE]
    /\ poolActiveBindItem = [c \in Cells |-> 0]
    /\ poolActiveBindGen = [c \in Cells |-> 0]
    /\ surfOwner = [s \in Surfaces |-> 0]
    /\ surfItem = [s \in Surfaces |-> 0]
    /\ surfPixels = [s \in Surfaces |-> 0]
    /\ surfWriting = [s \in Surfaces |-> FALSE]
    /\ wsInUse = [s \in Surfaces |-> FALSE]
    /\ pendingCommits = {}
    /\ activeBlits = {}
    /\ readyLeases = {}
    /\ wsTornRead = FALSE
    /\ wrongPixelsDisplayed = FALSE

(* Helper: check whether any cell currently displays a surface whose pixels
   disagree with the cell's bound item. *)
AnyCellDisplaysWrongPixels(cItem, cSurf, sPixels) ==
    \E c \in Cells :
        cSurf[c] # 0 /\ (cItem[c] = 0 \/ sPixels[cSurf[c]] # cItem[c])

(* Bind or recycle cell `c` to item `i` (cold miss: no warm surface attached). *)
BindCellCold(c, i) ==
    /\ panelState = "open"
    /\ c \in Cells
    /\ i \in Items
    /\ cellItem[c] # i
    /\ cellBindGen[c] < MaxBindGen
    /\ ~\E c2 \in Cells : c2 # c /\ cellItem[c2] = i
    /\ LET nextGen == cellBindGen[c] + 1
           nextCellItem == [cellItem EXCEPT ![c] = i]
           nextLayerSurf ==
               IF Bug = "no-layer-clear"
               THEN cellLayerSurf
               ELSE [cellLayerSurf EXCEPT ![c] = 0]
           nextLayerRect ==
               IF Bug = "no-layer-clear"
               THEN cellLayerRectItem
               ELSE [cellLayerRectItem EXCEPT ![c] = 0]
       IN
       /\ cellItem' = nextCellItem
       /\ cellBindGen' = [cellBindGen EXCEPT ![c] = nextGen]
       /\ cellLayerSurf' = nextLayerSurf
       /\ cellLayerRectItem' = nextLayerRect
       /\ cellNeedsCommit' = [cellNeedsCommit EXCEPT ![c] = TRUE]
       /\ poolActiveBindItem' = [poolActiveBindItem EXCEPT ![c] = i]
       /\ poolActiveBindGen' = [poolActiveBindGen EXCEPT ![c] = nextGen]
       /\ surfOwner' = [s \in Surfaces |-> IF surfOwner[s] = c THEN 0 ELSE surfOwner[s]]
       /\ wrongPixelsDisplayed' =
              (wrongPixelsDisplayed \/ AnyCellDisplaysWrongPixels(nextCellItem, nextLayerSurf, surfPixels))
    /\ UNCHANGED <<panelState, surfItem, surfPixels, surfWriting, wsInUse,
                   pendingCommits, activeBlits, readyLeases, wsTornRead>>

(* Bind or recycle cell `c` to item `i` with an O(1) warm hit on unowned surface `s`. *)
BindCellWarmHit(c, i, s) ==
    /\ panelState = "open"
    /\ c \in Cells
    /\ i \in Items
    /\ s \in Surfaces
    /\ cellItem[c] # i
    /\ cellBindGen[c] < MaxBindGen
    /\ ~\E c2 \in Cells : c2 # c /\ cellItem[c2] = i
    /\ surfOwner[s] = 0
    /\ ~surfWriting[s]
    /\ surfItem[s] = i
    /\ surfPixels[s] = i
    /\ LET nextGen == cellBindGen[c] + 1
           nextCellItem == [cellItem EXCEPT ![c] = i]
           nextLayerSurf == [cellLayerSurf EXCEPT ![c] = s]
       IN
       /\ cellItem' = nextCellItem
       /\ cellBindGen' = [cellBindGen EXCEPT ![c] = nextGen]
       /\ cellLayerSurf' = nextLayerSurf
       /\ cellLayerRectItem' = [cellLayerRectItem EXCEPT ![c] = i]
       /\ cellNeedsCommit' = [cellNeedsCommit EXCEPT ![c] = FALSE]
       /\ poolActiveBindItem' = [poolActiveBindItem EXCEPT ![c] = i]
       /\ poolActiveBindGen' = [poolActiveBindGen EXCEPT ![c] = nextGen]
       /\ surfOwner' = [u \in Surfaces |->
                           IF u = s THEN c
                           ELSE IF surfOwner[u] = c THEN 0
                           ELSE surfOwner[u]]
       /\ wsInUse' = [wsInUse EXCEPT ![s] = TRUE]
       /\ wrongPixelsDisplayed' =
              (wrongPixelsDisplayed \/ AnyCellDisplaysWrongPixels(nextCellItem, nextLayerSurf, surfPixels))
    /\ UNCHANGED <<panelState, surfItem, surfPixels, surfWriting,
                   pendingCommits, activeBlits, readyLeases, wsTornRead>>

(* Rebind cell `c` to the SAME item with a bumped generation for a resize / HiDPI upgrade
   (`bindCard(..., keepingSlotID: currentLease.slotID)`), keeping ONLY its currently displayed
   surface owned so resizing never flashes blank or leaves the displayed surface unowned. *)
RebindSameItemUpgrade(c) ==
    /\ panelState = "open"
    /\ c \in Cells
    /\ cellItem[c] # 0
    /\ cellLayerSurf[c] # 0
    /\ cellBindGen[c] < MaxBindGen
    /\ LET nextGen == cellBindGen[c] + 1
           keepSurf == cellLayerSurf[c]
       IN
       /\ cellBindGen' = [cellBindGen EXCEPT ![c] = nextGen]
       /\ cellNeedsCommit' = [cellNeedsCommit EXCEPT ![c] = TRUE]
       /\ poolActiveBindGen' = [poolActiveBindGen EXCEPT ![c] = nextGen]
       /\ surfOwner' = [u \in Surfaces |->
                           IF u = keepSurf THEN c
                           ELSE IF surfOwner[u] = c THEN 0
                           ELSE surfOwner[u]]
    /\ UNCHANGED <<panelState, cellItem, cellLayerSurf, cellLayerRectItem,
                   poolActiveBindItem, surfItem, surfPixels, surfWriting, wsInUse,
                   pendingCommits, activeBlits, readyLeases, wsTornRead, wrongPixelsDisplayed>>

(* Retire cell `c` back to the strip reuse pool (`retireToPool`). *)
RetireCell(c) ==
    /\ panelState = "open"
    /\ c \in Cells
    /\ cellItem[c] # 0
    /\ cellBindGen[c] < MaxBindGen
    /\ LET nextGen == cellBindGen[c] + 1 IN
       /\ cellItem' = [cellItem EXCEPT ![c] = 0]
       /\ cellBindGen' = [cellBindGen EXCEPT ![c] = nextGen]
       /\ cellLayerSurf' = [cellLayerSurf EXCEPT ![c] = 0]
       /\ cellLayerRectItem' = [cellLayerRectItem EXCEPT ![c] = 0]
       /\ cellNeedsCommit' = [cellNeedsCommit EXCEPT ![c] = FALSE]
       /\ poolActiveBindItem' = [poolActiveBindItem EXCEPT ![c] = 0]
       /\ poolActiveBindGen' = [poolActiveBindGen EXCEPT ![c] = nextGen]
       /\ surfOwner' = [s \in Surfaces |-> IF surfOwner[s] = c THEN 0 ELSE surfOwner[s]]
    /\ UNCHANGED <<panelState, surfItem, surfPixels, surfWriting, wsInUse,
                   pendingCommits, activeBlits, readyLeases, wsTornRead, wrongPixelsDisplayed>>

(* Decoded thumbnail spawns detached background `CardSurfacePool.commitImage` call.
   May run either when `cellLayerSurf[c] = 0` (cold miss) or during a same-item upgrade. *)
SpawnCommit(c) ==
    /\ panelState = "open"
    /\ c \in Cells
    /\ cellItem[c] # 0
    /\ cellNeedsCommit[c]
    /\ LET req == <<c, cellItem[c], cellBindGen[c]>> IN
       /\ req \notin pendingCommits
       /\ ~\E b \in activeBlits : b[1] = c /\ b[2] = cellItem[c] /\ b[3] = cellBindGen[c]
       /\ ~\E l \in readyLeases : l[1] = c /\ l[2] = cellItem[c] /\ l[3] = cellBindGen[c]
       /\ pendingCommits' = pendingCommits \cup {req}
       /\ cellNeedsCommit' = [cellNeedsCommit EXCEPT ![c] = FALSE]
    /\ UNCHANGED <<panelState, cellItem, cellBindGen, cellLayerSurf, cellLayerRectItem,
                   poolActiveBindItem, poolActiveBindGen, surfOwner, surfItem, surfPixels,
                   surfWriting, wsInUse, activeBlits, readyLeases, wsTornRead, wrongPixelsDisplayed>>

(* `CardSurfacePool.commitImage` reserves a surface and blits pixels on a background thread.
   Does NOT detach `c`'s currently displayed surface (if any); atomic handoff happens in `ActivateLease`. *)
ReserveAndBlit(req, s) ==
    /\ panelState = "open"
    /\ req \in pendingCommits
    /\ s \in Surfaces
    /\ ~surfWriting[s]
    /\ LET c == req[1]
           i == req[2]
           bg == req[3]
           bindingMatches == (poolActiveBindItem[c] = i /\ poolActiveBindGen[c] = bg)
           eligibleSurface ==
               IF Bug = "evict-owned" THEN
                   \* Defect: `pickEvictionCandidate` falls back to `bestAny` and steals a live owned slot.
                   TRUE
               ELSE IF Bug = "stale-card-commit" THEN
                   \* Defect: ignores `bindingGen` and hijacks whatever slot `c` currently owns!
                   (surfOwner[s] = c \/ (surfOwner[s] = 0 /\ ~wsInUse[s]))
               ELSE IF Bug = "overwrite-ws-inuse" THEN
                   \* Defect: mutates an unowned surface while WindowServer is still reading it.
                   (surfOwner[s] = 0)
               ELSE
                   \* Safe: strictly unowned AND not in use by WindowServer.
                   (surfOwner[s] = 0 /\ ~wsInUse[s])
       IN
       /\ (bindingMatches \/ Bug = "stale-card-commit")
       /\ eligibleSurface
       /\ LET nextSurfPixels == [surfPixels EXCEPT ![s] = i]
              nextSurfItem == [u \in Surfaces |->
                                  IF u = s THEN i
                                  ELSE IF surfItem[u] = i /\ surfOwner[u] = 0 /\ ~surfWriting[u] THEN 0
                                  ELSE surfItem[u]]
              nextSurfOwner == [surfOwner EXCEPT ![s] = c]
          IN
          /\ pendingCommits' = pendingCommits \ {req}
          /\ activeBlits' = activeBlits \cup {<<c, i, bg, s>>}
          /\ surfOwner' = nextSurfOwner
          /\ surfItem' = nextSurfItem
          /\ surfPixels' = nextSurfPixels
          /\ surfWriting' = [surfWriting EXCEPT ![s] = TRUE]
          /\ wsTornRead' = (wsTornRead \/ wsInUse[s])
          /\ wrongPixelsDisplayed' =
                 (wrongPixelsDisplayed \/ AnyCellDisplaysWrongPixels(cellItem, cellLayerSurf, nextSurfPixels))
    /\ UNCHANGED <<panelState, cellItem, cellBindGen, cellLayerSurf, cellLayerRectItem,
                   cellNeedsCommit, poolActiveBindItem, poolActiveBindGen, wsInUse, readyLeases>>

(* Stale detached commit rejected immediately under lock because binding changed or panel closed. *)
DropStaleCommit(req) ==
    /\ req \in pendingCommits
    /\ LET c == req[1]
           i == req[2]
           bg == req[3]
       IN
       /\ (panelState # "open" \/ poolActiveBindItem[c] # i \/ poolActiveBindGen[c] # bg)
       /\ pendingCommits' = pendingCommits \ {req}
    /\ UNCHANGED <<panelState, cellItem, cellBindGen, cellLayerSurf, cellLayerRectItem,
                   cellNeedsCommit, poolActiveBindItem, poolActiveBindGen, surfOwner, surfItem,
                   surfPixels, surfWriting, wsInUse, activeBlits, readyLeases, wsTornRead,
                   wrongPixelsDisplayed>>

(* Worker-thread `finishCommit`: completes CPU blit and hands a ready lease to MainActor without
   detaching `c`'s previously displayed surface yet. *)
FinishBlit(b) ==
    /\ b \in activeBlits
    /\ LET c == b[1]
           i == b[2]
           bg == b[3]
           s == b[4]
           stillValid ==
               /\ panelState = "open"
               /\ poolActiveBindItem[c] = i
               /\ poolActiveBindGen[c] = bg
               /\ surfOwner[s] = c
               /\ surfItem[s] = i
       IN
       /\ activeBlits' = activeBlits \ {b}
       /\ surfWriting' = [surfWriting EXCEPT ![s] = FALSE]
       /\ IF stillValid THEN
              /\ readyLeases' = readyLeases \cup {b}
              /\ surfOwner' = surfOwner
              /\ surfItem' = surfItem
              /\ surfPixels' = surfPixels
          ELSE
              /\ readyLeases' = readyLeases
              /\ surfOwner' = [surfOwner EXCEPT ![s] = IF surfOwner[s] = c THEN 0 ELSE surfOwner[s]]
              /\ surfItem' = [surfItem EXCEPT ![s] = IF panelState # "open" THEN 0 ELSE surfItem[s]]
              /\ surfPixels' = [surfPixels EXCEPT ![s] = IF panelState # "open" THEN 0 ELSE surfPixels[s]]
    /\ UNCHANGED <<panelState, cellItem, cellBindGen, cellLayerSurf, cellLayerRectItem,
                   cellNeedsCommit, poolActiveBindItem, poolActiveBindGen, wsInUse, pendingCommits,
                   wsTornRead, wrongPixelsDisplayed>>

(* MainActor `activateLease`: atomically attaches `s` to `c` and releases any prior surface `c` displayed. *)
ActivateLease(l) ==
    /\ l \in readyLeases
    /\ LET c == l[1]
           i == l[2]
           bg == l[3]
           s == l[4]
           stillValid ==
               /\ panelState = "open"
               /\ poolActiveBindItem[c] = i
               /\ poolActiveBindGen[c] = bg
               /\ cellItem[c] = i
               /\ cellBindGen[c] = bg
               /\ surfOwner[s] = c
               /\ surfItem[s] = i
               /\ ~surfWriting[s]
       IN
       /\ readyLeases' = readyLeases \ {l}
       /\ IF stillValid THEN
              LET nextLayerSurf == [cellLayerSurf EXCEPT ![c] = s] IN
              /\ cellLayerSurf' = nextLayerSurf
              /\ cellLayerRectItem' = [cellLayerRectItem EXCEPT ![c] = i]
              /\ wsInUse' = [wsInUse EXCEPT ![s] = TRUE]
              /\ surfOwner' = [u \in Surfaces |->
                                  IF u = s THEN c
                                  ELSE IF surfOwner[u] = c THEN 0
                                  ELSE surfOwner[u]]
              /\ surfItem' = surfItem
              /\ surfPixels' = surfPixels
              /\ wrongPixelsDisplayed' =
                     (wrongPixelsDisplayed \/ AnyCellDisplaysWrongPixels(cellItem, nextLayerSurf, surfPixels))
          ELSE
              /\ cellLayerSurf' = cellLayerSurf
              /\ cellLayerRectItem' = cellLayerRectItem
              /\ wsInUse' = wsInUse
              /\ surfOwner' = [surfOwner EXCEPT ![s] =
                                  IF surfOwner[s] = c /\ cellLayerSurf[c] # s THEN 0 ELSE surfOwner[s]]
              /\ surfItem' = [surfItem EXCEPT ![s] = IF panelState # "open" THEN 0 ELSE surfItem[s]]
              /\ surfPixels' = [surfPixels EXCEPT ![s] = IF panelState # "open" THEN 0 ELSE surfPixels[s]]
              /\ wrongPixelsDisplayed' = wrongPixelsDisplayed
    /\ UNCHANGED <<panelState, cellItem, cellBindGen, cellNeedsCommit, poolActiveBindItem,
                   poolActiveBindGen, surfWriting, pendingCommits, activeBlits, wsTornRead>>

(* MainActor `discardUnappliedLease`: task cancelled after worker `FinishBlit` releases only `s`,
   leaving any currently displayed surface owned and intact. *)
DiscardUnappliedLease(l) ==
    /\ l \in readyLeases
    /\ LET c == l[1]
           s == l[4]
       IN
       /\ readyLeases' = readyLeases \ {l}
       /\ surfOwner' = [surfOwner EXCEPT ![s] =
                           IF surfOwner[s] = c /\ cellLayerSurf[c] # s /\ ~surfWriting[s] THEN 0 ELSE surfOwner[s]]
       /\ surfItem' = [surfItem EXCEPT ![s] = IF panelState # "open" /\ ~surfWriting[s] THEN 0 ELSE surfItem[s]]
       /\ surfPixels' = [surfPixels EXCEPT ![s] = IF panelState # "open" /\ ~surfWriting[s] THEN 0 ELSE surfPixels[s]]
    /\ UNCHANGED <<panelState, cellItem, cellBindGen, cellLayerSurf, cellLayerRectItem,
                   cellNeedsCommit, poolActiveBindItem, poolActiveBindGen, surfWriting, wsInUse,
                   pendingCommits, activeBlits, wsTornRead, wrongPixelsDisplayed>>

(* WindowServer finishes compositing a frame and releases its read lock on an undisplayed surface. *)
WindowServerRelease(s) ==
    /\ s \in Surfaces
    /\ wsInUse[s]
    /\ \A c \in Cells : cellLayerSurf[c] # s
    /\ wsInUse' = [wsInUse EXCEPT ![s] = FALSE]
    /\ UNCHANGED <<panelState, cellItem, cellBindGen, cellLayerSurf, cellLayerRectItem,
                   cellNeedsCommit, poolActiveBindItem, poolActiveBindGen, surfOwner, surfItem,
                   surfPixels, surfWriting, pendingCommits, activeBlits, readyLeases, wsTornRead,
                   wrongPixelsDisplayed>>

(* Panel begins deterministic teardown (`drainAndReleaseAll`). *)
StartClose ==
    /\ panelState = "open"
    /\ panelState' = "closing"
    /\ cellItem' = [c \in Cells |-> 0]
    /\ cellLayerSurf' = [c \in Cells |-> 0]
    /\ cellLayerRectItem' = [c \in Cells |-> 0]
    /\ cellNeedsCommit' = [c \in Cells |-> FALSE]
    /\ poolActiveBindItem' = [c \in Cells |-> 0]
    /\ surfOwner' = [s \in Surfaces |-> 0]
    /\ surfItem' = [s \in Surfaces |-> IF surfWriting[s] THEN surfItem[s] ELSE 0]
    /\ surfPixels' = [s \in Surfaces |-> IF surfWriting[s] THEN surfPixels[s] ELSE 0]
    /\ UNCHANGED <<cellBindGen, poolActiveBindGen, surfWriting, wsInUse,
                   pendingCommits, activeBlits, readyLeases, wsTornRead, wrongPixelsDisplayed>>

(* Teardown completes once all pending commits, active CPU blits, and ready leases have drained. *)
FinishClose ==
    /\ panelState = "closing"
    /\ pendingCommits = {}
    /\ activeBlits = {}
    /\ readyLeases = {}
    /\ panelState' = "closed"
    /\ surfOwner' = [s \in Surfaces |-> 0]
    /\ surfItem' = [s \in Surfaces |-> 0]
    /\ surfPixels' = [s \in Surfaces |-> 0]
    /\ UNCHANGED <<cellItem, cellBindGen, cellLayerSurf, cellLayerRectItem, cellNeedsCommit,
                   poolActiveBindItem, poolActiveBindGen, surfWriting, wsInUse,
                   pendingCommits, activeBlits, readyLeases, wsTornRead, wrongPixelsDisplayed>>

Next ==
    \/ \E c \in Cells, i \in Items : BindCellCold(c, i)
    \/ \E c \in Cells, i \in Items, s \in Surfaces : BindCellWarmHit(c, i, s)
    \/ \E c \in Cells : RebindSameItemUpgrade(c) \/ RetireCell(c) \/ SpawnCommit(c)
    \/ \E req \in pendingCommits, s \in Surfaces : ReserveAndBlit(req, s)
    \/ \E req \in pendingCommits : DropStaleCommit(req)
    \/ \E b \in activeBlits : FinishBlit(b)
    \/ \E l \in readyLeases : ActivateLease(l) \/ DiscardUnappliedLease(l)
    \/ \E s \in Surfaces : WindowServerRelease(s)
    \/ StartClose
    \/ FinishClose

Fairness ==
    /\ WF_vars(\E req \in pendingCommits : DropStaleCommit(req))
    /\ WF_vars(\E b \in activeBlits : FinishBlit(b))
    /\ WF_vars(\E l \in readyLeases : DiscardUnappliedLease(l))
    /\ WF_vars(FinishClose)

Spec == Init /\ [][Next]_vars /\ Fairness

(* --- Safety Invariants --- *)

DisplayedImageMatchesBoundItem ==
    /\ ~wrongPixelsDisplayed
    /\ \A c \in Cells :
           cellLayerSurf[c] # 0 =>
               /\ cellItem[c] # 0
               /\ surfPixels[cellLayerSurf[c]] = cellItem[c]
               /\ cellLayerRectItem[c] = cellItem[c]

NoCrossCardAliasing ==
    \A c1, c2 \in Cells :
        (c1 # c2 /\ cellLayerSurf[c1] # 0) => cellLayerSurf[c1] # cellLayerSurf[c2]

NoWriteToDisplayedSurface ==
    \A s \in Surfaces :
        surfWriting[s] => (\A c \in Cells : cellLayerSurf[c] # s)

NoWindowServerTornRead ==
    ~wsTornRead

DisplayedSurfaceIsOwnedByCell ==
    \A c \in Cells :
        cellLayerSurf[c] # 0 => surfOwner[cellLayerSurf[c]] = c

CleanPanelClose ==
    (panelState = "closed") =>
        /\ \A c \in Cells : cellLayerSurf[c] = 0 /\ cellItem[c] = 0
        /\ \A s \in Surfaces : surfOwner[s] = 0 /\ ~surfWriting[s] /\ surfPixels[s] = 0
        /\ activeBlits = {}
        /\ readyLeases = {}
        /\ pendingCommits = {}

SafetyInvariant ==
    /\ DisplayedImageMatchesBoundItem
    /\ NoCrossCardAliasing
    /\ NoWriteToDisplayedSurface
    /\ NoWindowServerTornRead
    /\ DisplayedSurfaceIsOwnedByCell
    /\ CleanPanelClose

(* --- Temporal Liveness --- *)

PanelCloseAlwaysCompletes ==
    (panelState = "closing") ~> (panelState = "closed")
=============================================================================
