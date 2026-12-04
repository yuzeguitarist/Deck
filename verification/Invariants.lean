import Std

set_option warningAsError true

namespace DeckVerification

-- AIStreamingTextAccumulator.compactedSegments models each finished line as a list
-- of text units. The caller has already separated the tail and clamped the limit.
namespace Streaming

variable {Unit : Type}

def compact (limit : Nat) (lines : List (List Unit)) : List (List Unit) :=
  if lines.length > limit then
    let overflow := lines.length - limit + 1
    (lines.take overflow).flatten :: lines.drop overflow
  else
    lines

theorem compactLength (limit : Nat) (lines : List (List Unit)) (positive : 0 < limit) :
    (compact limit lines).length = min limit lines.length := by
  unfold compact
  split <;> simp only [List.length_cons, List.length_drop, Nat.min_def] <;> split <;> omega

theorem compactReassembles (limit : Nat) (lines : List (List Unit)) (tail : List Unit) :
    (compact limit lines).flatten ++ tail = lines.flatten ++ tail := by
  unfold compact
  split
  · simp only [List.flatten_cons]
    rw [← List.flatten_append, List.take_append_drop]
  · rfl

theorem stableTokenCounts (prior chunk : List Unit) (isLF : Unit → Bool) :
    (prior ++ chunk).length = prior.length + chunk.length ∧
    (prior ++ chunk).countP isLF = prior.countP isLF + chunk.countP isLF := by
  simp

end Streaming

-- DeckSQLManager.RowCursor and the timestamp/id predicates in fetchListPage and
-- fetchListNewerPage. Lean integers embed SQLite's signed 64-bit keys exactly here:
-- the model compares them without doing arithmetic on stored keys.
namespace Pagination

structure Key where
  timestamp : Int
  id : Int
  deriving DecidableEq

def older (row cursor : Key) : Prop :=
  row.timestamp < cursor.timestamp ∨ (row.timestamp = cursor.timestamp ∧ row.id < cursor.id)

instance (row cursor : Key) : Decidable (older row cursor) :=
  inferInstanceAs (Decidable (_ ∨ (_ ∧ _)))

def newer (row cursor : Key) : Prop :=
  row.timestamp > cursor.timestamp ∨ (row.timestamp = cursor.timestamp ∧ row.id > cursor.id)

theorem cursorDirection (row cursor : Key) : newer row cursor ↔ older cursor row := by
  simp only [newer, older]
  omega

theorem cursorTransitive {a b c : Key} (ab : older a b) (bc : older b c) : older a c := by
  unfold older at *
  omega

theorem cursorIrreflexive (row : Key) : ¬ older row row := by
  unfold older
  omega

theorem cursorTotal (a b : Key) : older a b ∨ a = b ∨ older b a := by
  obtain ⟨ta, ia⟩ := a
  obtain ⟨tb, ib⟩ := b
  simp only [older, Key.mk.injEq]
  omega

-- An ordered snapshot can be decomposed at its last fetched row. Strict cursor
-- filtering recovers exactly the remainder, including rows with equal timestamps.
private theorem exactRemainder {Row : Type} {before : Row → Row → Prop}
    [∀ a b, Decidable (before a b)] (asymmetric : ∀ a b, before a b → ¬ before b a)
    (past : List Row) (cursor : Row) (suffix : List Row)
    (ordered : (past ++ cursor :: suffix).Pairwise fun a b => before b a) :
    (past ++ cursor :: suffix).filter (fun row => decide (before row cursor)) = suffix := by
  have ⟨_, orderedTail, separated⟩ := List.pairwise_append.mp ordered
  have noneBefore : past.filter (fun row => decide (before row cursor)) = [] := by
    apply List.filter_eq_nil_iff.mpr
    intro row member
    simp only [decide_eq_true_eq]
    exact asymmetric cursor row (separated row member cursor (by simp))
  have allAfter : suffix.filter (fun row => decide (before row cursor)) = suffix := by
    apply List.filter_eq_self.mpr
    intro row member
    exact decide_eq_true (List.pairwise_cons.mp orderedTail |>.1 row member)
  have skipCursor : ¬ before cursor cursor := fun h => asymmetric cursor cursor h h
  simp [List.filter_append, noneBefore, allAfter, skipCursor]

theorem olderPageRemainder (past : List Key) (cursor : Key) (suffix : List Key)
    (ordered : (past ++ cursor :: suffix).Pairwise fun a b => older b a) :
    (past ++ cursor :: suffix).filter (fun row => decide (older row cursor)) = suffix :=
  exactRemainder (fun a _ ab ba => cursorIrreflexive a (cursorTransitive ab ba)) past cursor suffix ordered

theorem newerPageRemainder (past : List Key) (cursor : Key) (suffix : List Key)
    (ordered : (past ++ cursor :: suffix).Pairwise older) :
    (past ++ cursor :: suffix).filter (fun row => decide (older cursor row)) = suffix :=
  exactRemainder (fun a _ ab ba => cursorIrreflexive a (cursorTransitive ba ab)) past cursor suffix ordered

theorem nextOlderPageIsUnscanned (rows : List Key) (limit : Nat) (cursor : Key)
    (ordered : rows.Pairwise fun a b => older b a)
    (fetched : (rows.take limit).getLast? = some cursor) :
    rows.filter (fun row => decide (older row cursor)) = rows.drop limit := by
  obtain ⟨past, lastFetched⟩ := List.getLast?_eq_some_iff.mp fetched
  have splitAtCursor : rows = past ++ cursor :: rows.drop limit := by
    calc
      rows = rows.take limit ++ rows.drop limit := (List.take_append_drop limit rows).symm
      _ = past ++ cursor :: rows.drop limit := by rw [lastFetched, List.append_assoc]; rfl
  calc
    rows.filter (fun row => decide (older row cursor)) =
        (past ++ cursor :: rows.drop limit).filter (fun row => decide (older row cursor)) :=
      congrArg (List.filter (fun row => decide (older row cursor))) splitAtCursor
    _ = rows.drop limit := olderPageRemainder past cursor (rows.drop limit) (splitAtCursor ▸ ordered)

-- The in-memory rule runs after fetching a raw slice. Advancing by the raw cursor
-- and combining filtered slices is equivalent to filtering the unsliced snapshot.
theorem filteringAcrossPages {Row : Type} (keep : Row → Bool) (limit : Nat) (rows : List Row) :
    (rows.take limit).filter keep ++ (rows.drop limit).filter keep = rows.filter keep := by
  rw [← List.filter_append, List.take_append_drop]

theorem positivePageAdvances {Row : Type} (limit : Nat) (rows : List Row)
    (positive : 0 < limit) (remaining : rows ≠ []) : (rows.drop limit).length < rows.length := by
  have nonempty : rows.length ≠ 0 := fun h => remaining (List.length_eq_zero_iff.mp h)
  simp only [List.length_drop]
  omega

theorem displayedPrefixHasMore {Row : Type} (page : Nat) (eligible : List Row) :
    (eligible.take page).length < eligible.length ↔ eligible.drop page ≠ [] := by
  change _ ↔ ¬(eligible.drop page = [])
  rw [← List.length_eq_zero_iff, List.length_take, List.length_drop, Nat.min_def]
  split <;> omega

-- False/true model only rule rejection/acceptance; the rows can still have
-- distinct keys. Every finite cap can return an empty visible page before a match.
theorem cappedRuleScanCounterexample (cap : Nat) :
    ∃ (rows : List Bool),
      (rows.take cap).length = cap ∧ (rows.take cap).filter id = [] ∧
      (rows.drop cap).filter id = [true] := by
  refine ⟨List.replicate cap false ++ [true], ?_⟩
  have prefixSize : (List.replicate cap false).length = cap := by simp
  rw [List.take_append_of_le_length (by omega), List.drop_append_of_le_length (by omega)]
  simp

-- The prior suffix(page) discarded the oldest row when a full page followed it.
theorem tailSuffixOmitsOldest {Row : Type} (oldest : Row) (newerRows : List Row)
    (page : Nat) (size : newerRows.length = page) (unique : oldest ∉ newerRows) :
    oldest ∉ (oldest :: newerRows).drop ((oldest :: newerRows).length - page) := by
  have dropsOldest : (oldest :: newerRows).length - page = 1 := by
    simp only [List.length_cons]
    omega
  rw [dropsOldest]
  exact unique

-- Ascending eligible rows are the reverse of the global display order. Take the
-- oldest prefix in that direction before reversing it for display.
theorem oldestPageKeepsOldest {Row : Type} (oldest : Row) (newerRows : List Row)
    (page : Nat) (positive : 0 < page) : oldest ∈ ((oldest :: newerRows).take page).reverse := by
  cases page with
  | zero => omega
  | succ page => simp

end Pagination

-- SmartTextService.syntaxViewportWindow arithmetic after checkpoint selection.
-- Coordinates are UTF-16 offsets; rangeEnd is Swift's NSMaxRange(range).
namespace SyntaxViewport

-- `low` is a qualifying checkpoint, and every index above `high` is too late.
def retained (offset : Nat → Int) (location : Int) (last low high : Nat) : Prop :=
  low ≤ high ∧ high ≤ last ∧ offset low ≤ location ∧
    ∀ index, high < index → index ≤ last → location < offset index

def upperMidpoint (low high : Nat) : Nat := (low + high + 1) / 2

theorem checkpointSearchStart (offset : Nat → Int) (location : Int) (last : Nat)
    (startsBeforeRange : offset 0 ≤ location) : retained offset location last 0 last := by
  exact ⟨Nat.zero_le last, Nat.le_refl last, startsBeforeRange, fun _ above within => by omega⟩

theorem checkpointSearchStep (offset : Nat → Int) (location : Int) (last low high : Nat)
    (sorted : ∀ a b, a ≤ b → b ≤ last → offset a ≤ offset b)
    (window : retained offset location last low high) (continues : low < high) :
    let mid := upperMidpoint low high
    let next := if offset mid ≤ location then (mid, high) else (low, mid - 1)
    retained offset location last next.1 next.2 ∧ next.2 - next.1 < high - low := by
  obtain ⟨_, within, qualifies, excluded⟩ := window
  have midpointInside : low < upperMidpoint low high ∧ upperMidpoint low high ≤ high := by
    unfold upperMidpoint
    omega
  dsimp only
  split
  · rename_i qualifiesMid
    exact ⟨⟨midpointInside.2, within, qualifiesMid, excluded⟩, by omega⟩
  · rename_i missesMid
    refine ⟨⟨by omega, by omega, qualifies, ?_⟩, by omega⟩
    intro index beyond boundedIndex
    have midBefore : upperMidpoint low high ≤ index := by omega
    have ordered := sorted _ _ midBefore boundedIndex
    omega

theorem checkpointSearchDone (offset : Nat → Int) (location : Int) (last selected : Nat)
    (window : retained offset location last selected selected) :
    selected ≤ last ∧ offset selected ≤ location ∧
      ∀ index, index ≤ last → offset index ≤ location → index ≤ selected := by
  obtain ⟨_, within, qualifies, excluded⟩ := window
  exact ⟨within, qualifies, fun index bound fits => by
    by_cases earlier : index ≤ selected
    · exact earlier
    · have tooLate := excluded index (by omega) bound
      omega⟩

def start (checkpoint context : Int) : Int := max 0 (checkpoint - context)

def finish (documentLength stop lookahead : Int) : Int := min documentLength (stop + lookahead)

def length (checkpoint context documentLength stop lookahead : Int) : Int :=
  max 0 (finish documentLength stop lookahead - start checkpoint context)

theorem copyContainsRange (checkpoint rangeStart rangeEnd stop documentLength context lookahead : Int)
    (validStart : 0 ≤ checkpoint) (resumesBeforeRange : checkpoint ≤ rangeStart)
    (validRange : rangeStart ≤ rangeEnd) (stopsAfterRange : rangeEnd ≤ stop)
    (contextNonnegative : 0 ≤ context) (lookaheadNonnegative : 0 ≤ lookahead)
    (validEnd : stop ≤ documentLength) :
    0 ≤ start checkpoint context ∧
    start checkpoint context ≤ checkpoint ∧
    rangeEnd ≤ start checkpoint context + length checkpoint context documentLength stop lookahead ∧
    start checkpoint context + length checkpoint context documentLength stop lookahead ≤ documentLength := by
  unfold length start finish
  simp only [Int.min_def, Int.max_def]
  split <;> split <;> (split <;> omega)

end SyntaxViewport

-- ClipboardService.checkForChangesInternal successful completion. `previous` is
-- the tracked count before async processing; `tracked` is its value on return.
-- `system` can have changed independently while the task was suspended.
namespace ClipboardCapture

def acknowledge (previous tracked snapshot : Int) : Int :=
  if tracked = previous then snapshot else tracked

def pendingAfterCapture (pending paused : Bool) (system acknowledged : Int) : Bool :=
  if !paused && decide (system ≠ acknowledged) then true else pending

theorem unchangedTrackerAcknowledgesSnapshot (previous snapshot : Int) :
    acknowledge previous previous snapshot = snapshot := by
  simp [acknowledge]

theorem changedTrackerPreservesExplicitAcknowledgment (previous tracked snapshot : Int)
    (explicitAck : tracked ≠ previous) : acknowledge previous tracked snapshot = tracked := by
  simp [acknowledge, explicitAck]

theorem unseenGenerationSchedulesCheck (previous snapshot system : Int) (pending : Bool)
    (unseen : system ≠ snapshot) :
    pendingAfterCapture pending false system (acknowledge previous previous snapshot) = true := by
  simp [pendingAfterCapture, acknowledge, unseen]

theorem acknowledgedGenerationKeepsExistingPending (previous tracked snapshot : Int) (pending : Bool)
    (explicitAck : tracked ≠ previous) :
    pendingAfterCapture pending false tracked (acknowledge previous tracked snapshot) = pending := by
  simp [pendingAfterCapture, acknowledge, explicitAck]

theorem pausedCaptureKeepsExistingPending (pending : Bool) (system acknowledged : Int) :
    pendingAfterCapture pending true system acknowledged = pending := by
  simp [pendingAfterCapture]

-- Under the old tail assignment the tracker becomes generation 12 despite only
-- processing generation 11. The poller's inequality guard then sees no work.
theorem unconditionalSystemCountSkipsUnseen :
    ∃ (previous snapshot system : Int), previous < snapshot ∧ snapshot < system ∧
      pendingAfterCapture false false system system = false ∧
      pendingAfterCapture false false system (acknowledge previous previous snapshot) = true := by
  exact ⟨10, 11, 12, by decide⟩

end ClipboardCapture
end DeckVerification
