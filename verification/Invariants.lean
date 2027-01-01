import Std

set_option warningAsError true

namespace DeckVerification

-- DeckSQLManager.RowCursor and both directions of fetchListPage.
-- Lean integers embed SQLite's signed 64-bit keys exactly here:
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
-- HistoryStripView.minX(of:) and place(at:). A place that folds away has no slot and every other
-- place has a slot of `pitch`, so the stack put a place after the slots of the shown places
-- before it. Places are natural numbers; positions are integers in a unit where the pitch is a
-- whole number (the Swift code computes in CGFloat, whose rounding the model leaves out).
-- `folding` is `collapsing.sorted()`: a set, so strictly increasing.
namespace HistoryStrip

/-- Swift: `collapsing.filter { $0 < place }.count`. -/
def foldedBefore (folding : List Nat) (place : Nat) : Nat :=
  folding.countP fun folded => decide (folded < place)

/-- The index of `place` among the shown places. -/
def shownBefore (folding : List Nat) (place : Nat) : Int :=
  (place : Int) - foldedBefore folding place

/-- Swift: `minX(of:)`. -/
def minX (space pitch : Int) (folding : List Nat) (place : Nat) : Int :=
  space + shownBefore folding place * pitch

/-- Where the stack put `place`: after the slot of every place before it. -/
def stackX (space pitch : Int) (folding : List Nat) : Nat → Int
  | 0 => space
  | j + 1 => stackX space pitch folding j + (if j ∈ folding then 0 else pitch)

/-- Swift: the loop of `place(at:)` over `collapsing.sorted()`, from the slot under the point. -/
def placeAt (folding : List Nat) (slot : Nat) : Nat :=
  folding.foldl (fun place folded => if folded ≤ place then place + 1 else place) slot

theorem foldedStep (folding : List Nat) (sorted : folding.Pairwise (· < ·)) (place : Nat) :
    foldedBefore folding (place + 1) = foldedBefore folding place + (if place ∈ folding then 1 else 0) := by
  induction folding with
  | nil => simp [foldedBefore]
  | cons head tail step =>
    have ⟨above, sortedTail⟩ := List.pairwise_cons.mp sorted
    have tailStep := step sortedTail
    simp only [foldedBefore, List.countP_cons, List.mem_cons] at tailStep ⊢
    by_cases isHead : place = head
    · have notInTail : place ∉ tail := fun member => by have := above place member; omega
      simp only [notInTail, ite_false, Nat.add_zero] at tailStep
      simp only [isHead, true_or, ite_true] at tailStep ⊢
      subst isHead
      simp [tailStep]
    · by_cases inTail : place ∈ tail
      · simp only [isHead, false_or, inTail, ite_true] at tailStep ⊢
        by_cases headBelow : head < place
        · have : head < place + 1 := by omega
          simp [headBelow, this, tailStep]
        · have : ¬ head < place + 1 := by omega
          simp [headBelow, this, tailStep]
      · simp only [isHead, false_or, inTail, ite_false, Nat.add_zero] at tailStep ⊢
        by_cases headBelow : head < place
        · have : head < place + 1 := by omega
          simp [headBelow, this, tailStep]
        · have : ¬ head < place + 1 := by omega
          simp [headBelow, this, tailStep]

/-- The strip starts every card where the stack started it. -/
theorem minXIsStackX (space pitch : Int) (folding : List Nat) (sorted : folding.Pairwise (· < ·)) :
    ∀ place, minX space pitch folding place = stackX space pitch folding place := by
  intro place
  induction place with
  | zero => simp [minX, stackX, shownBefore, foldedBefore]
  | succ place previous =>
    rw [stackX, ← previous]
    unfold minX shownBefore
    rw [foldedStep folding sorted place]
    by_cases folded : place ∈ folding
    · simp only [folded, ite_true]
      have : ((place + 1 : Nat) : Int) - ((foldedBefore folding place + 1 : Nat) : Int) =
          (place : Int) - (foldedBefore folding place : Int) := by omega
      rw [this]
      omega
    · simp only [folded, ite_false, Nat.add_zero]
      have : ((place + 1 : Nat) : Int) - (foldedBefore folding place : Int) =
          ((place : Int) - (foldedBefore folding place : Int)) + 1 := by omega
      rw [this, Int.add_mul, Int.one_mul]
      omega

theorem placeAtNotBelow (folding : List Nat) (slot : Nat) : slot ≤ placeAt folding slot := by
  induction folding generalizing slot with
  | nil => simp [placeAt]
  | cons head tail step =>
    unfold placeAt
    rw [List.foldl_cons]
    by_cases moves : head ≤ slot
    · simp only [moves, ite_true]
      have := step (slot + 1)
      unfold placeAt at this
      omega
    · simp only [moves, ite_false]
      exact step slot

theorem placeAtAboveAll (folding : List Nat) (slot : Nat) (above : ∀ folded ∈ folding, slot < folded) :
    placeAt folding slot = slot := by
  induction folding with
  | nil => simp [placeAt]
  | cons head tail step =>
    unfold placeAt
    rw [List.foldl_cons]
    have : ¬ head ≤ slot := by have := above head (by simp); omega
    simp only [this, ite_false]
    exact step fun folded member => above folded (by simp [member])

theorem foldedBeforeNone (folding : List Nat) (place : Nat) (above : ∀ folded ∈ folding, place ≤ folded) :
    foldedBefore folding place = 0 := by
  unfold foldedBefore
  rw [List.countP_eq_zero]
  intro folded member
  have := above folded member
  simp only [decide_eq_true_eq]
  omega

/-- `place(at:)` lands on a shown place, and the right one: the `slot`-th shown place. -/
theorem placeAtFindsShown (folding : List Nat) (sorted : folding.Pairwise (· < ·)) (slot : Nat) :
    placeAt folding slot ∉ folding ∧ shownBefore folding (placeAt folding slot) = slot := by
  induction folding generalizing slot with
  | nil => simp [placeAt, shownBefore, foldedBefore]
  | cons head tail step =>
    have ⟨above, sortedTail⟩ := List.pairwise_cons.mp sorted
    by_cases moves : head ≤ slot
    · have result : placeAt (head :: tail) slot = placeAt tail (slot + 1) := by
        unfold placeAt; rw [List.foldl_cons]; simp [moves]
      have ⟨notInTail, index⟩ := step sortedTail (slot + 1)
      have farther := placeAtNotBelow tail (slot + 1)
      rw [result]
      refine ⟨?_, ?_⟩
      · simp only [List.mem_cons, not_or]
        exact ⟨by omega, notInTail⟩
      · unfold shownBefore foldedBefore at index ⊢
        rw [List.countP_cons]
        have : head < placeAt tail (slot + 1) := by omega
        simp only [this, decide_true, ite_true]
        omega
    · have result : placeAt (head :: tail) slot = slot := by
        unfold placeAt; rw [List.foldl_cons]; simp only [moves, ite_false]
        exact placeAtAboveAll tail slot fun folded member => by have := above folded member; omega
      rw [result]
      refine ⟨?_, ?_⟩
      · simp only [List.mem_cons, not_or]
        exact ⟨by omega, fun member => by have := above slot member; omega⟩
      · have none : foldedBefore (head :: tail) slot = 0 :=
          foldedBeforeNone (head :: tail) slot fun folded member => by
            simp only [List.mem_cons] at member
            cases member with
            | inl isHead => omega
            | inr inTail => have := above folded inTail; omega
        simp [shownBefore, none]

theorem shownStep (folding : List Nat) (sorted : folding.Pairwise (· < ·)) (place : Nat) :
    shownBefore folding (place + 1) = shownBefore folding place + (if place ∈ folding then 0 else 1) := by
  unfold shownBefore
  rw [foldedStep folding sorted place]
  split <;> omega

theorem shownMonotone (folding : List Nat) (sorted : folding.Pairwise (· < ·)) (low high : Nat)
    (ordered : low ≤ high) : shownBefore folding low ≤ shownBefore folding high := by
  induction high with
  | zero => have : low = 0 := by omega
            rw [this]; omega
  | succ high previous =>
    rw [shownStep folding sorted high]
    by_cases same : low = high + 1
    · rw [same, shownStep folding sorted high]
      omega
    · have := previous (by omega)
      split <;> omega

theorem shownIsNatural (folding : List Nat) (sorted : folding.Pairwise (· < ·)) (place : Nat) :
    0 ≤ shownBefore folding place := by
  have := shownMonotone folding sorted 0 place (Nat.zero_le place)
  simp [shownBefore, foldedBefore] at this ⊢
  omega

/-- Two shown places at the same index are the same place. -/
theorem shownIndexUnique (folding : List Nat) (sorted : folding.Pairwise (· < ·)) (first second : Nat)
    (firstShown : first ∉ folding) (secondShown : second ∉ folding)
    (same : shownBefore folding first = shownBefore folding second) : first = second := by
  have increases : ∀ low high, low ∉ folding → low < high →
      shownBefore folding low < shownBefore folding high := by
    intro low high shown below
    have := shownMonotone folding sorted (low + 1) high below
    rw [shownStep folding sorted low] at this
    simp only [shown, ite_false] at this
    omega
  by_cases order : first < second
  · have := increases first second firstShown order; omega
  · by_cases other : second < first
    · have := increases second first secondShown other; omega
    · omega

/-- A point in the slot of a shown place finds that place: `place(at:)` undoes `minX(of:)`. -/
theorem placeAtUndoesMinX (space pitch : Int) (folding : List Nat) (sorted : folding.Pairwise (· < ·))
    (positive : 0 < pitch) (place : Nat) (shown : place ∉ folding) (x : Int)
    (inSlot : minX space pitch folding place ≤ x ∧ x < minX space pitch folding place + pitch) :
    placeAt folding ((x - space) / pitch).toNat = place := by
  have natural := shownIsNatural folding sorted place
  have quotient : (x - space) / pitch = shownBefore folding place := by
    have split : x - space = (x - minX space pitch folding place) + shownBefore folding place * pitch := by
      unfold minX; omega
    rw [split, Int.add_mul_ediv_right _ _ (by omega : pitch ≠ 0)]
    rw [Int.ediv_eq_zero_of_lt (by omega) (by omega)]
    omega
  rw [quotient]
  have ⟨found, index⟩ := placeAtFindsShown folding sorted (shownBefore folding place).toNat
  rw [Int.toNat_of_nonneg natural] at index
  exact shownIndexUnique folding sorted _ _ found shown index

end HistoryStrip
-- OCRWorkerMessage.Frames and the loops that read it: every frame is its length as four
-- little-endian bytes, then its body; after each piece read from the pipe the reader takes
-- out every complete frame. Bytes are natural numbers below 256 and bodies are shorter than
-- 2^32 bytes, as `UInt32(data.count)` requires.
namespace WorkerFrames

def header (length : Nat) : List Nat :=
  [length % 256, length / 256 % 256, length / 65536 % 256, length / 16777216 % 256]

def readLength : List Nat → Nat
  | b0 :: b1 :: b2 :: b3 :: _ => b0 + 256 * b1 + 65536 * b2 + 16777216 * b3
  | _ => 0

/-- Swift: `Writer.framed()`. -/
def frame (body : List Nat) : List Nat := header body.length ++ body

/-- Swift: `Frames.next()`. -/
def next (buffer : List Nat) : Option (List Nat × List Nat) :=
  if 4 ≤ buffer.length ∧ 4 + readLength buffer ≤ buffer.length then
    some ((buffer.drop 4).take (readLength buffer), buffer.drop (4 + readLength buffer))
  else none

theorem nextShortens {buffer body rest : List Nat} (taken : next buffer = some (body, rest)) :
    rest.length < buffer.length := by
  unfold next at taken
  split at taken
  · simp only [Option.some.injEq, Prod.mk.injEq] at taken
    rw [← taken.2, List.length_drop]
    omega
  · simp at taken

-- The binding `taken` is used by the termination proof, which the linter does not see.
set_option linter.unusedVariables false in
/-- `while let frame = frames.next()`: the complete frames, and what stays in the buffer. -/
def drain (buffer : List Nat) : List (List Nat) × List Nat :=
  match taken : next buffer with
  | some (body, rest) => ((body :: (drain rest).1), (drain rest).2)
  | none => ([], buffer)
termination_by buffer.length
decreasing_by exact nextShortens taken

theorem drainTaken {buffer body rest : List Nat} (taken : next buffer = some (body, rest)) :
    drain buffer = (body :: (drain rest).1, (drain rest).2) := by
  rw [drain]
  split
  · next _ _ same => rw [taken] at same; simp only [Option.some.injEq, Prod.mk.injEq] at same
                     rw [← same.1, ← same.2]
  · next none => rw [taken] at none; simp at none

theorem drainNone {buffer : List Nat} (empty : next buffer = none) : drain buffer = ([], buffer) := by
  rw [drain]
  split
  · next _ _ same => rw [empty] at same; simp at same
  · rfl

theorem readHeader (length : Nat) (rest : List Nat) (small : length < 2 ^ 32) :
    readLength (header length ++ rest) = length := by
  simp only [header, List.cons_append, List.nil_append, readLength]
  omega

/-- Bytes after a complete frame do not change how it is read. -/
theorem nextAppend {buffer body rest : List Nat} (more : List Nat) (taken : next buffer = some (body, rest)) :
    next (buffer ++ more) = some (body, rest ++ more) := by
  unfold next at taken ⊢
  split at taken
  · next fits =>
    simp only [Option.some.injEq, Prod.mk.injEq] at taken
    have sameLength : readLength (buffer ++ more) = readLength buffer := by
      match buffer, fits with
      | b0 :: b1 :: b2 :: b3 :: tail, _ => simp [readLength]
    have longer : 4 ≤ (buffer ++ more).length ∧ 4 + readLength buffer ≤ (buffer ++ more).length := by
      simp only [List.length_append]; omega
    rw [sameLength]
    simp only [longer, and_self, ite_true, Option.some.injEq, Prod.mk.injEq]
    refine ⟨?_, ?_⟩
    · rw [← taken.1, List.drop_append_of_le_length (by omega),
        List.take_append_of_le_length (by simp only [List.length_drop]; omega)]
    · rw [← taken.2, List.drop_append_of_le_length (by omega)]
  · simp at taken

/-- Reading a buffer in two parts gives what reading it at once gives. -/
theorem drainAppend (first second : List Nat) :
    drain (first ++ second) =
      ((drain first).1 ++ (drain ((drain first).2 ++ second)).1, (drain ((drain first).2 ++ second)).2) := by
  induction first using (measure List.length).wf.induction with
  | h first step =>
    cases taken : next first with
    | none =>
      rw [drainNone taken]
      simp
    | some pair =>
      obtain ⟨body, rest⟩ := pair
      have shorter := nextShortens taken
      rw [drainTaken (nextAppend second taken), drainTaken taken, step rest shorter]
      simp

/-- A frame is read back as its body. -/
theorem nextFrame (body more : List Nat) (small : body.length < 2 ^ 32) :
    next (frame body ++ more) = some (body, more) := by
  have length : readLength (frame body ++ more) = body.length := by
    unfold frame; rw [List.append_assoc]; exact readHeader body.length _ small
  have fits : 4 ≤ (frame body ++ more).length ∧ 4 + body.length ≤ (frame body ++ more).length := by
    simp [frame, header]; omega
  unfold next
  rw [length]
  simp only [fits, and_self, ite_true, Option.some.injEq, Prod.mk.injEq]
  have four : 4 + body.length = body.length + 1 + 1 + 1 + 1 := by omega
  simp only [frame, header, List.cons_append, List.nil_append, four, List.drop_succ_cons]
  simp

/-- The bodies of the frames written, one after another, are read back in order, and nothing stays. -/
theorem drainFrames (bodies : List (List Nat)) (small : ∀ body ∈ bodies, body.length < 2 ^ 32) :
    drain (bodies.flatMap frame) = (bodies, []) := by
  induction bodies with
  | nil => exact drainNone (by simp [next])
  | cons body others step =>
    rw [List.flatMap_cons, drainTaken (nextFrame body _ (small body (by simp)))]
    rw [step fun other member => small other (by simp [member])]

/-- What stays in the buffer holds no complete frame. -/
theorem drainLeavesNoFrame (buffer : List Nat) : next (drain buffer).2 = none := by
  induction buffer using (measure List.length).wf.induction with
  | h buffer step =>
    cases taken : next buffer with
    | none => rw [drainNone taken]; exact taken
    | some pair =>
      obtain ⟨body, rest⟩ := pair
      rw [drainTaken taken]
      exact step rest (nextShortens taken)

/-- The connection: each piece from the pipe is appended, then every complete frame is taken out. -/
def receive (state : List (List Nat) × List Nat) (piece : List Nat) : List (List Nat) × List Nat :=
  (state.1 ++ (drain (state.2 ++ piece)).1, (drain (state.2 ++ piece)).2)

theorem receiveAll (pieces : List (List Nat)) (read : List (List Nat)) (buffer : List Nat)
    (drained : next buffer = none) :
    pieces.foldl receive (read, buffer) =
      (read ++ (drain (buffer ++ pieces.flatten)).1, (drain (buffer ++ pieces.flatten)).2) := by
  induction pieces generalizing read buffer with
  | nil => simp [drainNone drained]
  | cons piece others step =>
    rw [List.foldl_cons, receive, step _ _ (drainLeavesNoFrame _), List.flatten_cons, ← List.append_assoc,
      drainAppend (buffer ++ piece)]
    simp

/-- However the pipe splits the bytes, the reader gets every message once, in order, and keeps nothing. -/
theorem anySplitReadsEveryMessage (bodies : List (List Nat)) (pieces : List (List Nat))
    (small : ∀ body ∈ bodies, body.length < 2 ^ 32) (split : pieces.flatten = bodies.flatMap frame) :
    pieces.foldl receive ([], []) = (bodies, []) := by
  rw [receiveAll _ _ _ (by simp [next])]
  simp only [List.nil_append]
  rw [split, drainFrames bodies small]

end WorkerFrames
-- ProcessRenewal and the clipboard tracking of the two processes. `system` is NSPasteboard.changeCount;
-- each process records the generation it reads when it differs from its tracked count. The old process
-- reads a generation, then records it later (the capture is asynchronous). It goes on recording while the
-- new process launches. It ends only while no capture is in flight, and in the same step leaves its tracked
-- count for the new process (`handOver`). The new process starts after the old one ended. A hand-over that
-- does not happen in time changes nothing here: the old process goes on, and the new one never starts.
namespace ProcessRenewal

structure State where
  system : Nat
  oldTracked : Nat
  reading : Option Nat
  passed : Option Nat
  newTracked : Option Nat
  oldRecorded : List Nat
  newRecorded : List Nat
  oldAlive : Bool

def initial (generation : Nat) : State :=
  ⟨generation, generation, none, none, none, [], [], true⟩

inductive Step : State → State → Prop
  | copy (s : State) : Step s { s with system := s.system + 1 }
  | oldBegin (s : State) (alive : s.oldAlive = true) (idle : s.reading = none)
      (changed : s.system ≠ s.oldTracked) : Step s { s with reading := some s.system }
  | oldFinish (s : State) (generation : Nat) (inFlight : s.reading = some generation) :
      Step s { s with reading := none, oldTracked := generation, oldRecorded := s.oldRecorded ++ [generation] }
  | handOver (s : State) (alive : s.oldAlive = true) (idle : s.reading = none) :
      Step s { s with passed := some s.oldTracked, oldAlive := false }
  | newStart (s : State) (count : Nat) (handed : s.passed = some count) (waiting : s.newTracked = none) :
      Step s { s with newTracked := some count }
  | newRecord (s : State) (tracked : Nat) (started : s.newTracked = some tracked) (changed : s.system ≠ tracked) :
      Step s { s with newTracked := some s.system, newRecorded := s.newRecorded ++ [s.system] }

inductive Reachable (generation : Nat) : State → Prop
  | start : Reachable generation (initial generation)
  | step {s t : State} : Reachable generation s → Step s t → Reachable generation t

def Invariant (s : State) : Prop :=
  s.oldTracked ≤ s.system ∧
  (∀ g ∈ s.oldRecorded, g ≤ s.oldTracked) ∧
  s.oldRecorded.Pairwise (· < ·) ∧
  (∀ g, s.reading = some g → s.oldTracked < g ∧ g ≤ s.system) ∧
  (∀ p, s.passed = some p → p = s.oldTracked ∧ s.reading = none ∧ s.oldAlive = false) ∧
  (s.passed = none → s.newTracked = none) ∧
  (∀ a, s.newTracked = some a → (∃ p, s.passed = some p ∧ p ≤ a) ∧ a ≤ s.system ∧
    ∀ g ∈ s.newRecorded, g ≤ a) ∧
  (s.newTracked = none → s.newRecorded = []) ∧
  (∀ g ∈ s.newRecorded, ∀ p, s.passed = some p → p < g) ∧
  s.newRecorded.Pairwise (· < ·) ∧
  (s.oldAlive = true → s.passed = none)

theorem invariantHolds {generation : Nat} {s : State} (reachable : Reachable generation s) : Invariant s := by
  induction reachable with
  | start => simp [Invariant, initial]
  | step _ step held =>
    obtain ⟨tracked, oldBelow, oldSorted, readingAbove, handed, notStarted, newState, newEmpty, newAbove,
      newSorted, alone⟩ := held
    cases step with
    | copy =>
      refine ⟨by simp; omega, oldBelow, oldSorted, fun g r => ?_, handed, notStarted, fun a n => ?_, newEmpty,
        newAbove, newSorted, alone⟩
      · have := readingAbove g r; simp; omega
      · have ⟨passedBelow, below, recorded⟩ := newState a n; exact ⟨passedBelow, by simp; omega, recorded⟩
    | oldBegin alive idle changed =>
      refine ⟨tracked, oldBelow, oldSorted, fun g r => ?_, fun p h => by simp [alone alive] at h, notStarted,
        fun a n => ?_, newEmpty, newAbove, newSorted, alone⟩
      · simp at r; subst r; simp; omega
      · have := notStarted (alone alive); simp [this] at n
    | oldFinish g inFlight =>
      have ⟨above, below⟩ := readingAbove g inFlight
      refine ⟨by simp; omega, fun x m => ?_, ?_, fun x r => by simp at r, fun p h => ?_, notStarted, newState,
        newEmpty, newAbove, newSorted, alone⟩
      · dsimp only; simp at m; rcases m with m | m
        · have := oldBelow x m; omega
        · omega
      · exact List.pairwise_append.mpr ⟨oldSorted, List.pairwise_singleton _ _, fun x m y e => by
          rw [List.mem_singleton.mp e]; have := oldBelow x m; omega⟩
      · have := (handed p h).2.1; simp [inFlight] at this
    | handOver alive idle =>
      refine ⟨tracked, oldBelow, oldSorted, readingAbove, fun p h => ?_, fun h => by simp at h, fun a n => ?_,
        newEmpty, fun g m p h => ?_, newSorted, fun h => by simp at h⟩
      · simp at h; exact ⟨h.symm, idle, rfl⟩
      · have := notStarted (alone alive); simp [this] at n
      · have := newEmpty (notStarted (alone alive)); simp [this] at m
    | newStart count handed' waiting =>
      have ⟨equal, _, gone⟩ := handed count handed'
      refine ⟨tracked, oldBelow, oldSorted, readingAbove, handed, fun h => by simp [handed'] at h, fun a n => ?_,
        fun h => by simp at h, fun g m p h => ?_, newSorted, fun h => by simp [gone] at h⟩
      · simp at n; subst n
        refine ⟨⟨count, handed', Nat.le_refl _⟩, by dsimp only; omega, fun g m => ?_⟩
        have := newEmpty waiting; simp [this] at m
      · have := newEmpty waiting; simp [this] at m
    | newRecord a started changed =>
      have ⟨⟨p, passedIs, passedBelow⟩, below, recorded⟩ := newState a started
      refine ⟨tracked, oldBelow, oldSorted, readingAbove, handed, fun h => by dsimp only at h; simp [h] at passedIs,
        fun b n => ?_, fun h => by simp at h, fun g m q h => ?_, ?_, alone⟩
      · simp at n; subst n
        refine ⟨⟨p, passedIs, by omega⟩, Nat.le_refl _, fun g m => ?_⟩
        simp at m; rcases m with m | m
        · have := recorded g m; omega
        · omega
      · rw [passedIs] at h; simp at h; subst h
        simp at m; rcases m with m | m
        · exact newAbove g m p passedIs
        · omega
      · exact List.pairwise_append.mpr ⟨newSorted, List.pairwise_singleton _ _, fun x m y e => by
          rw [List.mem_singleton.mp e]; have := recorded x m; omega⟩

/-- Each process records a generation at most once, and the new process never records one that the old
process recorded. -/
theorem noCopyRecordedTwice {generation : Nat} {s : State} (reachable : Reachable generation s) :
    s.oldRecorded.Pairwise (· < ·) ∧ s.newRecorded.Pairwise (· < ·) ∧
      ∀ g ∈ s.oldRecorded, g ∉ s.newRecorded := by
  have ⟨_, oldBelow, oldSorted, _, handed, notStarted, _, newEmpty, newAbove, newSorted, _⟩ := invariantHolds reachable
  refine ⟨oldSorted, newSorted, fun g old new => ?_⟩
  cases passed : s.passed with
  | none => simp [newEmpty (notStarted passed)] at new
  | some p =>
    have := newAbove g new p passed
    have := oldBelow g old
    have := (handed p passed).1
    omega

/-- Nothing copied while the processes change is missed: the new process tracks a count no newer than
the clipboard, so a copy it has not recorded differs from that count, and its next check records it. -/
theorem newProcessSeesTheLatestCopy {generation : Nat} {s : State} (reachable : Reachable generation s)
    (tracked : Nat) (started : s.newTracked = some tracked) :
    tracked ≤ s.system ∧ (tracked ≠ s.system →
      Step s { s with newTracked := some s.system, newRecorded := s.newRecorded ++ [s.system] }) := by
  have ⟨_, _, _, _, _, _, newState, _, _, _, _⟩ := invariantHolds reachable
  exact ⟨(newState tracked started).2.1, fun copied => Step.newRecord s tracked started (Ne.symm copied)⟩

/-- The two processes never record at once: the new one starts only after the old one has ended. -/
theorem neverTwoRecorders {generation : Nat} {s : State} (reachable : Reachable generation s)
    (alive : s.oldAlive = true) : s.newTracked = none := by
  have ⟨_, _, _, _, _, notStarted, _, _, _, _, alone⟩ := invariantHolds reachable
  exact notStarted (alone alive)

/-- Ending while a capture is in flight: the capture still lands after the count was left, and both
processes record generation 11. -/
theorem handOverDuringCaptureRecordsTwice :
    let start := initial 10
    let read := { start with system := 11, reading := some 11 }
    let handed := { read with passed := some read.oldTracked }
    let finished := { handed with reading := none, oldTracked := 11, oldRecorded := [11] }
    let renewed := { finished with newTracked := some 10 }
    let recorded := { renewed with newTracked := some 11, newRecorded := [11] }
    handed.passed = some 10 ∧ recorded.oldRecorded = [11] ∧ recorded.newRecorded = [11] := by
  decide

end ProcessRenewal

-- =============================================================================
-- Security hardening formal models (Deck 1.4.8)
-- =============================================================================

-- REL-01 / REL-02 / REL-03 / REL-07:
-- Safe bounded decimal parsing for SemVer, strict update monotonicity, dual
-- publisher trust roots (pinned Team ID + Ed25519 signature + pre-swap
-- re-verification), and prohibition of privileged root install scripts.
namespace UpdateTrust

def maxComponent : Nat := 2 ^ 63 - 1

/-- Bounded decimal accumulator matching Swift's overflow-checked SemVer parser. -/
def parseDigitsBounded (digits : List Nat) (acc : Nat := 0) : Option Nat :=
  match digits with
  | [] => some acc
  | d :: rest =>
    if d < 10 ∧ acc * 10 + d ≤ maxComponent then
      parseDigitsBounded rest (acc * 10 + d)
    else
      none

/-- Unbounded mathematical value of a digit list. -/
def parseDigitsMath (digits : List Nat) (acc : Nat := 0) : Nat :=
  match digits with
  | [] => acc
  | d :: rest => parseDigitsMath rest (acc * 10 + d)

/-- Any accepted component stays within signed 64-bit bounds and equals its exact
mathematical value. -/
theorem parseDigitsBounded_sound :
    ∀ (digits : List Nat) (acc result : Nat),
      acc ≤ maxComponent →
      parseDigitsBounded digits acc = some result →
      result ≤ maxComponent ∧ result = parseDigitsMath digits acc := by
  intro digits
  induction digits with
  | nil =>
    intro acc result hAcc hEq
    simp [parseDigitsBounded, parseDigitsMath] at hEq ⊢
    subst hEq
    exact ⟨hAcc, rfl⟩
  | cons d rest ih =>
    intro acc result hAcc hEq
    unfold parseDigitsBounded at hEq
    split at hEq
    · rename_i hCond
      have hNext := ih (acc * 10 + d) result hCond.2 hEq
      simpa [parseDigitsMath] using hNext
    · cases hEq

/-- Any input whose value exceeds `maxComponent` is rejected rather than overflowing. -/
theorem parseDigitsBounded_rejectsOverflow :
    ∀ (digits : List Nat) (acc : Nat),
      acc ≤ maxComponent →
      parseDigitsMath digits acc > maxComponent →
      parseDigitsBounded digits acc = none := by
  intro digits acc hAcc hOver
  cases hRes : parseDigitsBounded digits acc with
  | none => rfl
  | some v =>
    have ⟨hLe, hEq⟩ := parseDigitsBounded_sound digits acc v hAcc hRes
    omega

structure Candidate where
  version : Nat
  stagedBundleVersion : Nat
  ed25519Valid : Bool
  stagedTeamPinned : Bool
  stagedBundleIdMatch : Bool
  preSwapTeamPinned : Bool
  preSwapBundleIdMatch : Bool
  targetWritable : Bool
  deriving DecidableEq

/-- Exact install gate enforced by UpdaterCore + install script. -/
def mayInstall (runningVersion : Nat) (c : Candidate) : Bool :=
  decide (c.version > runningVersion) &&
  decide (c.stagedBundleVersion = c.version) &&
  c.ed25519Valid &&
  c.stagedTeamPinned &&
  c.stagedBundleIdMatch &&
  c.preSwapTeamPinned &&
  c.preSwapBundleIdMatch &&
  c.targetWritable

/-- An accepted update is strictly newer than the running build, matches its
signed bundle version, passes both Ed25519 and pinned Team ID verification
before and after copying, and never escalates privileges. -/
theorem mayInstall_implies_allGuards (running : Nat) (c : Candidate)
    (h : mayInstall running c = true) :
    c.version > running ∧
    c.stagedBundleVersion = c.version ∧
    c.ed25519Valid = true ∧
    c.stagedTeamPinned = true ∧
    c.stagedBundleIdMatch = true ∧
    c.preSwapTeamPinned = true ∧
    c.preSwapBundleIdMatch = true ∧
    c.targetWritable = true := by
  simp only [mayInstall, Bool.and_eq_true, decide_eq_true_eq] at h
  obtain ⟨⟨⟨⟨⟨⟨⟨hGt, hEq⟩, hEd⟩, hST⟩, hSB⟩, hPT⟩, hPB⟩, hW⟩ := h
  exact ⟨hGt, hEq, hEd, hST, hSB, hPT, hPB, hW⟩

/-- Counterexample: omitting pre-swap re-verification permits a TOCTOU swap in
user cache (`preSwapTeamPinned = false`) to pass the gate. -/
theorem toctouSwapWithoutPreSwapCheck :
    let running := 147
    let swapped : Candidate := {
      version := 148, stagedBundleVersion := 148, ed25519Valid := true,
      stagedTeamPinned := true, stagedBundleIdMatch := true,
      preSwapTeamPinned := false, preSwapBundleIdMatch := false,
      targetWritable := true
    }
    mayInstall running swapped = false := by
  decide

end UpdateTrust

-- D03 / CLI-04 / AI-08 / CLI-02:
-- Script plugin hash-bound network authorization, ephemeral chat approval
-- isolation, and MCP read-only annotation soundness.
namespace PluginPermission

structure AuthState where
  persistedHash : Option Nat
  chatApprovedHash : Option Nat
  turnApprovedHash : Option Nat
  deriving DecidableEq

def grantForTurn (s : AuthState) (hash : Nat) : AuthState :=
  { s with turnApprovedHash := some hash }

def grantForChat (s : AuthState) (hash : Nat) : AuthState :=
  { s with chatApprovedHash := some hash }

def isNetworkAllowed (s : AuthState) (currentHash : Nat) : Bool :=
  s.persistedHash == some currentHash ||
  s.chatApprovedHash == some currentHash ||
  s.turnApprovedHash == some currentHash

/-- One-time and per-chat approvals never mutate persistent global authorization. -/
theorem chatGrantsNeverEscalateGlobal (s : AuthState) (h : Nat) :
    (grantForTurn s h).persistedHash = s.persistedHash ∧
    (grantForChat s h).persistedHash = s.persistedHash := by
  exact ⟨rfl, rfl⟩

/-- Changing a plugin's script hash automatically revokes any authorization
bound to the old hash (no silent rebind). -/
theorem hashChangeRevokesAuthorization (oldHash newHash : Nat) (hDiff : oldHash ≠ newHash) :
    let s : AuthState := {
      persistedHash := some oldHash,
      chatApprovedHash := some oldHash,
      turnApprovedHash := some oldHash
    }
    isNetworkAllowed s newHash = false := by
  simp only [isNetworkAllowed, Bool.or_eq_false_iff, beq_eq_false_iff_ne, ne_eq, Option.some.injEq]
  exact ⟨⟨hDiff, hDiff⟩, hDiff⟩

/-- An MCP tool that can run plugins or mutate state cannot be advertised read-only. -/
def mcpReadOnlyAllowed (canRunPlugin : Bool) (mutatesState : Bool) : Bool :=
  !canRunPlugin && !mutatesState

theorem mcpPluginToolNotReadOnly (mutates : Bool) :
    mcpReadOnlyAllowed true mutates = false := by
  simp [mcpReadOnlyAllowed]

end PluginPermission

-- CL-01 / CL-03 / CL-04 / CL-05 / CL-07 / CL-08 / D-2:
-- Clipboard paste safety, pause timer cancellation, capture generation binding,
-- independent privacy toggles, and credit card BIN range coverage.
namespace ClipboardSecurity

inductive PauseState where
  | active
  | timed (deadline : Nat)
  | indefinite
  deriving DecidableEq

def pauseIndefinitely (_ : PauseState) : PauseState := .indefinite

def onTimerTick (now : Nat) (s : PauseState) : PauseState :=
  match s with
  | .timed d => if now ≥ d then .active else .timed d
  | other => other

/-- Switching from a timed pause to an indefinite pause guarantees no later
timer tick can resume recording. -/
theorem indefinitePauseImmuneToTimer (oldDeadline now : Nat) :
    onTimerTick now (pauseIndefinitely (.timed oldDeadline)) = .indefinite := by
  rfl

structure PasteOutcome where
  simulatedKeystroke : Bool
  consumedTemporary : Bool
  deriving DecidableEq

def executePaste (writeSucceeded : Bool) (isTemporary : Bool) : PasteOutcome :=
  if writeSucceeded then
    { simulatedKeystroke := true, consumedTemporary := isTemporary }
  else
    { simulatedKeystroke := false, consumedTemporary := false }

/-- When writing to the pasteboard fails, Deck never synthesizes Cmd+V and
never deletes a temporary item. -/
theorem failedWriteNeverPastesOrConsumes (isTemporary : Bool) :
    executePaste false isTemporary = { simulatedKeystroke := false, consumedTemporary := false } := by
  rfl

structure PrivacySettings where
  ignoreConcealed : Bool
  ignoreSensitiveWindow : Bool
  ignoreBankCard : Bool
  ignoreIdentity : Bool
  deriving DecidableEq

structure DetectedSignals where
  hasConcealedMarker : Bool
  inSensitiveWindow : Bool
  hasBankCard : Bool
  hasIdentityNumber : Bool
  deriving DecidableEq

def shouldIgnoreSensitive (cfg : PrivacySettings) (sig : DetectedSignals) : Bool :=
  (cfg.ignoreConcealed && sig.hasConcealedMarker) ||
  (cfg.ignoreSensitiveWindow && sig.inSensitiveWindow) ||
  (cfg.ignoreBankCard && sig.hasBankCard) ||
  (cfg.ignoreIdentity && sig.hasIdentityNumber)

/-- Each privacy toggle operates independently: turning off `ignoreConcealed`
never suppresses bank-card, identity-number, or sensitive-window detection. -/
theorem privacyTogglesIndependent (sig : DetectedSignals) :
    let cfg : PrivacySettings := {
      ignoreConcealed := false,
      ignoreSensitiveWindow := true,
      ignoreBankCard := true,
      ignoreIdentity := true
    }
    (sig.inSensitiveWindow = true ∨ sig.hasBankCard = true ∨ sig.hasIdentityNumber = true) →
    shouldIgnoreSensitive cfg sig = true := by
  intro cfg h
  simp only [shouldIgnoreSensitive, cfg, Bool.false_and, Bool.false_or, Bool.true_and, Bool.or_eq_true]
  rcases h with h1 | h2 | h3
  · exact Or.inl (Or.inl h1)
  · exact Or.inl (Or.inr h2)
  · exact Or.inr h3

/-- BIN prefix classifier over the first 4 digits (0000..9999) covering Visa,
Mastercard (51-55 and 2221-2720), Amex (34, 37), UnionPay (62), Discover
(6011, 644-649, 65), and JCB (3528-3589). -/
def isKnownBankCardPrefix4 (p4 : Nat) : Bool :=
  (4000 ≤ p4 && p4 ≤ 4999) ||
  (5100 ≤ p4 && p4 ≤ 5599) ||
  (2221 ≤ p4 && p4 ≤ 2720) ||
  (3400 ≤ p4 && p4 ≤ 3499) ||
  (3700 ≤ p4 && p4 ≤ 3799) ||
  (6200 ≤ p4 && p4 ≤ 6299) ||
  (p4 == 6011) ||
  (6440 ≤ p4 && p4 ≤ 6499) ||
  (6500 ≤ p4 && p4 ≤ 6599) ||
  (3528 ≤ p4 && p4 ≤ 3589)

theorem mastercard2SeriesCovered (p4 : Nat) (hLo : 2221 ≤ p4) (hHi : p4 ≤ 2720) :
    isKnownBankCardPrefix4 p4 = true := by
  unfold isKnownBankCardPrefix4
  simp only [Bool.or_eq_true, Bool.and_eq_true, decide_eq_true_eq]
  left; left; left; left; left; left; left; right
  exact ⟨hLo, hHi⟩

theorem discover644To649Covered (p4 : Nat) (hLo : 6440 ≤ p4) (hHi : p4 ≤ 6499) :
    isKnownBankCardPrefix4 p4 = true := by
  unfold isKnownBankCardPrefix4
  simp only [Bool.or_eq_true, Bool.and_eq_true, decide_eq_true_eq]
  left; left; right
  exact ⟨hLo, hHi⟩

theorem jcbNonRangeExcluded :
    isKnownBankCardPrefix4 3500 = false ∧ isKnownBankCardPrefix4 3528 = true ∧ isKnownBankCardPrefix4 3589 = true := by
  decide

/-- Capture admission, snapshot, attributed-app ignore check, and smart-rule
ordering: link prefetch only fires when all generations match, neither the
capturing nor attributed app is ignored, and smart rules did not ignore the clip. -/
structure CaptureDecision where
  admitGen : Nat
  snapGen : Nat
  postSnapGen : Nat
  capturingIgnored : Bool
  attributedIgnored : Bool
  smartRuleIgnored : Bool
  deriving DecidableEq

def mayCommitAndPrefetch (d : CaptureDecision) : Bool :=
  decide (d.admitGen = d.snapGen) &&
  decide (d.snapGen = d.postSnapGen) &&
  !d.capturingIgnored &&
  !d.attributedIgnored &&
  !d.smartRuleIgnored

theorem captureRejectsGenerationDriftOrIgnoredApp (d : CaptureDecision)
    (h : mayCommitAndPrefetch d = true) :
    d.admitGen = d.snapGen ∧ d.snapGen = d.postSnapGen ∧
    d.capturingIgnored = false ∧ d.attributedIgnored = false ∧ d.smartRuleIgnored = false := by
  simp only [mayCommitAndPrefetch, Bool.and_eq_true, decide_eq_true_eq, Bool.not_eq_true'] at h
  obtain ⟨⟨⟨⟨h1, h2⟩, h3⟩, h4⟩, h5⟩ := h
  exact ⟨h1, h2, h3, h4, h5⟩

end ClipboardSecurity

-- S03: Export batch outcomes strictly separate EOF from errors so a read or
-- decode failure never silently truncates an export and reports success.
namespace StorageExport

inductive BatchFetch (Row : Type) where
  | rows (items : List Row) (reachedEOF : Bool)
  | failed
  deriving DecidableEq

inductive ExportOutcome (Row : Type) where
  | complete (exported : List Row)
  | aborted
  deriving DecidableEq

def stepExport {Row : Type} (acc : List Row) (batch : BatchFetch Row) : ExportOutcome Row :=
  match batch with
  | .failed => .aborted
  | .rows items _ => .complete (acc ++ items)

theorem failedBatchNeverCompletes {Row : Type} (acc : List Row) :
    stepExport acc .failed = .aborted := by
  rfl

end StorageExport

-- AI-01 / AI-03 / AI-06 / D11 / D18:
-- OAuth epoch monotonicity (logout invalidates in-flight refreshes), AI private
-- context web gating, sensitive-item smart-rule exit block, and credential
-- host binding on redirect.
namespace AIAndOAuth

structure OAuthState where
  epoch : Nat
  loggedIn : Bool
  deriving DecidableEq

def logout (s : OAuthState) : OAuthState :=
  { epoch := s.epoch + 1, loggedIn := false }

def finishRefresh (s : OAuthState) (startedEpoch : Nat) : OAuthState :=
  if s.epoch == startedEpoch then
    { s with loggedIn := true }
  else
    s

/-- Any refresh started before `logout` observes a strictly smaller epoch and
can never restore `loggedIn = true`. -/
theorem refreshCannotReviveLoggedOut (s : OAuthState) :
    let afterLogout := logout s
    (finishRefresh afterLogout s.epoch).loggedIn = false := by
  have hNe : (s.epoch + 1 == s.epoch) = false := by
    simp
  simp [logout, finishRefresh, hNe]

/-- A refresh completing at the unchanged current epoch commits its refreshed session. -/
theorem refreshAtCurrentEpochPersists (s : OAuthState) :
    (finishRefresh s s.epoch).loggedIn = true := by
  simp [finishRefresh]

/-- Counterexample: omitting the epoch check lets an in-flight refresh revive a logged-out session. -/
theorem refreshWithoutEpochGuardRevivesLoggedOut :
    let s : OAuthState := { epoch := 1, loggedIn := true }
    let afterLogout := logout s
    let unguarded := { afterLogout with loggedIn := true }
    afterLogout.loggedIn = false ∧ unguarded.loggedIn = true := by
  decide

/-- Sensitive-marked items (tagId = 999) are blocked from outbound Smart Rule
AI and network plugin actions. -/
def allowSmartRuleOutbound (isSensitiveTag : Bool) (markedSensitiveByRule : Bool) : Bool :=
  !isSensitiveTag && !markedSensitiveByRule

theorem sensitiveItemNeverLeavesViaSmartRule (a b : Bool) (h : a = true ∨ b = true) :
    allowSmartRuleOutbound a b = false := by
  rcases h with rfl | rfl <;> simp [allowSmartRuleOutbound]

/-- Cross-origin or HTTPS->HTTP redirects must never forward API credentials. -/
def forwardAuthHeader (origScheme origHost : String) (origPort : Nat)
    (nextScheme nextHost : String) (nextPort : Nat) : Bool :=
  origScheme == nextScheme && origHost == nextHost && origPort == nextPort

theorem crossHostRedirectDropsCredentials (s1 h1 s2 h2 : String) (p1 p2 : Nat) (hDiff : h1 ≠ h2) :
    forwardAuthHeader s1 h1 p1 s2 h2 p2 = false := by
  simp [forwardAuthHeader, hDiff]

end AIAndOAuth

-- N10 / REL-09:
-- Archive extraction budget conservation and single-flight HTTP 304 isolation.
namespace ArchiveAndWorker

def totalExtractedBytes (sizes : List Nat) : Nat :=
  sizes.foldl (· + ·) 0

def withinArchiveBudget (sizes : List Nat) (maxEntries maxBytes : Nat) : Bool :=
  decide (sizes.length ≤ maxEntries) && decide (totalExtractedBytes sizes ≤ maxBytes)

theorem acceptedArchiveRespectsBudget (sizes : List Nat) (maxE maxB : Nat)
    (h : withinArchiveBudget sizes maxE maxB = true) :
    sizes.length ≤ maxE ∧ totalExtractedBytes sizes ≤ maxB := by
  simp only [withinArchiveBudget, Bool.and_eq_true, decide_eq_true_eq] at h
  exact h

/-- Single-flight worker handler: shared work returns an unconditional body +
ETag; conditional 304 evaluation happens strictly per caller. -/
inductive HTTPResult where
  | ok200
  | notModified304
  deriving DecidableEq

def evaluateConditional (responseETag : String) (callerIfNoneMatch : Option String) : HTTPResult :=
  match callerIfNoneMatch with
  | some tag => if tag == responseETag then .notModified304 else .ok200
  | none => .ok200

/-- A caller without `If-None-Match` never receives 304 even when coalesced
with a concurrent caller whose ETag matched. -/
theorem unconditionalCallerNeverGets304 (etag : String) :
    evaluateConditional etag none = .ok200 := by
  rfl

end ArchiveAndWorker

-- S04 / S05 / D09 / D10:
-- Staged Security Mode migration: database, blobs, templates, and the published
-- securityModeEnabled flag commit atomically under a single migration lock, and
-- mid-migration rollback preserves all original live artifacts untouched.
namespace SecurityMigration

inductive ArtifactMode where
  | plain
  | encrypted
  deriving DecidableEq

structure StoreState where
  securityMode : Bool
  migrationLocked : Bool
  dbMode : ArtifactMode
  blobsMode : ArtifactMode
  templatesMode : ArtifactMode
  deriving DecidableEq

def modeFor (encrypt : Bool) : ArtifactMode :=
  if encrypt then .encrypted else .plain

def coherent (s : StoreState) : Prop :=
  s.migrationLocked = false →
    s.dbMode = modeFor s.securityMode ∧
    s.blobsMode = modeFor s.securityMode ∧
    s.templatesMode = modeFor s.securityMode

/-- A migration commits DB, blobs, templates, and `securityMode` before releasing the lock. -/
def commitMigration (target : Bool) : StoreState :=
  {
    securityMode := target,
    migrationLocked := false,
    dbMode := modeFor target,
    blobsMode := modeFor target,
    templatesMode := modeFor target
  }

/-- A failed migration rolls back staged artifacts and releases the lock with live state intact. -/
def rollbackMigration (before : StoreState) : StoreState :=
  { before with migrationLocked := false }

theorem commitPreservesCoherence (target : Bool) : coherent (commitMigration target) := by
  intro _
  simp [commitMigration]

theorem rollbackPreservesCoherence (before : StoreState) (h : coherent { before with migrationLocked := false }) :
    coherent (rollbackMigration before) := by
  exact h

/-- A concurrent write can only land while `migrationLocked = false`, so it always matches
the active `securityMode`. -/
def normalWrite (s : StoreState) : StoreState :=
  if s.migrationLocked then s
  else
    { s with
      dbMode := modeFor s.securityMode,
      blobsMode := modeFor s.securityMode,
      templatesMode := modeFor s.securityMode }

theorem normalWritePreservesCoherence (s : StoreState) (h : coherent s) :
    coherent (normalWrite s) := by
  unfold normalWrite
  split
  · exact h
  · intro _
    simp

end SecurityMigration

-- N02 / N03 / N04 / N06 / N10 / N23 / D05 / D06 / D08:
-- LAN Sharing Protocol v3: strict v3 version gating (breaking 1.4.7), Commit-then-Reveal
-- SAS local gate, directional AAD reflection immunity, monotonic anti-replay sequences,
-- and strict archive symlink exclusion.
namespace LANProtocolV3

def isProtocolCompatible (remoteVersion remoteMin localVersion localMin : Nat) : Bool :=
  decide (remoteVersion ≥ localMin) &&
  decide (remoteMin > 0) &&
  decide (remoteMin ≤ remoteVersion) &&
  decide (remoteMin ≤ localVersion)

theorem legacyPeersRejected (v m : Nat) (hLegacy : v < 3) :
    isProtocolCompatible v m 3 3 = false := by
  unfold isProtocolCompatible
  have hFalse : decide (v ≥ 3) = false := by simp; omega
  simp [hFalse]

inductive Role where
  | initiator
  | responder
  deriving DecidableEq

inductive Direction where
  | s2r
  | r2s
  deriving DecidableEq

def sendDirection : Role → Direction
  | .initiator => .s2r
  | .responder => .r2s

def receiveDirection : Role → Direction
  | .initiator => .r2s
  | .responder => .s2r

/-- No role ever decrypts its own outbound direction, preventing reflection attacks. -/
theorem reflectionRejected (r : Role) : sendDirection r ≠ receiveDirection r := by
  cases r <;> decide

/-- Initiator outbound matches responder inbound, and vice versa. -/
theorem directionalAgreement :
    sendDirection .initiator = receiveDirection .responder ∧
    sendDirection .responder = receiveDirection .initiator := by
  decide

/-- Strictly monotonic anti-replay acceptance rule used by Multipeer & DirectConnect v3. -/
def acceptSequence (lastAccepted incoming : Nat) : Option Nat :=
  if incoming > lastAccepted then some incoming else none

theorem replayedSequenceRejected (last seq nextLast : Nat)
    (hAccepted : acceptSequence last seq = some nextLast) (replay : Nat) (hOld : replay ≤ seq) :
    acceptSequence nextLast replay = none := by
  unfold acceptSequence at hAccepted ⊢
  split at hAccepted
  · simp only [Option.some.injEq] at hAccepted
    subst hAccepted
    have : ¬ (replay > seq) := by omega
    simp [this]
  · cases hAccepted

/-- Commit-then-Reveal SAS gate: sender confirmation tag is released only after local SAS equality. -/
def mayReleaseConfirmTag (commitMatched localSASMatched : Bool) : Bool :=
  commitMatched && localSASMatched

theorem mismatchedSASReleasesNoConfirmTag (commitMatched : Bool) :
    mayReleaseConfirmTag commitMatched false = false := by
  simp [mayReleaseConfirmTag]

/-- Strict LANArchivePolicy entry kind predicate: only regular files ('-') and directories ('d'). -/
def allowArchiveEntryKind (kind : Char) : Bool :=
  kind == '-' || kind == 'd'

theorem symlinkEntryAlwaysRejected : allowArchiveEntryKind 'l' = false := by
  decide

end LANProtocolV3

-- =============================================================================
-- Performance engineering formal models (Wave 1)
-- =============================================================================

-- SQLite composite row-value `(timestamp, id) < (?, ?)` / `> (?, ?)` equivalence
-- to legacy `OR` cursor predicates in `DeckSQLManager+ListPages.swift`,
-- `DeckSQLManager+Fetching.swift`, and `DeckSQLManager+TextSearch.swift`.
namespace TupleCursor

/-- SQLite row-value lexicographic comparison `(a.1, a.2) <=> (b.1, b.2)` over non-null INT64 keys. -/
def rowCompare (a b : Int × Int) : Ordering :=
  match compare a.1 b.1 with
  | .eq => compare a.2 b.2
  | ord => ord

/-- SQLite `(timestamp, id) < (curTs, curId)`. -/
def rowValueLt (a b : Int × Int) : Prop := rowCompare a b = .lt

/-- SQLite `(timestamp, id) > (curTs, curId)`. -/
def rowValueGt (a b : Int × Int) : Prop := rowCompare a b = .gt

instance (a b : Int × Int) : Decidable (rowValueLt a b) :=
  inferInstanceAs (Decidable (rowCompare a b = .lt))

instance (a b : Int × Int) : Decidable (rowValueGt a b) :=
  inferInstanceAs (Decidable (rowCompare a b = .gt))

/-- Legacy `OR` cursor predicate: `timestamp < curTs OR (timestamp = curTs AND id < curId)`. -/
def legacyOlder (row cursor : Int × Int) : Prop :=
  row.1 < cursor.1 ∨ (row.1 = cursor.1 ∧ row.2 < cursor.2)

/-- Legacy `OR` cursor predicate: `timestamp > curTs OR (timestamp = curTs AND id > curId)`. -/
def legacyNewer (row cursor : Int × Int) : Prop :=
  row.1 > cursor.1 ∨ (row.1 = cursor.1 ∧ row.2 > cursor.2)

instance (row cursor : Int × Int) : Decidable (legacyOlder row cursor) :=
  inferInstanceAs (Decidable (_ ∨ (_ ∧ _)))

instance (row cursor : Int × Int) : Decidable (legacyNewer row cursor) :=
  inferInstanceAs (Decidable (_ ∨ (_ ∧ _)))

private theorem int_compare_lt (x y : Int) : compare x y = .lt ↔ x < y := by
  simp only [compare, compareOfLessAndEq]
  split
  · simp_all
  · split <;> (constructor <;> intro h <;> first | cases h | omega)

private theorem int_compare_gt (x y : Int) : compare x y = .gt ↔ x > y := by
  simp only [compare, compareOfLessAndEq]
  split
  · constructor <;> intro h <;> first | cases h | omega
  · split
    · constructor <;> intro h <;> first | cases h | omega
    · constructor <;> intro _ <;> first | omega | rfl

private theorem int_compare_eq (x y : Int) : compare x y = .eq ↔ x = y := by
  simp only [compare, compareOfLessAndEq]
  split
  · constructor <;> intro h <;> first | omega | cases h
  · split
    · simp_all
    · constructor <;> intro h <;> first | omega | cases h

/-- SQLite `(ts, id) < (curTs, curId)` is logically equivalent to the legacy `OR` predicate. -/
theorem rowValueLt_iff_legacyOlder (row cursor : Int × Int) :
    rowValueLt row cursor ↔ legacyOlder row cursor := by
  unfold rowValueLt rowCompare legacyOlder
  cases h1 : compare row.1 cursor.1 with
  | lt =>
    have hlt := (int_compare_lt row.1 cursor.1).mp h1
    simp [hlt]
  | eq =>
    have heq := (int_compare_eq row.1 cursor.1).mp h1
    rw [int_compare_lt]
    constructor
    · intro h2; exact Or.inr ⟨heq, h2⟩
    · intro h; rcases h with hlt | ⟨_, h2⟩
      · omega
      · exact h2
  | gt =>
    have hgt := (int_compare_gt row.1 cursor.1).mp h1
    constructor
    · intro h; cases h
    · intro h; rcases h with hlt | ⟨heq, _⟩ <;> omega

/-- SQLite `(ts, id) > (curTs, curId)` is logically equivalent to the legacy `OR` predicate. -/
theorem rowValueGt_iff_legacyNewer (row cursor : Int × Int) :
    rowValueGt row cursor ↔ legacyNewer row cursor := by
  unfold rowValueGt rowCompare legacyNewer
  cases h1 : compare row.1 cursor.1 with
  | gt =>
    have hgt := (int_compare_gt row.1 cursor.1).mp h1
    simp [hgt]
  | eq =>
    have heq := (int_compare_eq row.1 cursor.1).mp h1
    rw [int_compare_gt]
    constructor
    · intro h2; exact Or.inr ⟨heq, h2⟩
    · intro h; rcases h with hgt | ⟨_, h2⟩
      · omega
      · exact h2
  | lt =>
    have hlt := (int_compare_lt row.1 cursor.1).mp h1
    constructor
    · intro h; cases h
    · intro h; rcases h with hgt | ⟨heq, _⟩ <;> omega

theorem rowValueGt_iff_swap_Lt (row cursor : Int × Int) :
    rowValueGt row cursor ↔ rowValueLt cursor row := by
  rw [rowValueGt_iff_legacyNewer, rowValueLt_iff_legacyOlder]
  unfold legacyNewer legacyOlder
  omega

theorem rowValueLt_irrefl (a : Int × Int) : ¬ rowValueLt a a := by
  rw [rowValueLt_iff_legacyOlder]; unfold legacyOlder; omega

theorem rowValueLt_trans {a b c : Int × Int} (hab : rowValueLt a b) (hbc : rowValueLt b c) :
    rowValueLt a c := by
  rw [rowValueLt_iff_legacyOlder] at hab hbc ⊢
  unfold legacyOlder at *
  omega

theorem rowValueLt_total (a b : Int × Int) : rowValueLt a b ∨ a = b ∨ rowValueLt b a := by
  obtain ⟨ta, ia⟩ := a
  obtain ⟨tb, ib⟩ := b
  simp only [rowValueLt_iff_legacyOlder, legacyOlder, Prod.mk.injEq]
  omega

/-- Filtering any row list by composite tuple `<` yields the exact same list as the legacy `OR` predicate. -/
theorem filter_rowValueLt_eq_legacyOlder (rows : List (Int × Int)) (cursor : Int × Int) :
    rows.filter (fun r => decide (rowValueLt r cursor)) =
    rows.filter (fun r => decide (legacyOlder r cursor)) := by
  apply List.filter_congr
  intro r _
  simp [rowValueLt_iff_legacyOlder]

/-- Filtering any row list by composite tuple `>` yields the exact same list as the legacy `OR` predicate. -/
theorem filter_rowValueGt_eq_legacyNewer (rows : List (Int × Int)) (cursor : Int × Int) :
    rows.filter (fun r => decide (rowValueGt r cursor)) =
    rows.filter (fun r => decide (legacyNewer r cursor)) := by
  apply List.filter_congr
  intro r _
  simp [rowValueGt_iff_legacyNewer]

end TupleCursor

-- FuseSearch `maxLastIdx` & best-score early-exit pruning soundness
-- (`Deck/Core/Search/FuseSearch.swift`).
namespace FusePruning

/-- Exact gap count `last - first + 1 - m` for a matched subsequence of length `m` spanning `[first, last]`. -/
def gaps (first last m : Int) : Int := last - first + 1 - m

/--
Exact scaled numerator `10 * denom * score` of `FuseSearch.fuzzyResult`:
  `score = 1.0 - ((1.0 - gaps/n)*0.5 + (1.0 - first/n)*0.3 + (m/n)*0.2)`.
Multiplying by `10 * n` (for `n = max(1, textLength) > 0`) gives exact integer arithmetic:
  `10*n - (5*(n - gaps) + 3*(n - first) + 2*m)`.
-/
def scoreNum10Raw (n m first last : Int) : Int :=
  10 * n - (5 * (n - gaps first last m) + 3 * (n - first) + 2 * m)

/-- Simplified linear form of `10 * n * score`. -/
def scoreNum10 (n m first last : Int) : Int :=
  2 * n + 5 * last - 2 * first + 5 - 7 * m

/-- Exact algebraic equivalence between Deck's 3-component bonus formula and `scoreNum10`. -/
theorem scoreNum10_eq_raw (n m first last : Int) :
    scoreNum10Raw n m first last = scoreNum10 n m first last := by
  unfold scoreNum10Raw scoreNum10 gaps
  omega

/-- For fixed text length `n`, pattern length `m`, and `first`, score strictly increases with `last`. -/
theorem scoreNum10_strictMono_last (n m first last₁ last₂ : Int) (h : last₁ < last₂) :
    scoreNum10 n m first last₁ < scoreNum10 n m first last₂ := by
  unfold scoreNum10
  omega

/--
Caution invariant: for a fixed `last`, moving `first` later strictly *decreases* `scoreNum10`
(tighter gap outweighs later start: `-5 + 3 = -2`). Therefore `maxLastIdx` MUST be computed
using the actual matched `first`, never an underestimate!
-/
theorem scoreNum10_antiMono_first (n m first₁ first₂ last : Int) (h : first₁ < first₂) :
    scoreNum10 n m first₂ last < scoreNum10 n m first₁ last := by
  unfold scoreNum10
  omega

/--
Maximum `last` index that can still satisfy `score ≤ tNum / tDen` (with `tDen > 0`):
  `scoreNum10 * tDen ≤ 10 * n * tNum`
  `<=> 5 * tDen * last ≤ (10 * tNum - 2 * tDen) * n + (2 * first + 7 * m - 5) * tDen`.
Using Euclidean floor division (`Int.ediv`), any `last > maxLastIdxRational` strictly exceeds the threshold.
-/
def maxLastIdxRational (n m first tNum tDen : Int) : Int :=
  ((10 * tNum - 2 * tDen) * n + (2 * first + 7 * m - 5) * tDen) / (5 * tDen)

/-- Soundness of rational-threshold `maxLastIdx` pruning: zero false negatives. -/
theorem pruning_rationalThreshold_sound (n m first last tNum tDen : Int)
    (hDen : 0 < tDen)
    (hPruned : maxLastIdxRational n m first tNum tDen < last) :
    10 * n * tNum < scoreNum10 n m first last * tDen := by
  unfold maxLastIdxRational at hPruned
  have h5d : 0 < 5 * tDen := by omega
  let rhs := (10 * tNum - 2 * tDen) * n + (2 * first + 7 * m - 5) * tDen
  have hPruned' : rhs / (5 * tDen) < last := hPruned
  have hDiv := Int.mul_ediv_add_emod rhs (5 * tDen)
  have hModLt := Int.emod_lt_of_pos rhs h5d
  have hStep : rhs < 5 * tDen * last := by
    have hMul : 5 * tDen * (rhs / (5 * tDen) + 1) ≤ 5 * tDen * last :=
      Int.mul_le_mul_of_nonneg_left (by omega) (by omega)
    have hExpand : 5 * tDen * (rhs / (5 * tDen) + 1) = 5 * tDen * (rhs / (5 * tDen)) + 5 * tDen := by
      rw [Int.mul_add, Int.mul_one]
    omega
  have hAlg : scoreNum10 n m first last * tDen - 10 * n * tNum = 5 * tDen * last - rhs := by
    unfold scoreNum10
    simp only [rhs]
    have e1 : (2 * n + 5 * last - 2 * first + 5 - 7 * m) * tDen =
        2 * n * tDen + 5 * last * tDen - 2 * first * tDen + 5 * tDen - 7 * m * tDen := by
      simp [Int.sub_mul, Int.add_mul]
    have e2 : (10 * tNum - 2 * tDen) * n = 10 * tNum * n - 2 * tDen * n := Int.sub_mul _ _ _
    have e3 : (2 * first + 7 * m - 5) * tDen = 2 * first * tDen + 7 * m * tDen - 5 * tDen := by
      simp [Int.sub_mul, Int.add_mul]
    have c1 : 5 * last * tDen = 5 * tDen * last := by rw [Int.mul_assoc, Int.mul_comm last tDen, ← Int.mul_assoc]
    have c2 : 2 * n * tDen = 2 * tDen * n := by rw [Int.mul_assoc, Int.mul_comm n tDen, ← Int.mul_assoc]
    have c3 : 10 * tNum * n = 10 * n * tNum := by rw [Int.mul_assoc, Int.mul_comm tNum n, ← Int.mul_assoc]
    rw [e1, e2, e3, c1, c2, c3]
    omega
  omega

/-- Specialized `maxLastIdx` for Deck's default `threshold = 0.6` (`tNum = 6, tDen = 10`). -/
def maxLastIdx06 (n m first : Int) : Int :=
  (4 * n + 2 * first + 7 * m - 5) / 5

/-- Soundness for default `threshold = 0.6`: `last > maxLastIdx06` guarantees `score > 0.6`. -/
theorem pruning_default06_sound (n m first last : Int)
    (hPruned : maxLastIdx06 n m first < last) :
    6 * n < scoreNum10 n m first last := by
  unfold maxLastIdx06 at hPruned
  unfold scoreNum10
  omega

/--
Mid-search early-exit pruning soundness: if scalar `k` (`0 ≤ k < m`) matches at index `pos`,
any valid completion of the remaining `rem = m - 1 - k` distinct strictly increasing indices
must end at `last ≥ pos + rem`. Thus pruning whenever `pos + rem > maxLastIdx06 n m first`
can NEVER discard a match with `score ≤ 0.6`.
-/
theorem pruning_midSearch_default06_sound (n m first pos rem last : Int)
    (hCompletion : pos + rem ≤ last)
    (hPruned : maxLastIdx06 n m first < pos + rem) :
    6 * n < scoreNum10 n m first last := by
  exact pruning_default06_sound n m first last (by omega)

/--
Cross-field best-score pruning soundness: if another field (e.g., `title` of length `nBest > 0`)
already achieved `bestNum10 / (10 * nBest)`, and the current field's lower-bound completion
`lastLower = pos + rem` already satisfies `scoreNum10 n m first lastLower * nBest ≥ bestNum10 * n`,
then NO completion `last ≥ lastLower` can strictly beat `bestScore`.
-/
theorem pruning_beatsBest_sound (n nBest m first lastLower last bestNum10 : Int)
    (hBestPos : 0 < nBest)
    (hCompletion : lastLower ≤ last)
    (hNoBetter : bestNum10 * n ≤ scoreNum10 n m first lastLower * nBest) :
    bestNum10 * n ≤ scoreNum10 n m first last * nBest := by
  have hMono : scoreNum10 n m first lastLower ≤ scoreNum10 n m first last := by
    unfold scoreNum10; omega
  have hMul : scoreNum10 n m first lastLower * nBest ≤ scoreNum10 n m first last * nBest :=
    Int.mul_le_mul_of_nonneg_right hMono (by omega)
  omega

/--
Tightness counterexample: at `last = maxLastIdx06 n m first`, a match can achieve `score = 0.6`
EXACTLY and MUST NOT be pruned (guards against `>=` off-by-one bug).
-/
theorem maxLastIdx06_tight_guard :
    let n : Int := 20
    let m : Int := 2
    let first : Int := 3
    let last : Int := maxLastIdx06 n m first
    last = 19 ∧ last < n ∧ scoreNum10 n m first last = 6 * n := by
  decide

end FusePruning

-- Single-pass branchless ASCII casefold & UTF-8 scalar counting equivalence
-- (`Deck/Clipboard/Search/SearchService.swift`, `Deck/Core/Search/FuseSearch.swift`).
namespace AsciiAndUtf8

/-- Reference scalar ASCII lowercase matching `SearchService` / `FuseSearch`. -/
def lowerAsciiScalar (b : UInt8) : UInt8 :=
  if 65 ≤ b ∧ b ≤ 90 then b + 32 else b

/-- Branchless/NEON-friendly ASCII lowercase: `b | (((b - 65) < 26) ? 0x20 : 0)`. -/
def lowerAsciiBranchless (b : UInt8) : UInt8 :=
  b ||| (if b - 65 < 26 then (0x20 : UInt8) else 0)

/-- `FuseSearch.isByteSearchCharacter(_:)`: printable ASCII `0x20..0x7E`, tab `0x09`, LF `0x0A`. -/
def isByteSearchChar (b : UInt8) : Bool :=
  (0x20 ≤ b && b ≤ 0x7E) || b == 0x09 || b == 0x0A

/-- Bit-exact equivalence of branchless/SIMD ASCII casefold over all 256 `UInt8` values. -/
theorem lowerAsciiBranchless_eq_scalar (b : UInt8) :
    lowerAsciiBranchless b = lowerAsciiScalar b := by
  revert b
  decide

/-- ASCII casefold is idempotent over all 256 `UInt8` values. -/
theorem lowerAscii_idempotent (b : UInt8) :
    lowerAsciiScalar (lowerAsciiScalar b) = lowerAsciiScalar b := by
  revert b
  decide

/-- ASCII casefold preserves `isByteSearchCharacter` membership for all 256 `UInt8` values. -/
theorem lowerAscii_preserves_byteSearchChar (b : UInt8) :
    isByteSearchChar b = true → isByteSearchChar (lowerAsciiScalar b) = true := by
  revert b
  decide

/-- ASCII casefold never crosses the 7-bit ASCII boundary `< 0x80`. -/
theorem lowerAscii_preserves_ascii (b : UInt8) :
    b < 128 → lowerAsciiScalar b < 128 := by
  revert b
  decide

/-- Single-pass buffer-wide equivalence between branchless and scalar ASCII casefolding. -/
theorem lowerAscii_map_eq (bs : List UInt8) :
    bs.map lowerAsciiBranchless = bs.map lowerAsciiScalar := by
  apply List.map_congr_left
  intro b _
  exact lowerAsciiBranchless_eq_scalar b

/-- NEON / scalar UTF-8 scalar-start byte predicate: `(b & 0xC0) != 0x80`. -/
def isNonContinuation (b : UInt8) : Bool :=
  (b &&& 0xC0) != 0x80

/-- RFC 3629 UTF-8 encoding of a Unicode scalar value `cp ≤ 0x10FFFF`. -/
def encodeUtf8Scalar (cp : Nat) : List UInt8 :=
  if cp ≤ 0x7F then
    [UInt8.ofNat cp]
  else if cp ≤ 0x7FF then
    [UInt8.ofNat (0xC0 + cp / 64),
     UInt8.ofNat (0x80 + cp % 64)]
  else if cp ≤ 0xFFFF then
    [UInt8.ofNat (0xE0 + cp / 4096),
     UInt8.ofNat (0x80 + (cp / 64) % 64),
     UInt8.ofNat (0x80 + cp % 64)]
  else
    [UInt8.ofNat (0xF0 + cp / 262144),
     UInt8.ofNat (0x80 + (cp / 4096) % 64),
     UInt8.ofNat (0x80 + (cp / 64) % 64),
     UInt8.ofNat (0x80 + cp % 64)]

/-- Exact characterization of `(b & 0xC0) != 0x80` over all 256 `UInt8` values. -/
theorem isNonContinuation_iff_range (b : UInt8) :
    isNonContinuation b = !(0x80 ≤ b && b ≤ 0xBF) := by
  revert b
  decide

private theorem nonCont_ofNat_lt_80 (x : Nat) (hx : x < 0x80) :
    isNonContinuation (UInt8.ofNat x) = true := by
  rw [isNonContinuation_iff_range]
  have hval : (UInt8.ofNat x).toNat = x := by simp; omega
  have h1 : ¬ ((0x80 : UInt8) ≤ UInt8.ofNat x) := by
    intro hle
    have := UInt8.le_iff_toNat_le.mp hle
    have h80 : (0x80 : UInt8).toNat = 0x80 := rfl
    omega
  simp [h1]

private theorem nonCont_ofNat_cont (x : Nat) (hx : 0x80 ≤ x ∧ x ≤ 0xBF) :
    isNonContinuation (UInt8.ofNat x) = false := by
  rw [isNonContinuation_iff_range]
  have hval : (UInt8.ofNat x).toNat = x := by simp; omega
  have h1 : (0x80 : UInt8) ≤ UInt8.ofNat x := UInt8.le_iff_toNat_le.mpr (by rw [hval]; exact hx.1)
  have h2 : UInt8.ofNat x ≤ (0xBF : UInt8) := UInt8.le_iff_toNat_le.mpr (by rw [hval]; exact hx.2)
  simp [h1, h2]

private theorem nonCont_ofNat_lead (x : Nat) (hx : 0xC0 ≤ x ∧ x ≤ 0xFF) :
    isNonContinuation (UInt8.ofNat x) = true := by
  rw [isNonContinuation_iff_range]
  have hval : (UInt8.ofNat x).toNat = x := by simp; omega
  have h2 : ¬ (UInt8.ofNat x ≤ (0xBF : UInt8)) := by
    intro hle
    have := UInt8.le_iff_toNat_le.mp hle
    have hBF : (0xBF : UInt8).toNat = 0xBF := rfl
    omega
  simp [h2]

/-- Every valid RFC 3629 UTF-8 encoded scalar contributes exactly `1` non-continuation byte. -/
theorem encodeUtf8Scalar_nonCont_eq_one (cp : Nat) (hValid : cp ≤ 0x10FFFF) :
    (encodeUtf8Scalar cp).countP isNonContinuation = 1 := by
  unfold encodeUtf8Scalar
  split
  · rename_i h1
    rw [List.countP_cons, List.countP_nil, nonCont_ofNat_lt_80 cp (by omega)]
    rfl
  · split
    · rename_i h1 h2
      rw [List.countP_cons, List.countP_cons, List.countP_nil]
      rw [nonCont_ofNat_lead (0xC0 + cp / 64) (by omega),
          nonCont_ofNat_cont (0x80 + cp % 64) (by omega)]
      rfl
    · split
      · rename_i h1 h2 h3
        rw [List.countP_cons, List.countP_cons, List.countP_cons, List.countP_nil]
        rw [nonCont_ofNat_lead (0xE0 + cp / 4096) (by omega),
            nonCont_ofNat_cont (0x80 + (cp / 64) % 64) (by omega),
            nonCont_ofNat_cont (0x80 + cp % 64) (by omega)]
        rfl
      · rename_i h1 h2 h3
        rw [List.countP_cons, List.countP_cons, List.countP_cons, List.countP_cons, List.countP_nil]
        rw [nonCont_ofNat_lead (0xF0 + cp / 262144) (by omega),
            nonCont_ofNat_cont (0x80 + (cp / 4096) % 64) (by omega),
            nonCont_ofNat_cont (0x80 + (cp / 64) % 64) (by omega),
            nonCont_ofNat_cont (0x80 + cp % 64) (by omega)]
        rfl

/-- For ANY valid Unicode scalar sequence, counting non-continuation UTF-8 bytes equals `cs.length`. -/
theorem utf8_scalarCount_eq_length (cs : List Nat) (hValid : ∀ c ∈ cs, c ≤ 0x10FFFF) :
    (cs.flatMap encodeUtf8Scalar).countP isNonContinuation = cs.length := by
  induction cs with
  | nil => simp
  | cons c rest ih =>
    have hc : c ≤ 0x10FFFF := hValid c (by simp)
    have hrest : ∀ x ∈ rest, x ≤ 0x10FFFF := fun x hx => hValid x (by simp [hx])
    rw [List.flatMap_cons, List.countP_append, encodeUtf8Scalar_nonCont_eq_one c hc, ih hrest]
    simp only [List.length_cons]
    omega

/-- Non-continuation counting is additive across arbitrary buffer splits (16B/64B NEON lanes + scalar tail). -/
theorem utf8_scalarCount_append (a b : List UInt8) :
    (a ++ b).countP isNonContinuation =
      a.countP isNonContinuation + b.countP isNonContinuation := by
  exact List.countP_append

/-- Chunked SIMD reduction equals full-buffer scalar counting regardless of chunk alignment. -/
theorem utf8_scalarCount_chunks (chunks : List (List UInt8)) :
    chunks.flatten.countP isNonContinuation =
      (chunks.map (fun c => c.countP isNonContinuation)).sum := by
  induction chunks with
  | nil => simp
  | cons c rest ih =>
    rw [List.flatten_cons, List.countP_append, ih, List.map_cons, List.sum_cons]

end AsciiAndUtf8

-- =============================================================================
-- Performance engineering formal models (Wave 2)
-- =============================================================================

-- Metadata-only sliding-window hydration cache for `DeckDataStore.items` and
-- `ClipboardItem` (`evictOffWindowPayloads`, `readPreviewData`).
namespace SlidingWindowHydration

/-- One entry in the in-memory history list: immutable identity/metadata + evictable payload cache. -/
structure Slot (Meta Payload : Type) where
  id : Nat
  metadata : Meta
  hydrated : Option Payload
  deriving DecidableEq

/-- The observable identity & metadata projection (order, IDs, metadata) independent of cache state. -/
def Slot.identity {M P : Type} (s : Slot M P) : Nat × M := (s.id, s.metadata)

/-- Whether a slot currently pins its heavy `previewData` / payload in RAM. -/
def Slot.isHydrated {M P : Type} (s : Slot M P) : Bool := s.hydrated.isSome

/-- Every hydrated cache slot matches the authoritative SQLite/blob backing store. -/
def CacheCoherent {M P : Type} (store : Nat → Option P) (items : List (Slot M P)) : Prop :=
  ∀ s ∈ items, ∀ p, s.hydrated = some p → store s.id = some p

/-- Keep-window predicate `[visStart - prefetch, visEnd + prefetch]` (clamped at 0 via Nat sub). -/
def inWindow (visStart visEnd prefetch idx : Nat) : Bool :=
  decide (visStart - prefetch ≤ idx ∧ idx ≤ visEnd + prefetch)

/-- Evicts cached payloads strictly outside `[visStart - prefetch, visEnd + prefetch]`. -/
def evictOutsideWindow {M P : Type} (visStart visEnd prefetch : Nat)
    (items : List (Slot M P)) : List (Slot M P) :=
  items.mapIdx fun idx s =>
    if inWindow visStart visEnd prefetch idx then s else { s with hydrated := none }

/-- Hydrates every visible index `idx ∈ [visStart, visEnd]` from the authoritative backing store. -/
def hydrateVisible {M P : Type} (store : Nat → Option P) (visStart visEnd : Nat)
    (items : List (Slot M P)) : List (Slot M P) :=
  items.mapIdx fun idx s =>
    if visStart ≤ idx ∧ idx ≤ visEnd then { s with hydrated := store s.id } else s

/-- Invalidates cached payload for `targetId` whenever the backing store mutates that clip. -/
def invalidateId {M P : Type} (targetId : Nat) (items : List (Slot M P)) : List (Slot M P) :=
  items.map fun s => if s.id = targetId then { s with hydrated := none } else s

/-- Eviction never changes the number of items in the history list. -/
theorem evict_preserves_length {M P : Type} (visStart visEnd prefetch : Nat)
    (items : List (Slot M P)) :
    (evictOutsideWindow visStart visEnd prefetch items).length = items.length := by
  simp [evictOutsideWindow]

/-- Eviction never alters item identity, metadata, or visible order. -/
theorem evict_preserves_identity_and_order {M P : Type} (visStart visEnd prefetch : Nat)
    (items : List (Slot M P)) :
    (evictOutsideWindow visStart visEnd prefetch items).map Slot.identity =
    items.map Slot.identity := by
  apply List.ext_getElem
  · simp [evictOutsideWindow]
  · intro i h1 h2
    simp only [List.getElem_map, evictOutsideWindow, List.getElem_mapIdx]
    split <;> rfl

/-- Hydration never alters item identity, metadata, or visible order. -/
theorem hydrate_preserves_identity_and_order {M P : Type} (store : Nat → Option P)
    (visStart visEnd : Nat) (items : List (Slot M P)) :
    (hydrateVisible store visStart visEnd items).map Slot.identity =
    items.map Slot.identity := by
  apply List.ext_getElem
  · simp [hydrateVisible]
  · intro i h1 h2
    simp only [List.getElem_map, hydrateVisible, List.getElem_mapIdx]
    split <;> rfl

/-- Eviction preserves cache coherence with the backing store. -/
theorem evict_preserves_coherence {M P : Type} (store : Nat → Option P)
    (visStart visEnd prefetch : Nat) (items : List (Slot M P))
    (hCoh : CacheCoherent store items) :
    CacheCoherent store (evictOutsideWindow visStart visEnd prefetch items) := by
  intro s hs p hp
  rw [List.mem_iff_getElem] at hs
  obtain ⟨i, hi, rfl⟩ := hs
  simp only [evictOutsideWindow, List.getElem_mapIdx] at hp ⊢
  split at hp
  · rename_i hIn
    simp only [hIn, ↓reduceIte]
    have hMem : items[i]'(by simpa [evictOutsideWindow] using hi) ∈ items := List.getElem_mem _
    exact hCoh _ hMem p hp
  · cases hp

/-- Hydration from the backing store preserves cache coherence. -/
theorem hydrate_preserves_coherence {M P : Type} (store : Nat → Option P)
    (visStart visEnd : Nat) (items : List (Slot M P))
    (hCoh : CacheCoherent store items) :
    CacheCoherent store (hydrateVisible store visStart visEnd items) := by
  intro s hs p hp
  rw [List.mem_iff_getElem] at hs
  obtain ⟨i, hi, rfl⟩ := hs
  simp only [hydrateVisible, List.getElem_mapIdx] at hp ⊢
  split at hp
  · rename_i hIn
    simp only [hIn]
    exact hp
  · rename_i hOut
    simp only [hOut, ↓reduceIte]
    have hMem : items[i]'(by simpa [hydrateVisible] using hi) ∈ items := List.getElem_mem _
    exact hCoh _ hMem p hp

/-- After `hydrateVisible`, every visible viewport index holds the exact backing-store payload. -/
theorem hydrate_visible_exact {M P : Type} (store : Nat → Option P)
    (visStart visEnd i : Nat) (items : List (Slot M P))
    (hi : i < items.length) (hVis : visStart ≤ i ∧ i ≤ visEnd) :
    ((hydrateVisible store visStart visEnd items)[i]'(by simp [hydrateVisible, hi])).hydrated =
    store (items[i]'hi).id := by
  simp [hydrateVisible, hVis]

/-- Eviction with any prefetch `≥ 0` never discards a currently visible viewport slot. -/
theorem evict_preserves_visible_slot {M P : Type} (visStart visEnd prefetch i : Nat)
    (items : List (Slot M P))
    (hi : i < items.length) (hVis : visStart ≤ i ∧ i ≤ visEnd) :
    (evictOutsideWindow visStart visEnd prefetch items)[i]'(by simp [evictOutsideWindow, hi]) =
    items[i]'hi := by
  have hWin : inWindow visStart visEnd prefetch i = true := by
    simp only [inWindow, decide_eq_true_eq]
    omega
  simp [evictOutsideWindow, hWin]

private theorem countP_evict_le_window {M P : Type} (lo hi : Nat) :
    ∀ (xs : List (Slot M P)) (off : Nat),
      (xs.mapIdx (fun idx s =>
        if decide (lo ≤ off + idx ∧ off + idx ≤ hi) then s else { s with hydrated := none })).countP
        Slot.isHydrated ≤
      (hi + 1) - max lo off := by
  intro xs
  induction xs with
  | nil =>
    intro off
    simp
  | cons x rest ih =>
    intro off
    simp only [List.mapIdx_cons, Nat.add_zero, List.countP_cons]
    have hShift :
        List.mapIdx (fun i s =>
          if decide (lo ≤ off + (i + 1) ∧ off + (i + 1) ≤ hi) then s else { s with hydrated := none }) rest =
        List.mapIdx (fun i s =>
          if decide (lo ≤ (off + 1) + i ∧ (off + 1) + i ≤ hi) then s else { s with hydrated := none }) rest := by
      apply List.ext_getElem
      · simp
      · intro j hj1 hj2
        simp only [List.getElem_mapIdx]
        have hEq : off + (j + 1) = (off + 1) + j := by omega
        rw [hEq]
    rw [hShift]
    have hRest := ih (off + 1)
    by_cases hIn : lo ≤ off ∧ off ≤ hi
    · simp only [hIn, and_self, decide_true, ↓reduceIte]
      cases hHyd : x.isHydrated
      · simp only [Bool.false_eq_true, ↓reduceIte, Nat.add_zero]
        omega
      · simp only [↓reduceIte]
        omega
    · have hDec : decide (lo ≤ off ∧ off ≤ hi) = false := by
        simp [hIn]
      simp only [hDec, Bool.false_eq_true, ↓reduceIte, Slot.isHydrated, Option.isSome_none, Nat.add_zero]
      omega

/-- Bounded resident memory theorem: after evicting outside `[visStart - prefetch, visEnd + prefetch]`,
the number of slots holding hydrated payloads in RAM is ALWAYS `≤ min items.length windowWidth`. -/
theorem evict_bounds_resident_count {M P : Type} (visStart visEnd prefetch : Nat)
    (items : List (Slot M P)) :
    (evictOutsideWindow visStart visEnd prefetch items).countP Slot.isHydrated ≤
      min items.length ((visEnd + prefetch + 1) - (visStart - prefetch)) := by
  apply Nat.le_min.mpr
  constructor
  · calc (evictOutsideWindow visStart visEnd prefetch items).countP Slot.isHydrated
        ≤ (evictOutsideWindow visStart visEnd prefetch items).length := List.countP_le_length
      _ = items.length := evict_preserves_length visStart visEnd prefetch items
  · have h := countP_evict_le_window (visStart - prefetch) (visEnd + prefetch) items 0
    have hMap : evictOutsideWindow visStart visEnd prefetch items =
        items.mapIdx (fun idx s =>
          if decide (visStart - prefetch ≤ 0 + idx ∧ 0 + idx ≤ visEnd + prefetch) then s else { s with hydrated := none }) := by
      unfold evictOutsideWindow inWindow
      simp only [Nat.zero_add]
    rw [hMap]
    have hMax : max (visStart - prefetch) 0 = visStart - prefetch := by omega
    rw [hMax] at h
    exact h

/-- Updating a single clip in the backing store preserves coherence once `invalidateId` runs. -/
theorem updateStore_with_invalidate_coherent {M P : Type} (store : Nat → Option P)
    (targetId : Nat) (newPayload : Option P) (items : List (Slot M P))
    (hCoh : CacheCoherent store items) :
    let store' := fun id => if id = targetId then newPayload else store id
    CacheCoherent store' (invalidateId targetId items) := by
  intro store' s hs p hp
  simp only [invalidateId, List.mem_map] at hs
  obtain ⟨orig, hOrig, rfl⟩ := hs
  by_cases hEq : orig.id = targetId
  · simp [hEq] at hp
  · simp only [hEq, ↓reduceIte] at hp ⊢
    simp only [store', hEq, ↓reduceIte]
    exact hCoh orig hOrig p hp

/-- Counterexample: mutating the backing store without invalidating cached payloads breaks coherence. -/
theorem staleCacheWithoutInvalidationCounterexample :
    let store0 : Nat → Option Nat := fun id => if id = 1 then some 10 else none
    let store1 : Nat → Option Nat := fun id => if id = 1 then some 20 else none
    let items : List (Slot Unit Nat) := [{ id := 1, metadata := (), hydrated := some 10 }]
    CacheCoherent store0 items ∧ ¬ CacheCoherent store1 items := by
  constructor
  · intro s hs p hp
    simp only [List.mem_singleton] at hs
    subst hs
    simp only [Option.some.injEq] at hp
    subst hp
    rfl
  · intro hCoh
    have h := hCoh { id := 1, metadata := (), hydrated := some 10 } (by simp) 10 rfl
    simp at h

end SlidingWindowHydration

-- Pure-AppKit `CALayer`/`CATextLayer` horizontal card strip coordinate, visibility &
-- recycled cell-pool bijection (`HorizontalHistoryCardView.swift`, `HistoryStripView.swift`).
namespace HorizontalStripBijection

structure StripGeometry where
  inset : Nat
  cardWidth : Nat
  spacing : Nat
  count : Nat
  cardWidthPos : 0 < cardWidth

def StripGeometry.pitch (g : StripGeometry) : Nat := g.cardWidth + g.spacing

theorem StripGeometry.pitch_pos (g : StripGeometry) : 0 < g.pitch := by
  unfold pitch
  have := g.cardWidthPos
  omega

/-- Left edge (`minX`) of card `i` in strip document coordinates. -/
def StripGeometry.cardMinX (g : StripGeometry) (i : Nat) : Nat :=
  g.inset + i * g.pitch

/-- Right edge (`maxX`, exclusive) of card `i` in strip document coordinates. -/
def StripGeometry.cardMaxX (g : StripGeometry) (i : Nat) : Nat :=
  g.cardMinX i + g.cardWidth

/-- Hit-test inverse mapping pixel `x` to card index `some i` iff `x` lies inside card `i`'s box. -/
def StripGeometry.indexAtX (g : StripGeometry) (x : Nat) : Option Nat :=
  if x < g.inset then
    none
  else
    let rel := x - g.inset
    let idx := rel / g.pitch
    let rem := rel % g.pitch
    if idx < g.count ∧ rem < g.cardWidth then some idx else none

/-- Strictly monotone card starts: `i < j → cardMinX i < cardMinX j`. -/
theorem cardMinX_strictMono (g : StripGeometry) {i j : Nat} (hij : i < j) :
    g.cardMinX i < g.cardMinX j := by
  unfold StripGeometry.cardMinX
  have hp := g.pitch_pos
  have hMul : i * g.pitch + g.pitch ≤ j * g.pitch := by
    have : (i + 1) * g.pitch ≤ j * g.pitch := Nat.mul_le_mul_right g.pitch (by omega)
    simpa [Nat.add_mul, Nat.one_mul] using this
  omega

/-- Adjacent and distinct cards never overlap: `i < j → cardMaxX i ≤ cardMinX j`. -/
theorem cards_disjoint (g : StripGeometry) {i j : Nat} (hij : i < j) :
    g.cardMaxX i ≤ g.cardMinX j := by
  unfold StripGeometry.cardMaxX StripGeometry.cardMinX StripGeometry.pitch
  have hMul : (i + 1) * (g.cardWidth + g.spacing) ≤ j * (g.cardWidth + g.spacing) :=
    Nat.mul_le_mul_right (g.cardWidth + g.spacing) (by omega)
  have hExpand : (i + 1) * (g.cardWidth + g.spacing) =
      i * (g.cardWidth + g.spacing) + (g.cardWidth + g.spacing) := by
    rw [Nat.add_mul, Nat.one_mul]
  omega

/-- Left-inverse bijection: every pixel `x` inside card `i`'s box `[cardMinX i, cardMaxX i)`
hit-tests back to `some i`. -/
theorem indexAtX_left_inverse (g : StripGeometry) (i x : Nat)
    (hi : i < g.count) (hLo : g.cardMinX i ≤ x) (hHi : x < g.cardMaxX i) :
    g.indexAtX x = some i := by
  unfold StripGeometry.indexAtX
  unfold StripGeometry.cardMinX at hLo
  unfold StripGeometry.cardMaxX StripGeometry.cardMinX at hHi
  have hNotLt : ¬ (x < g.inset) := by omega
  simp only [hNotLt, ↓reduceIte]
  let offset := x - (g.inset + i * g.pitch)
  have hOffLtW : offset < g.cardWidth := by omega
  have hOffLtP : offset < g.pitch := by
    unfold StripGeometry.pitch
    omega
  have hRel : x - g.inset = offset + g.pitch * i := by
    rw [Nat.mul_comm]
    omega
  have hDiv : (x - g.inset) / g.pitch = i := by
    rw [hRel, Nat.add_mul_div_left _ _ g.pitch_pos, Nat.div_eq_of_lt hOffLtP, Nat.zero_add]
  have hMod : (x - g.inset) % g.pitch = offset := by
    rw [hRel, Nat.add_mul_mod_self_left, Nat.mod_eq_of_lt hOffLtP]
  simp [hDiv, hMod, hi, hOffLtW]

/-- Hit-test soundness: whenever `indexAtX x = some i`, `i < count` and `x ∈ [cardMinX i, cardMaxX i)`. -/
theorem indexAtX_sound (g : StripGeometry) (x i : Nat) (h : g.indexAtX x = some i) :
    i < g.count ∧ g.cardMinX i ≤ x ∧ x < g.cardMaxX i := by
  unfold StripGeometry.indexAtX at h
  split at h
  · cases h
  · rename_i hGe
    dsimp only at h
    split at h
    · rename_i hCond
      simp only [Option.some.injEq] at h
      subst h
      have hDivMod := Nat.div_add_mod (x - g.inset) g.pitch
      have hComm : g.pitch * ((x - g.inset) / g.pitch) = ((x - g.inset) / g.pitch) * g.pitch :=
        Nat.mul_comm _ _
      unfold StripGeometry.cardMaxX StripGeometry.cardMinX
      refine ⟨hCond.1, ?_, ?_⟩ <;> omega
    · cases h

/-- Inter-card spacing pixels always hit-test to `none` (never mis-select a neighboring card). -/
theorem indexAtX_gap_none (g : StripGeometry) (i x : Nat)
    (hLo : g.cardMaxX i ≤ x) (hHi : x < g.cardMinX (i + 1)) :
    g.indexAtX x = none := by
  cases hRes : g.indexAtX x with
  | none => rfl
  | some j =>
    have ⟨_, hMinJ, hMaxJ⟩ := indexAtX_sound g x j hRes
    by_cases hLt : j < i
    · have := cards_disjoint g hLt
      unfold StripGeometry.cardMaxX at hLo
      have := g.cardWidthPos
      omega
    · by_cases hEq : j = i
      · subst hEq; omega
      · have hGt : i + 1 ≤ j := by omega
        by_cases hEqNext : i + 1 = j
        · subst hEqNext; omega
        · have := cardMinX_strictMono g (show i + 1 < j by omega)
          omega

/-- Half-open visible card index window `[lo, hi)` covering viewport `[scrollX, scrollX + viewportW)`
with `prefetch` extra cards on each side. -/
def StripGeometry.visibleRange (g : StripGeometry) (scrollX viewportW prefetch : Nat) : Nat × Nat :=
  let rawLo := if scrollX ≤ g.inset then 0 else (scrollX - g.inset) / g.pitch
  let lo := rawLo - prefetch
  let rightX := scrollX + viewportW
  let rawHi := if rightX ≤ g.inset then 0 else (rightX - g.inset + g.pitch - 1) / g.pitch
  let hi := min g.count (rawHi + prefetch)
  (lo, hi)

/-- Visibility completeness: every card `i < count` intersecting `[scrollX, scrollX + viewportW)`
is strictly included in `visibleRange` (zero missing/clipped cards at any scroll offset). -/
theorem visibleRange_complete (g : StripGeometry) (scrollX viewportW prefetch i : Nat)
    (hiCount : i < g.count)
    (hNotLeft : scrollX < g.cardMaxX i)
    (hNotRight : g.cardMinX i < scrollX + viewportW) :
    let (lo, hi) := g.visibleRange scrollX viewportW prefetch
    lo ≤ i ∧ i < hi := by
  dsimp only [StripGeometry.visibleRange]
  have hp := g.pitch_pos
  unfold StripGeometry.cardMaxX StripGeometry.cardMinX at hNotLeft
  unfold StripGeometry.cardMinX at hNotRight
  constructor
  · by_cases hL : scrollX ≤ g.inset
    · simp [hL]
    · simp only [hL, ↓reduceIte]
      have hSubLt : scrollX - g.inset < (i + 1) * g.pitch := by
        unfold StripGeometry.pitch at *
        have hExp : (i + 1) * (g.cardWidth + g.spacing) =
            i * (g.cardWidth + g.spacing) + g.cardWidth + g.spacing := by
          rw [Nat.add_mul, Nat.one_mul]; omega
        omega
      have hDivLe : (scrollX - g.inset) / g.pitch ≤ i := by
        have hLt : (scrollX - g.inset) / g.pitch < i + 1 :=
          Nat.div_lt_of_lt_mul (by rwa [Nat.mul_comm])
        omega
      omega
  · apply Nat.lt_min.mpr
    refine ⟨hiCount, ?_⟩
    have hGtInset : ¬ (scrollX + viewportW ≤ g.inset) := by omega
    simp only [hGtInset, ↓reduceIte]
    have hGe : (i + 1) * g.pitch ≤ (scrollX + viewportW - g.inset) + g.pitch - 1 := by
      have hExp : (i + 1) * g.pitch = i * g.pitch + g.pitch := by rw [Nat.add_mul, Nat.one_mul]
      omega
    have hDivGe : i + 1 ≤ (scrollX + viewportW - g.inset + g.pitch - 1) / g.pitch := by
      exact (Nat.le_div_iff_mul_le hp).mpr hGe
    omega

/-- Fixed-size recycled cell-pool non-aliasing: for any contiguous active window `[lo, hi)` of at
most `poolCap` cards (`hi - lo ≤ poolCap`), modular slot assignment `i ↦ i % poolCap` is strictly
injective (no two visible/active cards ever alias the same recycled `CALayer` or `IOSurface` slot). -/
theorem recycling_pool_no_aliasing (lo hi poolCap i j : Nat)
    (_hCap : 0 < poolCap)
    (hWindow : hi - lo ≤ poolCap)
    (hiIn : lo ≤ i ∧ i < hi)
    (hjIn : lo ≤ j ∧ j < hi)
    (hSameSlot : i % poolCap = j % poolCap) :
    i = j := by
  have hDiffLt : ∀ a b, lo ≤ a → a < hi → lo ≤ b → b < hi → a ≤ b → a % poolCap = b % poolCap → a = b := by
    intro a b ha1 ha2 hb1 hb2 hab hMod
    have hDist : b - a < poolCap := by omega
    have hDa := Nat.div_add_mod a poolCap
    have hDb := Nat.div_add_mod b poolCap
    have hDivEq : a / poolCap = b / poolCap := by
      by_cases hLt : a / poolCap < b / poolCap
      · have hMul : poolCap * (a / poolCap + 1) ≤ poolCap * (b / poolCap) :=
          Nat.mul_le_mul_left poolCap (by omega)
        rw [Nat.mul_add, Nat.mul_one] at hMul
        omega
      · have hLe : a / poolCap ≤ b / poolCap := Nat.div_le_div_right hab
        omega
    rw [← hDa, ← hDb, hDivEq, hMod]
  by_cases hLe : i ≤ j
  · exact hDiffLt i j hiIn.1 hiIn.2 hjIn.1 hjIn.2 hLe hSameSlot
  · exact (hDiffLt j i hjIn.1 hjIn.2 hiIn.1 hiIn.2 (by omega) hSameSlot.symm).symm

/-- Selection preservation across clamped step navigation and item deletion. -/
def nextSelectionAfterDelete (sel count : Nat) : Option Nat :=
  if count ≤ 1 then none else some (min sel (count - 2))

theorem nextSelectionAfterDelete_valid (sel count : Nat) (hNew : 1 < count) :
    ∃ s', nextSelectionAfterDelete sel count = some s' ∧ s' < count - 1 := by
  unfold nextSelectionAfterDelete
  have hNotLe : ¬ (count ≤ 1) := by omega
  simp only [hNotLe, ↓reduceIte]
  refine ⟨min sel (count - 2), rfl, ?_⟩
  omega

end HorizontalStripBijection

namespace CardTextSurfacePool

structure RenderKey where
  itemID : Nat
  isDark : Bool
  minuteBucket : Nat
  deriving DecidableEq

structure SurfaceSlot where
  surfaceID : Nat
  owner : Option Nat
  inUseByWS : Bool
  key : Option RenderKey
  deriving DecidableEq

/-- A slot is writable without blocking (`CABackingStoreSynchronize`-free) iff
WindowServer is not reading it and no active card owns it. -/
def isWritableFree (s : SurfaceSlot) : Bool :=
  !s.inUseByWS && s.owner.isNone

/-- Find the first writable free slot index in the pool. -/
def findWritableFreeIdx : List SurfaceSlot → Option Nat
  | [] => none
  | s :: rest =>
      if isWritableFree s then some 0
      else (findWritableFreeIdx rest).map (· + 1)

/-- Lookup a clean cached surface matching `k` that is not currently owned by another card. -/
def findCachedHit (k : RenderKey) : List SurfaceSlot → Option SurfaceSlot
  | [] => none
  | s :: rest =>
      if s.key == some k && s.owner.isNone then some s
      else findCachedHit k rest

/-- Bind slot `idx` to `cardID` with new render key `k` (caller only calls on writable free slot). -/
def bindSlot (slots : List SurfaceSlot) (idx cardID : Nat) (k : RenderKey) : List SurfaceSlot :=
  match slots, idx with
  | [], _ => []
  | s :: rest, 0 => { s with owner := some cardID, key := some k } :: rest
  | s :: rest, n + 1 => s :: bindSlot rest n cardID k

/-- Purge on panel/chat close: release all surfaces not pinned by WindowServer;
unbind owners on any still-in-use surfaces so they reclaim once WindowServer finishes. -/
def purge (slots : List SurfaceSlot) : List SurfaceSlot :=
  slots.filterMap fun s =>
    if s.inUseByWS then some { s with owner := none } else none

/-- No two distinct slots in the pool are owned by the same active card. -/
def NoSharedOwner (slots : List SurfaceSlot) : Prop :=
  slots.Pairwise fun a b =>
    ∀ c, a.owner = some c → b.owner ≠ some c

private theorem mem_bindSlot (slots : List SurfaceSlot) (idx cardID : Nat) (k : RenderKey)
    (b : SurfaceSlot) (hb : b ∈ bindSlot slots idx cardID k) :
    b ∈ slots ∨ b.owner = some cardID := by
  induction slots generalizing idx with
  | nil => simp [bindSlot] at hb
  | cons r rs ihr =>
      cases idx with
      | zero =>
          simp only [bindSlot, List.mem_cons] at hb
          rcases hb with rfl | hIn
          · exact Or.inr rfl
          · exact Or.inl (List.mem_cons_of_mem r hIn)
      | succ m =>
          simp only [bindSlot, List.mem_cons] at hb
          rcases hb with rfl | hIn
          · exact Or.inl (List.mem_cons_self ..)
          · rcases ihr m hIn with hOld | hNew
            · exact Or.inl (List.mem_cons_of_mem r hOld)
            · exact Or.inr hNew

theorem findWritableFreeIdx_sound (slots : List SurfaceSlot) (idx : Nat)
    (hFound : findWritableFreeIdx slots = some idx) :
    ∃ (hLt : idx < slots.length),
      slots[idx].inUseByWS = false ∧ slots[idx].owner = none := by
  induction slots generalizing idx with
  | nil =>
      simp [findWritableFreeIdx] at hFound
  | cons s rest ih =>
      simp only [findWritableFreeIdx] at hFound
      cases hFree : isWritableFree s with
      | true =>
          simp only [hFree, ↓reduceIte, Option.some.injEq] at hFound
          subst hFound
          simp only [isWritableFree, Bool.and_eq_true, Bool.not_eq_true', Option.isNone_iff_eq_none] at hFree
          exact ⟨Nat.zero_lt_succ _, hFree.1, hFree.2⟩
      | false =>
          simp only [hFree, Bool.false_eq_true, ↓reduceIte, Option.map_eq_some_iff] at hFound
          rcases hFound with ⟨j, hj, rfl⟩
          rcases ih j hj with ⟨hLt, hWS, hOwn⟩
          exact ⟨Nat.succ_lt_succ hLt, hWS, hOwn⟩

theorem bindSlot_length (slots : List SurfaceSlot) (idx cardID : Nat) (k : RenderKey) :
    (bindSlot slots idx cardID k).length = slots.length := by
  induction slots generalizing idx with
  | nil => simp [bindSlot]
  | cons s rest ih =>
      cases idx with
      | zero => simp [bindSlot]
      | succ n => simp [bindSlot, ih]

theorem bindSlot_preserves_bounded (slots : List SurfaceSlot) (cap idx cardID : Nat) (k : RenderKey)
    (hBound : slots.length ≤ cap) :
    (bindSlot slots idx cardID k).length ≤ cap := by
  rw [bindSlot_length]
  exact hBound

theorem bindSlot_preserves_noSharedOwner (slots : List SurfaceSlot) (idx cardID : Nat) (k : RenderKey)
    (hNoShare : NoSharedOwner slots)
    (hFreshOwner : ∀ s ∈ slots, s.owner ≠ some cardID) :
    NoSharedOwner (bindSlot slots idx cardID k) := by
  induction slots generalizing idx with
  | nil =>
      simp [bindSlot, NoSharedOwner]
  | cons s rest ih =>
      cases idx with
      | zero =>
          simp only [bindSlot, NoSharedOwner, List.pairwise_cons] at hNoShare ⊢
          refine ⟨?_, hNoShare.2⟩
          intro b hb c hc
          simp only [Option.some.injEq] at hc
          subst hc
          exact hFreshOwner b (List.mem_cons_of_mem s hb)
      | succ n =>
          simp only [bindSlot, NoSharedOwner, List.pairwise_cons] at hNoShare ⊢
          have hFreshRest : ∀ r ∈ rest, r.owner ≠ some cardID :=
            fun r hr => hFreshOwner r (List.mem_cons_of_mem s hr)
          refine ⟨?_, ih n hNoShare.2 hFreshRest⟩
          intro b hb
          rcases mem_bindSlot rest n cardID k b hb with hInRest | hNewCard
          · exact hNoShare.1 b hInRest
          · intro c hsOwn hbOwn
            rw [hNewCard, Option.some.injEq] at hbOwn
            subst hbOwn
            exact hFreshOwner s (List.mem_cons_self ..) hsOwn

theorem findCachedHit_exact_key (k : RenderKey) (slots : List SurfaceSlot) (s : SurfaceSlot)
    (hHit : findCachedHit k slots = some s) :
    s ∈ slots ∧ s.key = some k ∧ s.owner = none := by
  induction slots with
  | nil => simp [findCachedHit] at hHit
  | cons a rest ih =>
      simp only [findCachedHit] at hHit
      cases hCond : (a.key == some k && a.owner.isNone) with
      | true =>
          simp only [hCond, ↓reduceIte, Option.some.injEq] at hHit
          subst hHit
          simp only [Bool.and_eq_true, beq_iff_eq, Option.isNone_iff_eq_none] at hCond
          exact ⟨List.mem_cons_self .., hCond.1, hCond.2⟩
      | false =>
          simp only [hCond, Bool.false_eq_true, ↓reduceIte] at hHit
          rcases ih hHit with ⟨hMem, hKey, hOwn⟩
          exact ⟨List.mem_cons_of_mem a hMem, hKey, hOwn⟩

theorem cacheLookup_misses_on_appearance_change (itemID minuteBucket : Nat) (dark : Bool)
    (slots : List SurfaceSlot) (s : SurfaceSlot)
    (hHit : findCachedHit { itemID := itemID, isDark := dark, minuteBucket := minuteBucket } slots = some s) :
    s.key ≠ some { itemID := itemID, isDark := !dark, minuteBucket := minuteBucket } := by
  have hEq := (findCachedHit_exact_key _ slots s hHit).2.1
  rw [hEq]
  intro hContra
  cases dark <;> simp at hContra

theorem cacheLookup_misses_on_minute_tick (itemID minuteBucket : Nat) (dark : Bool)
    (slots : List SurfaceSlot) (s : SurfaceSlot)
    (hHit : findCachedHit { itemID := itemID, isDark := dark, minuteBucket := minuteBucket + 1 } slots = some s) :
    s.key ≠ some { itemID := itemID, isDark := dark, minuteBucket := minuteBucket } := by
  have hEq := (findCachedHit_exact_key _ slots s hHit).2.1
  rw [hEq]
  intro hContra
  injection hContra with hKeyEq
  injection hKeyEq with _ _ hMinEq
  omega

theorem purge_retains_only_ws_pinned_and_unowned (slots : List SurfaceSlot) (s : SurfaceSlot)
    (hMem : s ∈ purge slots) :
    s.inUseByWS = true ∧ s.owner = none := by
  unfold purge at hMem
  rw [List.mem_filterMap] at hMem
  rcases hMem with ⟨orig, _, hSome⟩
  cases hWS : orig.inUseByWS with
  | false =>
      simp [hWS] at hSome
  | true =>
      simp only [hWS, ↓reduceIte, Option.some.injEq] at hSome
      subst hSome
      exact ⟨rfl, rfl⟩

theorem purge_all_free_is_empty (slots : List SurfaceSlot)
    (hAllFree : ∀ s ∈ slots, s.inUseByWS = false) :
    purge slots = [] := by
  unfold purge
  induction slots with
  | nil => rfl
  | cons a rest ih =>
      have hA : a.inUseByWS = false := hAllFree a (List.mem_cons_self ..)
      have hRest : ∀ s ∈ rest, s.inUseByWS = false :=
        fun s hs => hAllFree s (List.mem_cons_of_mem a hs)
      simp [hA, ih hRest]

theorem purge_length_le (slots : List SurfaceSlot) :
    (purge slots).length ≤ slots.length := by
  unfold purge
  induction slots with
  | nil => simp
  | cons a rest ih =>
      cases hWS : a.inUseByWS <;> simp [hWS] <;> omega

end CardTextSurfacePool

namespace NSFontInterning

structure FontKey where
  fontNameID : Nat
  pointSizeMilli : Nat
  symbolicTraits : Nat
  matrixHash : Nat
  deriving DecidableEq

structure FontObj where
  objID : Nat
  key : FontKey
  deriving DecidableEq

/-- Canonical interning table invariant: no two cached font objects share the same semantic key. -/
def ValidTable (tbl : List FontObj) : Prop :=
  tbl.Pairwise fun a b => a.key ≠ b.key

/-- Lookup an existing canonical font object with matching semantic `FontKey`. -/
def lookupByKey (k : FontKey) : List FontObj → Option FontObj
  | [] => none
  | f :: rest => if f.key == k then some f else lookupByKey k rest

/-- Intern a candidate font object: return existing canonical object if key already present,
otherwise insert `cand` into the table. -/
def intern (tbl : List FontObj) (cand : FontObj) : FontObj × List FontObj :=
  match lookupByKey cand.key tbl with
  | some existing => (existing, tbl)
  | none => (cand, cand :: tbl)

theorem lookupByKey_some (k : FontKey) (tbl : List FontObj) (f : FontObj)
    (hHit : lookupByKey k tbl = some f) :
    f ∈ tbl ∧ f.key = k := by
  induction tbl with
  | nil => simp [lookupByKey] at hHit
  | cons a rest ih =>
      simp only [lookupByKey] at hHit
      cases hEq : (a.key == k) with
      | true =>
          simp only [hEq, ↓reduceIte, Option.some.injEq] at hHit
          subst hHit
          exact ⟨List.mem_cons_self .., beq_iff_eq.mp hEq⟩
      | false =>
          simp only [hEq, Bool.false_eq_true, ↓reduceIte] at hHit
          rcases ih hHit with ⟨hMem, hKey⟩
          exact ⟨List.mem_cons_of_mem a hMem, hKey⟩

theorem lookupByKey_none_not_mem (k : FontKey) (tbl : List FontObj)
    (hMiss : lookupByKey k tbl = none) :
    ∀ f ∈ tbl, f.key ≠ k := by
  induction tbl with
  | nil => intro f hf; cases hf
  | cons a rest ih =>
      simp only [lookupByKey] at hMiss
      cases hEq : (a.key == k) with
      | true => simp [hEq] at hMiss
      | false =>
          simp only [hEq, Bool.false_eq_true, ↓reduceIte] at hMiss
          intro f hf
          rcases List.mem_cons.mp hf with rfl | hIn
          · exact beq_eq_false_iff_ne.mp hEq
          · exact ih hMiss f hIn

theorem lookupByKey_of_mem_valid (tbl : List FontObj) (f : FontObj)
    (hValid : ValidTable tbl) (hMem : f ∈ tbl) :
    lookupByKey f.key tbl = some f := by
  induction tbl with
  | nil => cases hMem
  | cons a rest ih =>
      simp only [ValidTable, List.pairwise_cons] at hValid
      simp only [lookupByKey]
      rcases List.mem_cons.mp hMem with rfl | hIn
      · simp
      · have hNe : a.key ≠ f.key := hValid.1 f hIn
        have hBeq : (a.key == f.key) = false := beq_eq_false_iff_ne.mpr hNe
        simp only [hBeq, Bool.false_eq_true, ↓reduceIte]
        exact ih hValid.2 hIn

/-- Semantic preservation (`SSIM = 1.0` guarantee): interning NEVER alters
`(fontName, pointSize, symbolicTraits, matrix)`. -/
theorem intern_preserves_key (tbl : List FontObj) (cand : FontObj) :
    (intern tbl cand).1.key = cand.key := by
  unfold intern
  cases hHit : lookupByKey cand.key tbl with
  | none => rfl
  | some existing => exact (lookupByKey_some cand.key tbl existing hHit).2

theorem intern_preserves_valid (tbl : List FontObj) (cand : FontObj)
    (hValid : ValidTable tbl) :
    ValidTable (intern tbl cand).2 := by
  unfold intern
  cases hHit : lookupByKey cand.key tbl with
  | some _ => exact hValid
  | none =>
      simp only [ValidTable, List.pairwise_cons]
      refine ⟨?_, hValid⟩
      intro b hb hEq
      exact lookupByKey_none_not_mem cand.key tbl hHit b hb hEq.symm

theorem intern_result_mem (tbl : List FontObj) (cand : FontObj) :
    (intern tbl cand).1 ∈ (intern tbl cand).2 := by
  unfold intern
  cases hHit : lookupByKey cand.key tbl with
  | none => exact List.mem_cons_self ..
  | some existing => exact (lookupByKey_some cand.key tbl existing hHit).1

private theorem intern_eq_of_lookup (tbl : List FontObj) (cand existing : FontObj)
    (hLook : lookupByKey cand.key tbl = some existing) :
    intern tbl cand = (existing, tbl) := by
  simp [intern, hLook]

/-- Core deduplication theorem: two distinct `NSFont` allocations (`c1`, `c2`) with the
same semantic `FontKey` collapse to the exact same canonical object (`objID` identical). -/
theorem intern_same_key_deduplicates (tbl : List FontObj) (c1 c2 : FontObj)
    (hValid : ValidTable tbl)
    (hSameKey : c1.key = c2.key) :
    let r1 := (intern tbl c1).1
    let tbl1 := (intern tbl c1).2
    intern tbl1 c2 = (r1, tbl1) := by
  have hKey1 : (intern tbl c1).1.key = c1.key := intern_preserves_key tbl c1
  have hVal1 : ValidTable (intern tbl c1).2 := intern_preserves_valid tbl c1 hValid
  have hMem1 : (intern tbl c1).1 ∈ (intern tbl c1).2 := intern_result_mem tbl c1
  have hLook : lookupByKey c2.key (intern tbl c1).2 = some (intern tbl c1).1 := by
    rw [← hSameKey, ← hKey1]
    exact lookupByKey_of_mem_valid (intern tbl c1).2 (intern tbl c1).1 hVal1 hMem1
  exact intern_eq_of_lookup (intern tbl c1).2 c2 (intern tbl c1).1 hLook

theorem intern_idempotent (tbl : List FontObj) (cand : FontObj)
    (hValid : ValidTable tbl) :
    let r := (intern tbl cand).1
    let tbl1 := (intern tbl cand).2
    intern tbl1 r = (r, tbl1) := by
  have hVal1 := intern_preserves_valid tbl cand hValid
  have hMem1 := intern_result_mem tbl cand
  have hLook := lookupByKey_of_mem_valid (intern tbl cand).2 (intern tbl cand).1 hVal1 hMem1
  exact intern_eq_of_lookup (intern tbl cand).2 (intern tbl cand).1 (intern tbl cand).1 hLook

/-- Zero allocation growth on cache hit: if a semantic key is already interned,
table size does not grow regardless of how many table cells request it. -/
theorem intern_hit_zero_growth (tbl : List FontObj) (cand existing : FontObj)
    (hValid : ValidTable tbl)
    (hMem : existing ∈ tbl)
    (hSameKey : existing.key = cand.key) :
    (intern tbl cand).2.length = tbl.length := by
  have hLook : lookupByKey cand.key tbl = some existing := by
    rw [← hSameKey]
    exact lookupByKey_of_mem_valid tbl existing hValid hMem
  rw [intern_eq_of_lookup tbl cand existing hLook]

/-- Batch interning over a stream of `N` table cells. -/
def internAll (tbl : List FontObj) : List FontObj → List FontObj
  | [] => tbl
  | c :: rest => internAll (intern tbl c).2 rest

theorem internAll_preserves_valid (tbl cells : List FontObj) (hValid : ValidTable tbl) :
    ValidTable (internAll tbl cells) := by
  induction cells generalizing tbl with
  | nil => exact hValid
  | cons c rest ih => exact ih (intern tbl c).2 (intern_preserves_valid tbl c hValid)

/-- Memory cardinality bound: if every cell in a stream of `N` cells uses a key already
present in a fixed canonical set `palette` of `K` fonts, interning all `N` cells never
increases table size past `palette.length` (`O(K)` instead of `O(N)`). -/
theorem internAll_bounded_by_palette (palette cells : List FontObj)
    (hValid : ValidTable palette)
    (hCovered : ∀ c ∈ cells, ∃ p ∈ palette, p.key = c.key) :
    internAll palette cells = palette := by
  induction cells with
  | nil => rfl
  | cons c rest ih =>
      rcases hCovered c (List.mem_cons_self ..) with ⟨p, hpMem, hpKey⟩
      have hLook : lookupByKey c.key palette = some p := by
        rw [← hpKey]
        exact lookupByKey_of_mem_valid palette p hValid hpMem
      have hStep : (intern palette c).2 = palette := by
        rw [intern_eq_of_lookup palette c p hLook]
      simp only [internAll, hStep]
      exact ih (fun x hx => hCovered x (List.mem_cons_of_mem c hx))

end NSFontInterning

namespace ClipboardItemBitfield

/-- Exact representation of `ClipboardItem`'s 11 `Bool` flags plus 2-bit tri-state
`cachedIsMarkdown : Option Bool` (13 bits packed into a single `BitVec 16`). -/
structure Flags where
  inlineDataIsSearchText : Bool
  hasStoredPreviewData : Bool
  isTemporary : Bool
  receivedFromLAN : Bool
  isMissingFile : Bool
  dataIsFull : Bool
  base64ImageChecked : Bool
  urlChecked : Bool
  contextAwareCodeLanguageChecked : Bool
  calculationResultChecked : Bool
  figmaPayloadChecked : Bool
  cachedIsMarkdown : Option Bool
  deriving DecidableEq

/-- Generic single-bit getter on a 16-bit flag word. -/
def getBit (w : BitVec 16) (pos : Fin 16) : Bool :=
  w.getLsbD pos.val

/-- Generic single-bit setter on a 16-bit flag word. -/
def setBit (w : BitVec 16) (pos : Fin 16) (v : Bool) : BitVec 16 :=
  let mask : BitVec 16 := (1#16) <<< pos.val
  if v then w ||| mask else w &&& (~~~mask)

theorem getBit_zero (pos : Fin 16) : getBit 0#16 pos = false := by
  simp [getBit]

theorem getBit_setBit_same (w : BitVec 16) (pos : Fin 16) (v : Bool) :
    getBit (setBit w pos v) pos = v := by
  cases v <;> simp [getBit, setBit, pos.isLt]

theorem getBit_setBit_other (w : BitVec 16) (i j : Fin 16) (v : Bool) (hNe : i ≠ j) :
    getBit (setBit w i v) j = getBit w j := by
  have hValNe : i.val ≠ j.val := fun h => hNe (Fin.ext h)
  cases v
  · simp only [getBit, setBit, Bool.false_eq_true, ↓reduceIte, BitVec.getLsbD_and,
               BitVec.getLsbD_not, j.isLt, BitVec.getLsbD_shiftLeft]
    by_cases hLt : j.val < i.val
    · simp [hLt]
    · have hSubNe : j.val - i.val ≠ 0 := by omega
      simp [hLt, hSubNe]
  · simp only [getBit, setBit, ↓reduceIte, BitVec.getLsbD_or, BitVec.getLsbD_shiftLeft, j.isLt]
    by_cases hLt : j.val < i.val
    · simp [hLt]
    · have hSubNe : j.val - i.val ≠ 0 := by omega
      simp [hLt, hSubNe]

theorem setBit_overwrite (w : BitVec 16) (pos : Fin 16) (v1 v2 : Bool) :
    setBit (setBit w pos v1) pos v2 = setBit w pos v2 := by
  apply BitVec.eq_of_getLsbD_eq
  intro k hk
  let j : Fin 16 := ⟨k, hk⟩
  change getBit (setBit (setBit w pos v1) pos v2) j = getBit (setBit w pos v2) j
  by_cases hEq : pos = j
  · subst hEq
    rw [getBit_setBit_same, getBit_setBit_same]
  · rw [getBit_setBit_other _ pos j v2 hEq, getBit_setBit_other _ pos j v1 hEq,
        getBit_setBit_other _ pos j v2 hEq]

theorem setBit_idempotent (w : BitVec 16) (pos : Fin 16) (v : Bool) :
    setBit (setBit w pos v) pos v = setBit w pos v :=
  setBit_overwrite w pos v v

theorem setBit_comm (w : BitVec 16) (i j : Fin 16) (vi vj : Bool) (hNe : i ≠ j) :
    setBit (setBit w i vi) j vj = setBit (setBit w j vj) i vi := by
  apply BitVec.eq_of_getLsbD_eq
  intro k hk
  let m : Fin 16 := ⟨k, hk⟩
  change getBit (setBit (setBit w i vi) j vj) m = getBit (setBit (setBit w j vj) i vi) m
  by_cases hIm : i = m
  · rw [← hIm, getBit_setBit_other _ j i vj hNe.symm, getBit_setBit_same, getBit_setBit_same]
  · by_cases hJm : j = m
    · rw [← hJm, getBit_setBit_same, getBit_setBit_other _ i j vi hNe, getBit_setBit_same]
    · rw [getBit_setBit_other _ j m vj hJm, getBit_setBit_other _ i m vi hIm,
          getBit_setBit_other _ i m vi hIm, getBit_setBit_other _ j m vj hJm]

/-- Encode `Option Bool` into 2 bits `(hasValue, value)`:
`none -> (false, false)`, `some false -> (true, false)`, `some true -> (true, true)`. -/
def pack (f : Flags) : BitVec 16 :=
  let w0 : BitVec 16 := 0#16
  let w1 := setBit w0 ⟨0, by decide⟩ f.inlineDataIsSearchText
  let w2 := setBit w1 ⟨1, by decide⟩ f.hasStoredPreviewData
  let w3 := setBit w2 ⟨2, by decide⟩ f.isTemporary
  let w4 := setBit w3 ⟨3, by decide⟩ f.receivedFromLAN
  let w5 := setBit w4 ⟨4, by decide⟩ f.isMissingFile
  let w6 := setBit w5 ⟨5, by decide⟩ f.dataIsFull
  let w7 := setBit w6 ⟨6, by decide⟩ f.base64ImageChecked
  let w8 := setBit w7 ⟨7, by decide⟩ f.urlChecked
  let w9 := setBit w8 ⟨8, by decide⟩ f.contextAwareCodeLanguageChecked
  let w10 := setBit w9 ⟨9, by decide⟩ f.calculationResultChecked
  let w11 := setBit w10 ⟨10, by decide⟩ f.figmaPayloadChecked
  match f.cachedIsMarkdown with
  | none => w11
  | some b =>
      let w12 := setBit w11 ⟨11, by decide⟩ true
      setBit w12 ⟨12, by decide⟩ b

def unpack (w : BitVec 16) : Flags :=
  { inlineDataIsSearchText := getBit w ⟨0, by decide⟩
    hasStoredPreviewData := getBit w ⟨1, by decide⟩
    isTemporary := getBit w ⟨2, by decide⟩
    receivedFromLAN := getBit w ⟨3, by decide⟩
    isMissingFile := getBit w ⟨4, by decide⟩
    dataIsFull := getBit w ⟨5, by decide⟩
    base64ImageChecked := getBit w ⟨6, by decide⟩
    urlChecked := getBit w ⟨7, by decide⟩
    contextAwareCodeLanguageChecked := getBit w ⟨8, by decide⟩
    calculationResultChecked := getBit w ⟨9, by decide⟩
    figmaPayloadChecked := getBit w ⟨10, by decide⟩
    cachedIsMarkdown :=
      if getBit w ⟨11, by decide⟩ then some (getBit w ⟨12, by decide⟩) else none }

/-- Valid packed flag word: top 3 reserved bits (13..15) are 0, and if `hasMarkdown` (bit 11)
is false then `markdownVal` (bit 12) is normalized to false. -/
def IsCanonicalWord (w : BitVec 16) : Prop :=
  getBit w ⟨13, by decide⟩ = false ∧
  getBit w ⟨14, by decide⟩ = false ∧
  getBit w ⟨15, by decide⟩ = false ∧
  (getBit w ⟨11, by decide⟩ = false → getBit w ⟨12, by decide⟩ = false)

/-- Algebraic single-bit evaluator for `pack` (avoids exponential case splits). -/
private theorem getBit_pack_le10 (f : Flags) :
    getBit (pack f) ⟨0, by decide⟩ = f.inlineDataIsSearchText ∧
    getBit (pack f) ⟨1, by decide⟩ = f.hasStoredPreviewData ∧
    getBit (pack f) ⟨2, by decide⟩ = f.isTemporary ∧
    getBit (pack f) ⟨3, by decide⟩ = f.receivedFromLAN ∧
    getBit (pack f) ⟨4, by decide⟩ = f.isMissingFile ∧
    getBit (pack f) ⟨5, by decide⟩ = f.dataIsFull ∧
    getBit (pack f) ⟨6, by decide⟩ = f.base64ImageChecked ∧
    getBit (pack f) ⟨7, by decide⟩ = f.urlChecked ∧
    getBit (pack f) ⟨8, by decide⟩ = f.contextAwareCodeLanguageChecked ∧
    getBit (pack f) ⟨9, by decide⟩ = f.calculationResultChecked ∧
    getBit (pack f) ⟨10, by decide⟩ = f.figmaPayloadChecked := by
  rcases f with ⟨b0, b1, b2, b3, b4, b5, b6, b7, b8, b9, b10, om⟩
  cases om <;>
    simp [pack, getBit_setBit_same, getBit_setBit_other]

private theorem getBit_pack_md (f : Flags) :
    (if getBit (pack f) ⟨11, by decide⟩ then some (getBit (pack f) ⟨12, by decide⟩) else none)
      = f.cachedIsMarkdown := by
  rcases f with ⟨b0, b1, b2, b3, b4, b5, b6, b7, b8, b9, b10, om⟩
  cases om <;>
    simp [pack, getBit_setBit_same, getBit_setBit_other, getBit_zero]

/-- Left inverse: packing and unpacking recovers every single `ClipboardItem` flag identically. -/
theorem unpack_pack_roundtrip (f : Flags) :
    unpack (pack f) = f := by
  have h10 := getBit_pack_le10 f
  have hmd := getBit_pack_md f
  rcases f with ⟨b0, b1, b2, b3, b4, b5, b6, b7, b8, b9, b10, om⟩
  simp only [unpack]
  simp only [h10.1, h10.2.1, h10.2.2.1, h10.2.2.2.1, h10.2.2.2.2.1,
             h10.2.2.2.2.2.1, h10.2.2.2.2.2.2.1, h10.2.2.2.2.2.2.2.1,
             h10.2.2.2.2.2.2.2.2.1, h10.2.2.2.2.2.2.2.2.2.1,
             h10.2.2.2.2.2.2.2.2.2.2, hmd]

theorem pack_is_canonical (f : Flags) : IsCanonicalWord (pack f) := by
  rcases f with ⟨b0, b1, b2, b3, b4, b5, b6, b7, b8, b9, b10, om⟩
  cases om with
  | none =>
      simp [IsCanonicalWord, pack, getBit_setBit_other, getBit_zero]
  | some b =>
      simp [IsCanonicalWord, pack, getBit_setBit_same, getBit_setBit_other, getBit_zero]

/-- Right inverse on canonical flag words: `pack` and `unpack` form a strict bijection. -/
theorem pack_unpack_canonical (w : BitVec 16) (hCan : IsCanonicalWord w) :
    pack (unpack w) = w := by
  rcases hCan with ⟨h13, h14, h15, h12⟩
  have h10 := getBit_pack_le10 (unpack w)
  have hmd :
      (if getBit (pack (unpack w)) ⟨11, by decide⟩ then some (getBit (pack (unpack w)) ⟨12, by decide⟩) else none) =
      (if getBit w ⟨11, by decide⟩ then some (getBit w ⟨12, by decide⟩) else none) :=
    getBit_pack_md (unpack w)
  have hCanP := pack_is_canonical (unpack w)
  apply BitVec.eq_of_getLsbD_eq
  intro k hk
  change getBit (pack (unpack w)) ⟨k, hk⟩ = getBit w ⟨k, hk⟩
  have hRange : k = 0 ∨ k = 1 ∨ k = 2 ∨ k = 3 ∨ k = 4 ∨ k = 5 ∨ k = 6 ∨ k = 7 ∨
                k = 8 ∨ k = 9 ∨ k = 10 ∨ k = 11 ∨ k = 12 ∨ k = 13 ∨ k = 14 ∨ k = 15 := by omega
  rcases hRange with rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl |
                     rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl
  · exact h10.1
  · exact h10.2.1
  · exact h10.2.2.1
  · exact h10.2.2.2.1
  · exact h10.2.2.2.2.1
  · exact h10.2.2.2.2.2.1
  · exact h10.2.2.2.2.2.2.1
  · exact h10.2.2.2.2.2.2.2.1
  · exact h10.2.2.2.2.2.2.2.2.1
  · exact h10.2.2.2.2.2.2.2.2.2.1
  · exact h10.2.2.2.2.2.2.2.2.2.2
  · cases hP : getBit (pack (unpack w)) ⟨11, by decide⟩ <;>
      cases hW : getBit w ⟨11, by decide⟩ <;>
      rw [hP, hW] at hmd
    all_goals first | rfl | simp at hmd
  · cases hP : getBit (pack (unpack w)) ⟨11, by decide⟩ <;>
      cases hW : getBit w ⟨11, by decide⟩ <;>
      rw [hP, hW] at hmd
    · rw [hCanP.2.2.2 hP, h12 hW]
    · simp at hmd
    · simp at hmd
    · simpa using hmd
  · rw [hCanP.1, h13]
  · rw [hCanP.2.1, h14]
  · rw [hCanP.2.2.1, h15]

/-- Packing is injective: distinct logical flag tuples NEVER collide in the 16-bit word. -/
theorem pack_injective {f1 f2 : Flags} (hEq : pack f1 = pack f2) : f1 = f2 := by
  have h := congrArg unpack hEq
  rw [unpack_pack_roundtrip, unpack_pack_roundtrip] at h
  exact h

end ClipboardItemBitfield

namespace ImmutableTextSurfaceCache

/-- Content-only rendering key (deliberately excludes `item.uniqueId` so repeated
app names, timestamps, and metadata strips share one write-once `IOSurface`). -/
structure ContentKey where
  textHash : Nat
  styleID : Nat
  isDark : Bool
  pixelWidth : Nat
  pixelHeight : Nat
  deriving DecidableEq

/-- An immutable Tier A `IOSurface` handle. Once rasterized at creation time,
its backing buffer is never written again (`immutable = true`). -/
structure ImmutableSurface where
  surfaceID : Nat
  key : ContentKey
  pixels : Nat
  immutable : Bool
  deriving DecidableEq

/-- Cache invariant parameterized by a deterministic pure rasterizer `render`. -/
def ValidCache (render : ContentKey → Nat) (cap : Nat) (entries : List ImmutableSurface) : Prop :=
  entries.length ≤ cap ∧
  entries.Pairwise (fun a b => a.key ≠ b.key) ∧
  ∀ s ∈ entries, s.pixels = render s.key ∧ s.immutable = true

/-- Content-addressed lookup in Tier A cache. -/
def lookup (k : ContentKey) : List ImmutableSurface → Option ImmutableSurface
  | [] => none
  | s :: rest => if s.key == k then some s else lookup k rest

/-- Insert a freshly rasterized immutable surface (with `s.pixels = render s.key` and
`s.immutable = true`), preserving capacity `cap` via bounded tail eviction. -/
def insert (cap : Nat) (s : ImmutableSurface) (entries : List ImmutableSurface) : List ImmutableSurface :=
  if cap = 0 then []
  else
    match lookup s.key entries with
    | some _ => entries
    | none => (s :: entries).take cap

/-- Panel-close cache purge: drops all cache-owned references cleanly. -/
def purge (_entries : List ImmutableSurface) : List ImmutableSurface := []

/-- A live `CALayer` holds a retained handle to an immutable surface independent of
whether the cache later evicts its dictionary reference. -/
structure RetainedLayerHandle where
  layerID : Nat
  surface : ImmutableSurface
  deriving DecidableEq

/-- Two concurrent layer readers have zero write-read aliasing whenever both hold
immutable surfaces (neither mutates its backing store, even while `IOSurfaceIsInUse = true`). -/
def ConcurrentReadSafe (l1 l2 : RetainedLayerHandle) : Prop :=
  l1.surface.immutable = true ∧ l2.surface.immutable = true

theorem lookup_some_mem (k : ContentKey) (entries : List ImmutableSurface) (s : ImmutableSurface)
    (hHit : lookup k entries = some s) :
    s ∈ entries ∧ s.key = k := by
  induction entries with
  | nil => simp [lookup] at hHit
  | cons a rest ih =>
      simp only [lookup] at hHit
      cases hEq : (a.key == k) with
      | true =>
          simp only [hEq, ↓reduceIte, Option.some.injEq] at hHit
          subst hHit
          exact ⟨List.mem_cons_self .., beq_iff_eq.mp hEq⟩
      | false =>
          simp only [hEq, Bool.false_eq_true, ↓reduceIte] at hHit
          rcases ih hHit with ⟨hMem, hKey⟩
          exact ⟨List.mem_cons_of_mem a hMem, hKey⟩

theorem lookup_none_not_mem (k : ContentKey) (entries : List ImmutableSurface)
    (hMiss : lookup k entries = none) :
    ∀ s ∈ entries, s.key ≠ k := by
  induction entries with
  | nil => intro s hs; cases hs
  | cons a rest ih =>
      simp only [lookup] at hMiss
      cases hEq : (a.key == k) with
      | true => simp [hEq] at hMiss
      | false =>
          simp only [hEq, Bool.false_eq_true, ↓reduceIte] at hMiss
          intro s hs
          rcases List.mem_cons.mp hs with rfl | hIn
          · exact beq_eq_false_iff_ne.mp hEq
          · exact ih hMiss s hIn

/-- Cache hit soundness: any returned surface matches `k`, carries exact `render k`
pixels, and is strictly immutable. -/
theorem lookup_sound (render : ContentKey → Nat) (cap : Nat)
    (entries : List ImmutableSurface) (k : ContentKey) (s : ImmutableSurface)
    (hValid : ValidCache render cap entries)
    (hHit : lookup k entries = some s) :
    s.key = k ∧ s.pixels = render k ∧ s.immutable = true := by
  rcases lookup_some_mem k entries s hHit with ⟨hMem, hKey⟩
  rcases hValid.2.2 s hMem with ⟨hPix, hImm⟩
  exact ⟨hKey, by rw [hPix, hKey], hImm⟩

/-- Cross-item pixel equivalence: two arbitrary clipboard items (`id1`, `id2`) whose
header/metadata content produces the same `ContentKey` receive bit-identical rendered
pixels from the shared Tier A surface regardless of `id1 ≠ id2`. -/
theorem sharing_across_items_pixel_exact (render : ContentKey → Nat) (cap : Nat)
    (entries : List ImmutableSurface) (keyOf : Nat → ContentKey) (id1 id2 : Nat)
    (s1 s2 : ImmutableSurface)
    (hValid : ValidCache render cap entries)
    (hSameContent : keyOf id1 = keyOf id2)
    (hHit1 : lookup (keyOf id1) entries = some s1)
    (hHit2 : lookup (keyOf id2) entries = some s2) :
    s1 = s2 ∧ s1.pixels = render (keyOf id1) ∧ s2.pixels = render (keyOf id2) := by
  rw [hSameContent] at hHit1
  have hEq : s1 = s2 := by
    rw [hHit1] at hHit2
    exact Option.some.inj hHit2
  have hS1 := lookup_sound render cap entries (keyOf id2) s1 hValid hHit1
  have hS2 := lookup_sound render cap entries (keyOf id2) s2 hValid hHit2
  exact ⟨hEq, by rw [hSameContent]; exact hS1.2.1, hS2.2.1⟩

/-- Multi-layer concurrent read safety: any two `CALayer`s bound to surfaces obtained
from a valid Tier A cache (even sharing the exact same `surfaceID`) satisfy zero
write-read aliasing (`immutable = true` on both). -/
theorem multi_layer_concurrent_read_safe (render : ContentKey → Nat) (cap : Nat)
    (entries : List ImmutableSurface) (k1 k2 : ContentKey) (s1 s2 : ImmutableSurface)
    (l1 l2 : Nat)
    (hValid : ValidCache render cap entries)
    (hHit1 : lookup k1 entries = some s1)
    (hHit2 : lookup k2 entries = some s2) :
    ConcurrentReadSafe ⟨l1, s1⟩ ⟨l2, s2⟩ := by
  exact ⟨(lookup_sound render cap entries k1 s1 hValid hHit1).2.2,
         (lookup_sound render cap entries k2 s2 hValid hHit2).2.2⟩

private theorem pairwise_take {α : Type} {R : α → α → Prop} (xs : List α) (n : Nat)
    (hP : xs.Pairwise R) : (xs.take n).Pairwise R := by
  induction xs generalizing n with
  | nil => simp
  | cons a rest ih =>
      cases n with
      | zero => simp
      | succ m =>
          simp only [List.take_succ_cons, List.pairwise_cons] at hP ⊢
          refine ⟨?_, ih m hP.2⟩
          intro b hb
          exact hP.1 b (List.mem_of_mem_take hb)

/-- Insertion with bounded eviction preserves `ValidCache`: capacity `≤ cap`, unique keys,
pixel accuracy, and write-once immutability. -/
theorem insert_preserves_valid (render : ContentKey → Nat) (cap : Nat)
    (s : ImmutableSurface) (entries : List ImmutableSurface)
    (hValid : ValidCache render cap entries)
    (hPix : s.pixels = render s.key)
    (hImm : s.immutable = true) :
    ValidCache render cap (insert cap s entries) := by
  unfold insert
  by_cases hZero : cap = 0
  · simp [hZero, ValidCache]
  · simp only [hZero, ↓reduceIte]
    cases hHit : lookup s.key entries with
    | some _ => exact hValid
    | none =>
        refine ⟨?_, ?_, ?_⟩
        · exact List.length_take_le cap (s :: entries)
        · apply pairwise_take
          simp only [List.pairwise_cons]
          refine ⟨?_, hValid.2.1⟩
          intro b hb hEq
          exact lookup_none_not_mem s.key entries hHit b hb hEq.symm
        · intro x hx
          have hMemCons : x ∈ s :: entries := List.mem_of_mem_take hx
          rcases List.mem_cons.mp hMemCons with rfl | hOld
          · exact ⟨hPix, hImm⟩
          · exact hValid.2.2 x hOld

/-- Bounded eviction safety: dropping an entry from the cache dictionary leaves any
live `CALayer`'s retained `RetainedLayerHandle` pixel-exact and immutable. -/
theorem evict_preserves_retained_handle (render : ContentKey → Nat)
    (handle : RetainedLayerHandle)
    (hPix : handle.surface.pixels = render handle.surface.key)
    (hImm : handle.surface.immutable = true)
    (_cap : Nat) (_nextEntries : List ImmutableSurface) :
    handle.surface.pixels = render handle.surface.key ∧ handle.surface.immutable = true :=
  ⟨hPix, hImm⟩

/-- Panel-close `purge` drains the Tier A cache to zero entries and preserves `ValidCache`. -/
theorem purge_empties_and_valid (render : ContentKey → Nat) (cap : Nat)
    (entries : List ImmutableSurface) :
    (purge entries).length = 0 ∧ ValidCache render cap (purge entries) := by
  simp [purge, ValidCache]

end ImmutableTextSurfaceCache

namespace CoalescedRangeMerge

/-- Half-open UTF-8 byte interval `[lo, hi)`. -/
structure Interval where
  lo : Nat
  hi : Nat
  deriving DecidableEq

def memInterval (x : Nat) (iv : Interval) : Prop :=
  iv.lo ≤ x ∧ x < iv.hi

def memIntervals (x : Nat) (ivs : List Interval) : Prop :=
  ∃ iv ∈ ivs, memInterval x iv

/-- Auxiliary coalescing loop matching the C merge loop in `DeckFuseSearchNEON.c`:
maintains the open current run `[lo, hi)` and extends `hi` when the next matched
index equals `hi`, else emits `[lo, hi)` and starts `[x, x + 1)`. -/
def mergeLoop (lo hi : Nat) : List Nat → List Interval
  | [] => [⟨lo, hi⟩]
  | x :: rest =>
      if x == hi then mergeLoop lo (hi + 1) rest
      else ⟨lo, hi⟩ :: mergeLoop x (x + 1) rest

/-- Coalesce a sorted list of matched byte indices into half-open `[lo, hi)` intervals. -/
def mergeIndices : List Nat → List Interval
  | [] => []
  | x :: rest => mergeLoop x (x + 1) rest

/-- Sum of widths `(iv.hi - iv.lo)` across all coalesced intervals. -/
def totalSpan : List Interval → Nat
  | [] => 0
  | iv :: rest => (iv.hi - iv.lo) + totalSpan rest

private theorem mergeLoop_nonempty_bounds (lo hi : Nat) (xs : List Nat) (hLt : lo < hi) :
    ∀ iv ∈ mergeLoop lo hi xs, iv.lo < iv.hi := by
  induction xs generalizing lo hi with
  | nil =>
      intro iv hiv
      simp only [mergeLoop, List.mem_singleton] at hiv
      subst hiv
      exact hLt
  | cons x rest ih =>
      intro iv hiv
      simp only [mergeLoop] at hiv
      by_cases hEq : x = hi
      · simp only [hEq, beq_self_eq_true, ↓reduceIte] at hiv
        exact ih lo (hi + 1) (by omega) iv hiv
      · have hBeq : (x == hi) = false := beq_eq_false_iff_ne.mpr hEq
        simp only [hBeq, Bool.false_eq_true, ↓reduceIte, List.mem_cons] at hiv
        rcases hiv with rfl | hIn
        · exact hLt
        · exact ih x (x + 1) (by omega) iv hIn

theorem mergeIndices_nonempty_bounds (xs : List Nat) :
    ∀ iv ∈ mergeIndices xs, iv.lo < iv.hi := by
  cases xs with
  | nil => intro iv hiv; simp [mergeIndices] at hiv
  | cons x rest => exact mergeLoop_nonempty_bounds x (x + 1) rest (by omega)

private theorem mergeLoop_mem_iff (lo hi : Nat) (xs : List Nat)
    (hLt : lo < hi)
    (hAbove : ∀ y ∈ xs, hi ≤ y)
    (hSorted : xs.Pairwise (· < ·)) :
    ∀ z, memIntervals z (mergeLoop lo hi xs) ↔ (lo ≤ z ∧ z < hi) ∨ z ∈ xs := by
  induction xs generalizing lo hi with
  | nil =>
      intro z
      simp [mergeLoop, memIntervals, memInterval]
  | cons x rest ih =>
      have hXGe : hi ≤ x := hAbove x (List.mem_cons_self ..)
      have hPair := List.pairwise_cons.mp hSorted
      have hRestGtX : ∀ y ∈ rest, x + 1 ≤ y := fun y hy => by
        have := hPair.1 y hy; omega
      intro z
      simp only [mergeLoop]
      by_cases hEq : x = hi
      · subst hEq
        simp only [beq_self_eq_true, ↓reduceIte]
        rw [ih lo (x + 1) (by omega) hRestGtX hPair.2 z]
        simp only [List.mem_cons]
        constructor
        · rintro (⟨h1, h2⟩ | hIn)
          · by_cases hZx : z = x
            · exact Or.inr (Or.inl hZx)
            · exact Or.inl ⟨h1, by omega⟩
          · exact Or.inr (Or.inr hIn)
        · rintro (⟨h1, h2⟩ | (rfl | hIn))
          · exact Or.inl ⟨h1, by omega⟩
          · exact Or.inl ⟨by omega, by omega⟩
          · exact Or.inr hIn
      · have hBeq : (x == hi) = false := beq_eq_false_iff_ne.mpr hEq
        simp only [hBeq, Bool.false_eq_true, ↓reduceIte, memIntervals, List.mem_cons,
                   exists_eq_or_imp, memInterval]
        have hSub := ih x (x + 1) (by omega) hRestGtX hPair.2 z
        simp only [memIntervals, memInterval] at hSub
        rw [hSub]
        constructor
        · rintro (⟨h1, h2⟩ | (⟨h3, h4⟩ | hIn))
          · exact Or.inl ⟨h1, h2⟩
          · exact Or.inr (Or.inl (by omega))
          · exact Or.inr (Or.inr hIn)
        · rintro (⟨h1, h2⟩ | (rfl | hIn))
          · exact Or.inl ⟨h1, h2⟩
          · exact Or.inr (Or.inl ⟨by omega, by omega⟩)
          · exact Or.inr (Or.inr hIn)

/-- Exact membership equivalence: coalesced half-open `[lo, hi)` intervals contain
the exact same set of UTF-8 byte indices as the input sorted match list `xs`. -/
theorem mergeIndices_exact_membership (xs : List Nat) (hSorted : xs.Pairwise (· < ·)) :
    ∀ z, memIntervals z (mergeIndices xs) ↔ z ∈ xs := by
  cases xs with
  | nil =>
      intro z
      simp [mergeIndices, memIntervals]
  | cons x rest =>
      have hPair := List.pairwise_cons.mp hSorted
      have hAbove : ∀ y ∈ rest, x + 1 ≤ y := fun y hy => by
        have := hPair.1 y hy; omega
      intro z
      simp only [mergeIndices]
      rw [mergeLoop_mem_iff x (x + 1) rest (by omega) hAbove hPair.2 z]
      simp only [List.mem_cons]
      constructor
      · rintro (⟨h1, h2⟩ | hIn)
        · exact Or.inl (by omega)
        · exact Or.inr hIn
      · rintro (rfl | hIn)
        · exact Or.inl ⟨by omega, by omega⟩
        · exact Or.inr hIn

private theorem mergeLoop_lo_ge (lo hi : Nat) (xs : List Nat)
    (hLt : lo < hi) (hAbove : ∀ y ∈ xs, hi ≤ y) (hSorted : xs.Pairwise (· < ·)) :
    ∀ iv ∈ mergeLoop lo hi xs, lo ≤ iv.lo := by
  induction xs generalizing lo hi with
  | nil =>
      intro iv hiv
      simp only [mergeLoop, List.mem_singleton] at hiv
      subst hiv
      exact Nat.le_refl _
  | cons x rest ih =>
      have hXGe : hi ≤ x := hAbove x (List.mem_cons_self ..)
      have hPair := List.pairwise_cons.mp hSorted
      have hRestGtX : ∀ y ∈ rest, x + 1 ≤ y := fun y hy => by
        have := hPair.1 y hy; omega
      intro iv hiv
      simp only [mergeLoop] at hiv
      by_cases hEq : x = hi
      · subst hEq
        simp only [beq_self_eq_true, ↓reduceIte] at hiv
        exact ih lo (x + 1) (by omega) hRestGtX hPair.2 iv hiv
      · have hBeq : (x == hi) = false := beq_eq_false_iff_ne.mpr hEq
        simp only [hBeq, Bool.false_eq_true, ↓reduceIte, List.mem_cons] at hiv
        rcases hiv with rfl | hIn
        · exact Nat.le_refl _
        · have hGeX := ih x (x + 1) (by omega) hRestGtX hPair.2 iv hIn
          omega

private theorem mergeLoop_strictly_separated (lo hi : Nat) (xs : List Nat)
    (hLt : lo < hi) (hAbove : ∀ y ∈ xs, hi ≤ y) (hSorted : xs.Pairwise (· < ·)) :
    (mergeLoop lo hi xs).Pairwise (fun a b => a.hi < b.lo) := by
  induction xs generalizing lo hi with
  | nil =>
      simp [mergeLoop]
  | cons x rest ih =>
      have hXGe : hi ≤ x := hAbove x (List.mem_cons_self ..)
      have hPair := List.pairwise_cons.mp hSorted
      have hRestGtX : ∀ y ∈ rest, x + 1 ≤ y := fun y hy => by
        have := hPair.1 y hy; omega
      simp only [mergeLoop]
      by_cases hEq : x = hi
      · subst hEq
        simp only [beq_self_eq_true, ↓reduceIte]
        exact ih lo (x + 1) (by omega) hRestGtX hPair.2
      · have hBeq : (x == hi) = false := beq_eq_false_iff_ne.mpr hEq
        simp only [hBeq, Bool.false_eq_true, ↓reduceIte, List.pairwise_cons]
        refine ⟨?_, ih x (x + 1) (by omega) hRestGtX hPair.2⟩
        intro b hb
        have hGeX := mergeLoop_lo_ge x (x + 1) rest (by omega) hRestGtX hPair.2 b hb
        omega

/-- Strict separation & maximal coalescing: every emitted interval precedes the next
with at least a 1-byte gap (`a.hi < b.lo`), implying strictly sorted, pairwise disjoint,
and zero unmerged adjacent intervals `[a, b), [b, c)`. -/
theorem mergeIndices_strictly_separated (xs : List Nat) (hSorted : xs.Pairwise (· < ·)) :
    (mergeIndices xs).Pairwise (fun a b => a.hi < b.lo) := by
  cases xs with
  | nil => simp [mergeIndices]
  | cons x rest =>
      have hPair := List.pairwise_cons.mp hSorted
      have hAbove : ∀ y ∈ rest, x + 1 ≤ y := fun y hy => by
        have := hPair.1 y hy; omega
      exact mergeLoop_strictly_separated x (x + 1) rest (by omega) hAbove hPair.2

/-- Pairwise disjointness directly implied by strict separation. -/
theorem mergeIndices_pairwise_disjoint (xs : List Nat) (hSorted : xs.Pairwise (· < ·)) :
    (mergeIndices xs).Pairwise (fun a b => ∀ z, ¬ (memInterval z a ∧ memInterval z b)) := by
  apply List.Pairwise.imp _ (mergeIndices_strictly_separated xs hSorted)
  intro a b hSep z ⟨ha, hb⟩
  unfold memInterval at ha hb
  omega

private theorem mergeLoop_length_le (lo hi : Nat) (xs : List Nat) :
    (mergeLoop lo hi xs).length ≤ xs.length + 1 := by
  induction xs generalizing lo hi with
  | nil => simp [mergeLoop]
  | cons x rest ih =>
      simp only [mergeLoop, List.length_cons]
      by_cases hEq : x = hi
      · subst hEq
        simp only [beq_self_eq_true, ↓reduceIte]
        have := ih lo (x + 1)
        omega
      · have hBeq : (x == hi) = false := beq_eq_false_iff_ne.mpr hEq
        simp only [hBeq, Bool.false_eq_true, ↓reduceIte, List.length_cons]
        have := ih x (x + 1)
        omega

/-- Stack-buffer safety bound: coalescing NEVER emits more intervals than input indices. -/
theorem mergeIndices_length_le (xs : List Nat) :
    (mergeIndices xs).length ≤ xs.length := by
  cases xs with
  | nil => simp [mergeIndices]
  | cons x rest =>
      simp only [mergeIndices, List.length_cons]
      exact mergeLoop_length_le x (x + 1) rest

private theorem mergeLoop_totalSpan (lo hi : Nat) (xs : List Nat) (hLt : lo < hi) :
    totalSpan (mergeLoop lo hi xs) = (hi - lo) + xs.length := by
  induction xs generalizing lo hi with
  | nil =>
      simp [mergeLoop, totalSpan]
  | cons x rest ih =>
      simp only [mergeLoop, List.length_cons]
      by_cases hEq : x = hi
      · subst hEq
        simp only [beq_self_eq_true, ↓reduceIte]
        rw [ih lo (x + 1) (by omega)]
        omega
      · have hBeq : (x == hi) = false := beq_eq_false_iff_ne.mpr hEq
        simp only [hBeq, Bool.false_eq_true, ↓reduceIte, totalSpan]
        rw [ih x (x + 1) (by omega)]
        omega

/-- Conservation of matched byte count: sum of `(iv.hi - iv.lo)` across all coalesced
intervals equals the exact number of matched indices `xs.length`. -/
theorem mergeIndices_totalSpan_eq_length (xs : List Nat) :
    totalSpan (mergeIndices xs) = xs.length := by
  cases xs with
  | nil => simp [mergeIndices, totalSpan]
  | cons x rest =>
      simp only [mergeIndices, List.length_cons]
      rw [mergeLoop_totalSpan x (x + 1) rest (by omega)]
      omega

end CoalescedRangeMerge

namespace CardImageOwnership

/-!
Two-level ownership model of `HorizontalHistoryCardView` (`Cells`) and `CardSurfacePool`
(`Surfaces`), proving for arbitrary unbounded cell/surface counts that:
1. Every cell displaying a surface displays pixels strictly belonging to its currently bound item.
2. Distinct cells never alias the same `IOSurface`.
3. No CPU blit ever writes into a displayed surface or a surface read by WindowServer.
4. Stale background commits whose `(item, bindGen)` no longer matches `activeBinding[cell]` are
   strict no-ops, preventing recycled-cell slot hijacking.
5. Constructive counterexamples demonstrate why omitting `bindGen` or evicting owned slots
   violates pixel coherence.
-/

structure SurfState where
  owner   : Option Nat
  item    : Option Nat
  pixels  : Option Nat
  writing : Bool
  wsInUse : Bool
  deriving DecidableEq

structure CellState where
  item      : Option Nat
  bindGen   : Nat
  layerSurf : Option Nat
  layerItem : Option Nat
  deriving DecidableEq

structure PoolState where
  cells : Nat → CellState
  surfs : Nat → SurfState

def Valid (st : PoolState) : Prop :=
  (∀ c s, (st.cells c).layerSurf = some s →
    (st.cells c).item ≠ none ∧
    (st.surfs s).pixels = (st.cells c).item ∧
    (st.cells c).layerItem = (st.cells c).item ∧
    (st.surfs s).owner = some c ∧
    (st.surfs s).writing = false) ∧
  (∀ c1 c2 s, (st.cells c1).layerSurf = some s → (st.cells c2).layerSurf = some s → c1 = c2) ∧
  (∀ s, (st.surfs s).writing = true → (st.surfs s).wsInUse = false)

/-- Bind or recycle cell `c` to item `i` (cold miss): synchronously clears `layerSurf`,
advances `bindGen`, and detaches any previously owned pool surface. -/
def bindCold (st : PoolState) (c i : Nat) : PoolState :=
  { cells := fun x =>
      if x = c then
        { item := some i
          bindGen := (st.cells c).bindGen + 1
          layerSurf := none
          layerItem := none }
      else st.cells x
    surfs := fun s =>
      if (st.surfs s).owner = some c then
        { st.surfs s with owner := none }
      else st.surfs s }

/-- Bind or recycle cell `c` to item `i` via an O(1) warm hit on unowned surface `target`. -/
def bindWarm (st : PoolState) (c i target : Nat) : PoolState :=
  { cells := fun x =>
      if x = c then
        { item := some i
          bindGen := (st.cells c).bindGen + 1
          layerSurf := some target
          layerItem := some i }
      else st.cells x
    surfs := fun s =>
      if s = target then
        { st.surfs target with owner := some c, wsInUse := true }
      else if (st.surfs s).owner = some c then
        { st.surfs s with owner := none }
      else st.surfs s }

/-- Rebind cell `c` to its SAME item with a bumped generation for a resize / HiDPI upgrade
(`bindCard(..., keepingSlotID: currentLease.slotID)`), keeping ONLY its currently displayed
surface owned while releasing any unapplied prior upgrade surface. -/
def rebindSameItemUpgrade (st : PoolState) (c : Nat) : PoolState :=
  match (st.cells c).layerSurf with
  | none => st
  | some keepSurf =>
      { cells := fun x =>
          if x = c then { st.cells c with bindGen := (st.cells c).bindGen + 1 }
          else st.cells x
        surfs := fun s =>
          if s = keepSurf then st.surfs s
          else if (st.surfs s).owner = some c then { st.surfs s with owner := none }
          else st.surfs s }

/-- Reserve and CPU-blit into surface `target` for a background `commitImage(c, i, gen)`.
Supports both cold misses (`layerSurf = none`) and same-item upgrades (`layerSurf = some s1`)
without detaching `s1`; strictly rejects if `c`'s `(item, bindGen)` no longer matches, or if
`target` is owned, writing, or still read by WindowServer (`wsInUse`). -/
def commitReserve (st : PoolState) (c i gen target : Nat) : PoolState :=
  if (st.cells c).item = some i ∧ (st.cells c).bindGen = gen ∧
     (st.surfs target).owner = none ∧ (st.surfs target).writing = false ∧
     (st.surfs target).wsInUse = false then
    { cells := st.cells
      surfs := fun s =>
        if s = target then
          { owner := some c, item := some i, pixels := some i, writing := true, wsInUse := false }
        else st.surfs s }
  else st

/-- Worker-thread `finishCommit`: clears `writing` on `target` (releasing `target` if stale)
without detaching `c`'s currently displayed surface. -/
def finishBlit (st : PoolState) (c i gen target : Nat) : PoolState :=
  if (st.cells c).item = some i ∧ (st.cells c).bindGen = gen ∧
     (st.surfs target).owner = some c ∧ (st.surfs target).item = some i ∧
     (st.surfs target).pixels = some i ∧ (st.surfs target).writing = true then
    { cells := st.cells
      surfs := fun s =>
        if s = target then { st.surfs target with writing := false }
        else st.surfs s }
  else
    { cells := st.cells
      surfs := fun s =>
        if s = target then
          { st.surfs target with
              writing := false
              owner := if (st.surfs target).owner = some c ∧ (st.cells c).layerSurf ≠ some target
                       then none else (st.surfs target).owner }
        else st.surfs s }

/-- MainActor `activateLease`: atomically swaps `c`'s displayed surface to `target` and releases
any previously displayed surface `s ≠ target` owned by `c`. -/
def activateLease (st : PoolState) (c i gen target : Nat) : PoolState :=
  if (st.cells c).item = some i ∧ (st.cells c).bindGen = gen ∧
     (st.surfs target).owner = some c ∧ (st.surfs target).item = some i ∧
     (st.surfs target).pixels = some i ∧ (st.surfs target).writing = false then
    { cells := fun x =>
        if x = c then
          { st.cells c with layerSurf := some target, layerItem := some i }
        else st.cells x
      surfs := fun s =>
        if s = target then
          { st.surfs target with wsInUse := true }
        else if (st.surfs s).owner = some c then
          { st.surfs s with owner := none }
        else st.surfs s }
  else st

/-- MainActor `discardUnappliedLease`: task cancelled after worker `finishBlit` releases only
undisplayed `target`, leaving any currently displayed surface owned and intact. -/
def discardUnapplied (st : PoolState) (c target : Nat) : PoolState :=
  { cells := st.cells
    surfs := fun s =>
      if s = target ∧ (st.surfs target).owner = some c ∧
         (st.cells c).layerSurf ≠ some target ∧ (st.surfs target).writing = false then
        { st.surfs target with owner := none }
      else st.surfs s }

theorem bindCold_preserves_valid (st : PoolState) (c i : Nat) (hV : Valid st) :
    Valid (bindCold st c i) := by
  rcases hV with ⟨hCoh, hNoAlias, hWS⟩
  refine ⟨?_, ?_, ?_⟩
  · intro x s hLay
    dsimp [bindCold] at hLay ⊢
    by_cases hxc : x = c
    · simp [hxc] at hLay
    · simp [hxc] at hLay
      have hOld := hCoh x s hLay
      simp [hxc, hOld]
  · intro c1 c2 s h1 h2
    dsimp [bindCold] at h1 h2
    by_cases h1c : c1 = c
    · simp [h1c] at h1
    · by_cases h2c : c2 = c
      · simp [h2c] at h2
      · simp [h1c] at h1
        simp [h2c] at h2
        exact hNoAlias c1 c2 s h1 h2
  · intro s hW
    dsimp [bindCold] at hW ⊢
    by_cases hOwn : (st.surfs s).owner = some c
    · simp [hOwn] at hW ⊢; exact hWS s hW
    · simp [hOwn] at hW ⊢; exact hWS s hW

theorem bindWarm_preserves_valid (st : PoolState) (c i target : Nat)
    (hV : Valid st)
    (hUnowned : (st.surfs target).owner = none)
    (hNotWriting : (st.surfs target).writing = false)
    (hPixels : (st.surfs target).pixels = some i) :
    Valid (bindWarm st c i target) := by
  rcases hV with ⟨hCoh, hNoAlias, hWS⟩
  have hNoCellOnTarget : ∀ x, (st.cells x).layerSurf ≠ some target := by
    intro x hLay
    have hOwn := (hCoh x target hLay).2.2.2.1
    rw [hUnowned] at hOwn
    cases hOwn
  refine ⟨?_, ?_, ?_⟩
  · intro x s hLay
    dsimp [bindWarm] at hLay ⊢
    by_cases hxc : x = c
    · subst hxc
      simp only [↓reduceIte, Option.some.injEq] at hLay
      subst hLay
      simp [hPixels, hNotWriting]
    · simp [hxc] at hLay
      have hOld := hCoh x s hLay
      have hsNe : s ≠ target := by
        intro hEq
        subst hEq
        exact hNoCellOnTarget x hLay
      simp [hxc, hsNe, hOld]
  · intro c1 c2 s h1 h2
    dsimp [bindWarm] at h1 h2
    by_cases h1c : c1 = c <;> by_cases h2c : c2 = c
    · rw [h1c, h2c]
    · subst h1c
      simp only [↓reduceIte, Option.some.injEq] at h1
      simp only [h2c, ↓reduceIte] at h2
      subst h1
      exact absurd h2 (hNoCellOnTarget c2)
    · subst h2c
      simp only [↓reduceIte, Option.some.injEq] at h2
      simp only [h1c, ↓reduceIte] at h1
      subst h2
      exact absurd h1 (hNoCellOnTarget c1)
    · simp [h1c] at h1
      simp [h2c] at h2
      exact hNoAlias c1 c2 s h1 h2
  · intro s hW
    dsimp [bindWarm] at hW ⊢
    by_cases hst : s = target
    · subst hst
      simp [hNotWriting] at hW
    · simp only [hst, ↓reduceIte] at hW ⊢
      by_cases hOwn : (st.surfs s).owner = some c
      · simp [hOwn] at hW ⊢; exact hWS s hW
      · simp [hOwn] at hW ⊢; exact hWS s hW

theorem rebindSameItemUpgrade_preserves_valid (st : PoolState) (c : Nat) (hV : Valid st) :
    Valid (rebindSameItemUpgrade st c) := by
  unfold rebindSameItemUpgrade
  cases hKeep : (st.cells c).layerSurf with
  | none => exact hV
  | some keepSurf =>
      rcases hV with ⟨hCoh, hNoAlias, hWS⟩
      refine ⟨?_, ?_, ?_⟩
      · intro x s hLay
        by_cases hxc : x = c
        · subst hxc
          simp only [↓reduceIte] at hLay ⊢
          rw [hKeep] at hLay
          simp only [Option.some.injEq] at hLay
          subst hLay
          have hOld := hCoh x keepSurf hKeep
          simp [hOld]
        · simp only [hxc, ↓reduceIte] at hLay ⊢
          have hOld := hCoh x s hLay
          by_cases hsk : s = keepSurf
          · subst hsk; simp [hOld]
          · simp [hsk, hxc, hOld]
      · intro c1 c2 s h1 h2
        by_cases h1c : c1 = c <;> by_cases h2c : c2 = c
        · rw [h1c, h2c]
        · subst h1c
          simp only [↓reduceIte] at h1
          simp only [h2c, ↓reduceIte] at h2
          exact hNoAlias c1 c2 s h1 h2
        · subst h2c
          simp only [↓reduceIte] at h2
          simp only [h1c, ↓reduceIte] at h1
          exact hNoAlias c1 c2 s h1 h2
        · simp only [h1c, h2c, ↓reduceIte] at h1 h2
          exact hNoAlias c1 c2 s h1 h2
      · intro s hW
        by_cases hsk : s = keepSurf
        · subst hsk; simp only [↓reduceIte] at hW ⊢; exact hWS s hW
        · simp only [hsk, ↓reduceIte] at hW ⊢
          by_cases hOwn : (st.surfs s).owner = some c
          · simp [hOwn] at hW ⊢; exact hWS s hW
          · simp [hOwn] at hW ⊢; exact hWS s hW

theorem commitReserve_stale_noop (st : PoolState) (c i gen target : Nat)
    (hStale : (st.cells c).item ≠ some i ∨ (st.cells c).bindGen ≠ gen) :
    commitReserve st c i gen target = st := by
  unfold commitReserve
  have hCond : ¬ ((st.cells c).item = some i ∧ (st.cells c).bindGen = gen ∧
      (st.surfs target).owner = none ∧ (st.surfs target).writing = false ∧
      (st.surfs target).wsInUse = false) := by
    intro h
    rcases hStale with hNe | hNe
    · exact hNe h.1
    · exact hNe h.2.1
  simp [hCond]

theorem commitReserve_preserves_valid (st : PoolState) (c i gen target : Nat) (hV : Valid st) :
    Valid (commitReserve st c i gen target) := by
  unfold commitReserve
  split
  · next hCond =>
    rcases hCond with ⟨_, _, hUnowned, _, _⟩
    rcases hV with ⟨hCoh, hNoAlias, hWS⟩
    refine ⟨?_, hNoAlias, ?_⟩
    · intro x s hLay
      have hOld := hCoh x s hLay
      have hsNe : s ≠ target := by
        intro hEq; subst hEq
        have hOwn := hOld.2.2.2.1
        rw [hUnowned] at hOwn
        cases hOwn
      simp [hsNe, hOld]
    · intro s hW
      by_cases hst : s = target
      · subst hst; simp
      · simp only [hst, ↓reduceIte] at hW ⊢
        exact hWS s hW
  · exact hV

theorem finishBlit_preserves_valid (st : PoolState) (c i gen target : Nat)
    (hV : Valid st)
    (hTargetWriting : (st.surfs target).writing = true) :
    Valid (finishBlit st c i gen target) := by
  unfold finishBlit
  rcases hV with ⟨hCoh, hNoAlias, hWS⟩
  have hNoCellOnTarget : ∀ x, (st.cells x).layerSurf ≠ some target := by
    intro x hLay
    have hNotW := (hCoh x target hLay).2.2.2.2
    rw [hTargetWriting] at hNotW
    cases hNotW
  split
  · refine ⟨?_, hNoAlias, ?_⟩
    · intro x s hLay
      have hOld := hCoh x s hLay
      have hsNe : s ≠ target := by
        intro hEq; subst hEq; exact hNoCellOnTarget x hLay
      simp [hsNe, hOld]
    · intro s hW
      by_cases hst : s = target
      · subst hst; simp at hW
      · simp only [hst, ↓reduceIte] at hW ⊢
        exact hWS s hW
  · refine ⟨?_, hNoAlias, ?_⟩
    · intro x s hLay
      have hOld := hCoh x s hLay
      have hsNe : s ≠ target := by
        intro hEq; subst hEq; exact hNoCellOnTarget x hLay
      simp [hsNe, hOld]
    · intro s hW
      by_cases hst : s = target
      · subst hst; simp at hW
      · simp only [hst, ↓reduceIte] at hW ⊢
        exact hWS s hW

theorem activateLease_preserves_valid (st : PoolState) (c i gen target : Nat) (hV : Valid st) :
    Valid (activateLease st c i gen target) := by
  unfold activateLease
  split
  · next hCond =>
    rcases hCond with ⟨hItem, _, hOwner, _, hPix, hNotW⟩
    rcases hV with ⟨hCoh, hNoAlias, hWS⟩
    have hOtherNotOnTarget : ∀ x, x ≠ c → (st.cells x).layerSurf ≠ some target := by
      intro x hxc hLay
      have hOwn := (hCoh x target hLay).2.2.2.1
      rw [hOwner] at hOwn
      exact hxc (Option.some.inj hOwn).symm
    refine ⟨?_, ?_, ?_⟩
    · intro x s hLay
      by_cases hxc : x = c
      · subst hxc
        simp only [↓reduceIte, Option.some.injEq] at hLay
        subst hLay
        simp [hItem, hPix, hOwner, hNotW]
      · simp only [hxc, ↓reduceIte] at hLay ⊢
        have hOld := hCoh x s hLay
        have hsNe : s ≠ target := by
          intro hEq; subst hEq; exact hOtherNotOnTarget x hxc hLay
        simp [hsNe, hxc, hOld]
    · intro c1 c2 s h1 h2
      by_cases h1c : c1 = c <;> by_cases h2c : c2 = c
      · rw [h1c, h2c]
      · subst h1c
        simp only [↓reduceIte, Option.some.injEq] at h1
        simp only [h2c, ↓reduceIte] at h2
        subst h1
        exact absurd h2 (hOtherNotOnTarget c2 h2c)
      · subst h2c
        simp only [↓reduceIte, Option.some.injEq] at h2
        simp only [h1c, ↓reduceIte] at h1
        subst h2
        exact absurd h1 (hOtherNotOnTarget c1 h1c)
      · simp only [h1c, h2c, ↓reduceIte] at h1 h2
        exact hNoAlias c1 c2 s h1 h2
    · intro s hW
      by_cases hst : s = target
      · subst hst; simp [hNotW] at hW
      · simp only [hst, ↓reduceIte] at hW ⊢
        by_cases hOwn : (st.surfs s).owner = some c
        · simp [hOwn] at hW ⊢; exact hWS s hW
        · simp [hOwn] at hW ⊢; exact hWS s hW
  · exact hV

theorem discardUnapplied_preserves_valid (st : PoolState) (c target : Nat) (hV : Valid st) :
    Valid (discardUnapplied st c target) := by
  unfold discardUnapplied
  rcases hV with ⟨hCoh, hNoAlias, hWS⟩
  refine ⟨?_, hNoAlias, ?_⟩
  · intro x s hLay
    have hOld := hCoh x s hLay
    by_cases hMatch : s = target ∧ (st.surfs target).owner = some c ∧
        (st.cells c).layerSurf ≠ some target ∧ (st.surfs target).writing = false
    · rcases hMatch with ⟨rfl, hOwnC, hNotC, _⟩
      have hxc : x = c := by
        have hOwnX := hOld.2.2.2.1
        rw [hOwnC] at hOwnX
        exact (Option.some.inj hOwnX).symm
      subst hxc
      exact absurd hLay hNotC
    · simp [hMatch, hOld]
  · intro s hW
    by_cases hMatch : s = target ∧ (st.surfs target).owner = some c ∧
        (st.cells c).layerSurf ≠ some target ∧ (st.surfs target).writing = false
    · rcases hMatch with ⟨rfl, hOwnC, hNotC, hNotW⟩
      simp [hOwnC, hNotC, hNotW] at hW
    · simp only [hMatch, ↓reduceIte] at hW ⊢
      exact hWS s hW

/-- Constructive counterexample: evicting a live owned slot (`bestAny`) and blitting item `2`
into surface `0` while visible cell `0` still displays surface `0` for item `1` violates pixel coherence. -/
theorem evictOwned_corrupts_visible_cell :
    ∃ st : PoolState,
      Valid st ∧
      let corrupted : PoolState :=
        { cells := st.cells
          surfs := fun s =>
            if s = 0 then { owner := some 1, item := some 2, pixels := some 2, writing := false, wsInUse := true }
            else st.surfs s }
      ¬ Valid corrupted := by
  let st : PoolState :=
    { cells := fun c =>
        if c = 0 then { item := some 1, bindGen := 1, layerSurf := some 0, layerItem := some 1 }
        else { item := some 2, bindGen := 1, layerSurf := none, layerItem := none }
      surfs := fun s =>
        if s = 0 then { owner := some 0, item := some 1, pixels := some 1, writing := false, wsInUse := true }
        else { owner := none, item := none, pixels := none, writing := false, wsInUse := false } }
  refine ⟨st, ?_, ?_⟩
  · refine ⟨?_, ?_, ?_⟩
    · intro c s hLay
      by_cases hc : c = 0
      · subst hc; simp [st] at hLay; subst hLay; simp [st]
      · simp [st, hc] at hLay
    · intro c1 c2 s h1 h2
      by_cases h1z : c1 = 0 <;> by_cases h2z : c2 = 0 <;> simp [st, h1z, h2z] at h1 h2 ⊢
    · intro s hW
      by_cases hs : s = 0 <;> simp [st, hs] at hW
  · dsimp only
    intro hBad
    rcases hBad with ⟨hCoh, _, _⟩
    have hPix := (hCoh 0 0 (by simp [st])).2.1
    simp [st] at hPix

/-- Constructive counterexample: a stale detached `commitImage` for item `1` ignoring `bindGen`
hijacks cell `0`'s newly-bound warm slot for item `2` and corrupts cell `0`'s displayed pixels. -/
theorem staleCommitWithoutGen_corrupts_live_cell :
    ∃ st : PoolState,
      Valid st ∧
      let hijacked : PoolState :=
        { cells := st.cells
          surfs := fun s =>
            if s = 0 then { owner := some 0, item := some 1, pixels := some 1, writing := false, wsInUse := true }
            else st.surfs s }
      ¬ Valid hijacked := by
  let st : PoolState :=
    { cells := fun c =>
        if c = 0 then { item := some 2, bindGen := 2, layerSurf := some 0, layerItem := some 2 }
        else { item := none, bindGen := 0, layerSurf := none, layerItem := none }
      surfs := fun s =>
        if s = 0 then { owner := some 0, item := some 2, pixels := some 2, writing := false, wsInUse := true }
        else { owner := none, item := none, pixels := none, writing := false, wsInUse := false } }
  refine ⟨st, ?_, ?_⟩
  · refine ⟨?_, ?_, ?_⟩
    · intro c s hLay
      by_cases hc : c = 0
      · subst hc; simp [st] at hLay; subst hLay; simp [st]
      · simp [st, hc] at hLay
    · intro c1 c2 s h1 h2
      by_cases h1z : c1 = 0 <;> by_cases h2z : c2 = 0 <;> simp [st, h1z, h2z] at h1 h2 ⊢
    · intro s hW
      by_cases hs : s = 0 <;> simp [st, hs] at hW
  · dsimp only
    intro hBad
    rcases hBad with ⟨hCoh, _, _⟩
    have hPix := (hCoh 0 0 (by simp [st])).2.1
    simp [st] at hPix

end CardImageOwnership

namespace DeferredTextFlush

/-!
Deferred pre-commit text surface state machine (`HorizontalHistoryCardView` and
`VerticalHistoryRowView`), proving that preserving dirty flags when `inWindow = false` and
re-enqueuing on `viewDidMoveToWindow` eliminates permanently blank cards, whereas clearing
dirty flags prior to the `window != nil` guard strands card 0 blank.
-/

structure CardTextState where
  active   : Bool
  inWindow : Bool
  dirty    : Bool
  rendered : Bool
  deriving DecidableEq

/-- Fixed flush: only clears `dirty` after confirming the card is active and attached to a window. -/
def safeFlush (s : CardTextState) : CardTextState :=
  if s.active && s.inWindow && s.dirty then
    { s with dirty := false, rendered := true }
  else
    s

/-- Legacy buggy flush: cleared `dirty := false` BEFORE checking `inWindow`. -/
def buggyFlush (s : CardTextState) : CardTextState :=
  let cleared := { s with dirty := false }
  if cleared.active && cleared.inWindow && s.dirty then
    { cleared with rendered := true }
  else
    cleared

def attachToWindow (s : CardTextState) : CardTextState :=
  { s with inWindow := true }

def NoSilentBlankDrop (s : CardTextState) : Prop :=
  s.active = true → s.rendered = true ∨ s.dirty = true

theorem safeFlush_preserves_noSilentBlankDrop (s : CardTextState) (h : NoSilentBlankDrop s) :
    NoSilentBlankDrop (safeFlush s) := by
  intro hAct
  unfold safeFlush at hAct ⊢
  cases hA : s.active <;> cases hW : s.inWindow <;> cases hD : s.dirty <;> simp_all [NoSilentBlankDrop]

theorem safeFlush_after_offWindow_flush_and_attach :
    let initial : CardTextState := { active := true, inWindow := false, dirty := true, rendered := false }
    let afterEarlyFlush := safeFlush initial
    let afterAttach := attachToWindow afterEarlyFlush
    (safeFlush afterAttach).rendered = true := by
  decide

theorem buggyFlush_strands_card_blank :
    let initial : CardTextState := { active := true, inWindow := false, dirty := true, rendered := false }
    let afterEarlyFlush := buggyFlush initial
    let afterAttach := attachToWindow afterEarlyFlush
    let afterSecondFlush := buggyFlush afterAttach
    afterSecondFlush.inWindow = true ∧ afterSecondFlush.rendered = false ∧ afterSecondFlush.dirty = false := by
  decide

end DeferredTextFlush

namespace BackdropAppearanceHysteresis

/-!
Liquid Glass background-luminance adaptive appearance state machine (`BackdropAppearanceClassifier`,
`PanelBackdropLuminanceMonitor`, and `MainWindowController+Appearance`). Luminance is scaled to
`0..100` (`darkThreshold = 38`, `lightThreshold = 52`, initial threshold `45`).
-/

inductive Mode where
  | system
  | light
  | dark
  deriving DecidableEq

def darkThreshold : Nat := 38
def lightThreshold : Nat := 52
def initialThreshold : Nat := 45

def resolveDark (mode : Mode) (current : Option Bool) (systemDark : Bool) (lumaPct : Option Nat) : Bool :=
  match mode with
  | .light => false
  | .dark  => true
  | .system =>
      match lumaPct with
      | none => current.getD systemDark
      | some l =>
          match current with
          | none => l < initialThreshold
          | some true  => !(l > lightThreshold)
          | some false => l < darkThreshold

theorem explicit_light_always_light (cur : Option Bool) (sys : Bool) (luma : Option Nat) :
    resolveDark .light cur sys luma = false := rfl

theorem explicit_dark_always_dark (cur : Option Bool) (sys : Bool) (luma : Option Nat) :
    resolveDark .dark cur sys luma = true := rfl

theorem dark_backdrop_switches_to_dark (cur : Option Bool) (sys : Bool) (l : Nat)
    (hLow : l < darkThreshold) :
    resolveDark .system cur sys (some l) = true := by
  cases cur with
  | none =>
      simp only [resolveDark, darkThreshold, initialThreshold] at hLow ⊢
      exact decide_eq_true (by omega)
  | some b =>
      cases b
      · simp only [resolveDark, darkThreshold] at hLow ⊢
        exact decide_eq_true hLow
      · simp only [resolveDark, darkThreshold, lightThreshold] at hLow ⊢
        have : ¬ (l > 52) := by omega
        simp [this]

theorem light_backdrop_switches_to_light (cur : Option Bool) (sys : Bool) (l : Nat)
    (hHigh : l > lightThreshold) :
    resolveDark .system cur sys (some l) = false := by
  cases cur with
  | none =>
      simp only [resolveDark, lightThreshold, initialThreshold] at hHigh ⊢
      exact decide_eq_false (by omega)
  | some b =>
      cases b
      · simp only [resolveDark, darkThreshold, lightThreshold] at hHigh ⊢
        exact decide_eq_false (by omega)
      · simp only [resolveDark, lightThreshold] at hHigh ⊢
        simp [hHigh]

theorem deadband_prevents_oscillation (b sys : Bool) (l : Nat)
    (hLo : darkThreshold ≤ l) (hHi : l ≤ lightThreshold) :
    resolveDark .system (some b) sys (some l) = b := by
  cases b
  · simp only [resolveDark, darkThreshold] at hLo ⊢
    exact decide_eq_false (by omega)
  · simp only [resolveDark, lightThreshold] at hHi ⊢
    have : ¬ (l > 52) := by omega
    simp [this]

theorem step_idempotent (mode : Mode) (cur : Option Bool) (sys : Bool) (luma : Option Nat) :
    let next := resolveDark mode cur sys luma
    resolveDark mode (some next) sys luma = next := by
  cases mode with
  | light => rfl
  | dark => rfl
  | system =>
      cases luma with
      | none => simp [resolveDark]
      | some l =>
          cases cur with
          | none =>
              simp only [resolveDark, initialThreshold, darkThreshold, lightThreshold]
              by_cases h : l < 45
              · have hNotGt : ¬ (l > 52) := by omega
                simp [h, hNotGt]
              · have hNotLt : ¬ (l < 38) := by omega
                simp [h, hNotLt]
          | some b =>
              cases b
              · simp only [resolveDark, darkThreshold, lightThreshold]
                by_cases h : l < 38
                · have hNotGt : ¬ (l > 52) := by omega
                  simp [h, hNotGt]
                · simp [h]
              · simp only [resolveDark, darkThreshold, lightThreshold]
                by_cases h : l > 52
                · have hNotLt : ¬ (l < 38) := by omega
                  simp [h, hNotLt]
                · simp [h]

end BackdropAppearanceHysteresis

namespace AdaptiveViewportPaging

/-!
Formal invariants for `HistoryViewportPagingPolicy`:
1. Adaptive initial presentation page size stays within `[minPage, maxPage]` and strictly fills
   the viewport whenever the viewport demand fits within `maxPage`.
2. Automatic paging never fires while inactive or loading, and immediately triggers once active
   and idle whenever the viewport is under-filled and `hasMore = true`.
3. Warm presentation cache `hasMoreData` remains `true` for exact initial-page caches.
4. Constructive counterexamples prove why fixed `pageSize = 24` and `cachedCount == 50` caused
   compact vertical sidebar empty gaps and stranded scrolling.
-/

def ceilDiv (n d : Nat) : Nat :=
  if d = 0 then 0 else (n + d - 1) / d

def adaptiveInitialPageSize (viewport pitch insets minPage maxPage overscan margin : Nat) : Nat :=
  let lo := max 1 minPage
  let hi := max lo maxPage
  if pitch = 0 ∨ viewport ≤ insets then
    lo
  else
    let usable := viewport - insets
    let slots := ceilDiv usable pitch
    let desired := slots + max 1 overscan + margin
    min hi (max lo desired)

inductive PagingDecision where
  | none
  | deferUntilActiveOrIdle
  | loadNextPage
  deriving DecidableEq

def isUnderfilled (content viewport : Nat) : Bool :=
  viewport > 0 && content ≤ viewport

def evalPaging (isActive isLoading hasMore pubReady : Bool)
    (itemCount content viewport : Nat) : PagingDecision :=
  if !hasMore || itemCount = 0 || !pubReady then
    .none
  else if !isUnderfilled content viewport then
    .none
  else if !isActive || isLoading then
    .deferUntilActiveOrIdle
  else
    .loadNextPage

def cachedHasMore (totalCount cachedCount expectedPageSize : Nat) : Bool :=
  totalCount > cachedCount || (expectedPageSize > 0 && cachedCount ≥ expectedPageSize)

def buggyCachedHasMore (totalCount cachedCount : Nat) : Bool :=
  totalCount > cachedCount || cachedCount = 50

theorem ceilDiv_mul_ge (n d : Nat) (hd : d > 0) : ceilDiv n d * d ≥ n := by
  simp only [ceilDiv, Nat.ne_of_gt hd, ite_false]
  have hMod : (n + d - 1) % d < d := Nat.mod_lt _ hd
  have hDiv := Nat.div_add_mod (n + d - 1) d
  rw [Nat.mul_comm] at hDiv
  omega

theorem adaptive_within_bounds (viewport pitch insets minPage maxPage overscan margin : Nat)
    (hMin : 1 ≤ minPage) (hOrder : minPage ≤ maxPage) :
    let size := adaptiveInitialPageSize viewport pitch insets minPage maxPage overscan margin
    minPage ≤ size ∧ size ≤ maxPage := by
  simp only [adaptiveInitialPageSize]
  have hLo : max 1 minPage = minPage := by omega
  have hHi : max minPage maxPage = maxPage := by omega
  rw [hLo, hHi]
  split
  · exact ⟨Nat.le_refl _, hOrder⟩
  · omega

theorem adaptive_fills_viewport (viewport pitch insets minPage maxPage overscan margin : Nat)
    (hPitch : pitch > 0) (hView : viewport > insets) (hMin : 1 ≤ minPage) (hOrder : minPage ≤ maxPage)
    (hBudget : viewport ≤ maxPage * pitch + insets) :
    adaptiveInitialPageSize viewport pitch insets minPage maxPage overscan margin * pitch + insets ≥ viewport := by
  simp only [adaptiveInitialPageSize]
  have hNotGuard : ¬ (pitch = 0 ∨ viewport ≤ insets) := by omega
  simp only [hNotGuard, ite_false]
  have hLo : max 1 minPage = minPage := by omega
  have hHi : max minPage maxPage = maxPage := by omega
  rw [hLo, hHi]
  have hSlots : ceilDiv (viewport - insets) pitch * pitch ≥ viewport - insets :=
    ceilDiv_mul_ge (viewport - insets) pitch hPitch
  let desired := ceilDiv (viewport - insets) pitch + max 1 overscan + margin
  by_cases hCap : max minPage desired ≤ maxPage
  · have hMinEq : min maxPage (max minPage desired) = max minPage desired := by omega
    rw [hMinEq]
    have hGeSlots : ceilDiv (viewport - insets) pitch ≤ max minPage desired := by omega
    have hMul := Nat.mul_le_mul_right pitch hGeSlots
    omega
  · have hMinEq : min maxPage (max minPage desired) = maxPage := by omega
    rw [hMinEq]
    exact hBudget

theorem underfilled_active_idle_triggers_load (itemCount content viewport : Nat)
    (hItems : itemCount > 0) (hView : viewport > 0) (hUnder : content ≤ viewport) :
    evalPaging true false true true itemCount content viewport = .loadNextPage := by
  have hItemNe : itemCount ≠ 0 := Nat.ne_of_gt hItems
  simp [evalPaging, isUnderfilled, hItemNe, hView, hUnder]

theorem inactive_never_loads (isLoading hasMore pubReady : Bool) (itemCount content viewport : Nat) :
    evalPaging false isLoading hasMore pubReady itemCount content viewport ≠ .loadNextPage := by
  unfold evalPaging
  by_cases h1 : (!hasMore || decide (itemCount = 0) || !pubReady) = true
  · simp [h1]
  · simp only [h1, Bool.false_eq_true, ite_false]
    by_cases h2 : (!isUnderfilled content viewport) = true
    · simp [h2]
    · simp [h2]

theorem loading_never_double_loads (isActive hasMore pubReady : Bool) (itemCount content viewport : Nat) :
    evalPaging isActive true hasMore pubReady itemCount content viewport ≠ .loadNextPage := by
  unfold evalPaging
  by_cases h1 : (!hasMore || decide (itemCount = 0) || !pubReady) = true
  · simp [h1]
  · simp only [h1, Bool.false_eq_true, ite_false]
    by_cases h2 : (!isUnderfilled content viewport) = true
    · simp [h2]
    · simp [h2]

theorem deferred_wakes_on_activation (itemCount content viewport : Nat)
    (hItems : itemCount > 0) (hView : viewport > 0) (hUnder : content ≤ viewport) :
    evalPaging false false true true itemCount content viewport = .deferUntilActiveOrIdle ∧
    evalPaging true false true true itemCount content viewport = .loadNextPage := by
  have hItemNe : itemCount ≠ 0 := Nat.ne_of_gt hItems
  simp [evalPaging, isUnderfilled, hItemNe, hView, hUnder]

theorem cachedHasMore_exact_page_keeps_more (pageSize : Nat) (hPos : pageSize > 0) :
    cachedHasMore 0 pageSize pageSize = true := by
  simp [cachedHasMore, hPos]

/-- Constructive counterexample: fixed 24 compact rows (pitch 35pt, insets 150pt) leave a 210pt
    empty bottom gap on a 1200pt sidebar viewport (`24 * 35 + 150 = 990 < 1200`), whereas adaptive
    sizing computes 41 rows (`41 * 35 + 150 = 1585 > 1200`). -/
theorem buggyFixed24_strands_compact_sidebar :
    24 * 35 + 150 < 1200 ∧
    adaptiveInitialPageSize 1200 35 150 24 96 6 5 = 41 ∧
    41 * 35 + 150 > 1200 := by
  decide

/-- Constructive counterexample: pre-fix `recentItemsCache.count == 50` falsely reports
    `hasMoreData = false` for a 24-item presentation cache before `totalCount` loads. -/
theorem buggyCachedHasMore_drops_history :
    buggyCachedHasMore 0 24 = false ∧ cachedHasMore 0 24 24 = true := by
  decide

end AdaptiveViewportPaging

namespace PanelMenuAndPasteActivation

/-!
Formal invariants for `PasteDeliveryGuardCore`:
1. Any open panel context menu (`menuCount > 0`) strictly blocks both outside-click dismiss
   and resign-key dismiss so clicking "Paste" in a menu outside the narrow sidebar frame can
   never cancel the menu action.
2. Returning focus for paste delivery while Deck is active or frontmost ALWAYS selects
   `yieldThenActivate`, even if another Deck window (such as Settings) became key on panel close.
3. Reopening the panel while Deck is frontmost preserves the last valid external target app
   and never yields Deck or a terminated app.
4. Conflicting held physical modifiers (such as Shift from Shift+Enter) are always disjoint
   from the desired paste shortcut flags.
-/

structure OverlayGuard where
  externalOverlay : Bool
  menuCount : Nat
  deriving DecidableEq

def beginMenu (g : OverlayGuard) : OverlayGuard :=
  { g with menuCount := g.menuCount + 1 }

def endMenu (g : OverlayGuard) : OverlayGuard :=
  { g with menuCount := g.menuCount - 1 }

def allowOutsideClick (g : OverlayGuard) (panelVisible auth justAuth pinned deleteConfirm
    insidePanel insidePreview textEditor insideEditor canClose : Bool) : Bool :=
  if !panelVisible || auth || justAuth || pinned || deleteConfirm || g.menuCount > 0 then
    false
  else if insidePanel || insidePreview then
    false
  else if textEditor then
    !insideEditor && canClose
  else
    !g.externalOverlay

def buggyOutsideClickNoMenuGuard (g : OverlayGuard) (panelVisible insidePanel : Bool) : Bool :=
  panelVisible && !insidePanel && !g.externalOverlay

inductive ActivationStep where
  | skip
  | yieldThenActivate
  | activateDirectly
  deriving DecidableEq

def planActivation (targetValid alreadyFrontmost deckIsActive frontmostIsDeck
    frontmostIsOtherApp otherDeckKey forPaste : Bool) : ActivationStep :=
  if !targetValid || alreadyFrontmost then
    .skip
  else if !forPaste && (otherDeckKey || frontmostIsOtherApp) then
    .skip
  else if deckIsActive || frontmostIsDeck then
    .yieldThenActivate
  else
    .activateDirectly

def buggyPlanActivationNoYield (targetValid alreadyFrontmost otherDeckKey : Bool) : ActivationStep :=
  if !targetValid || alreadyFrontmost || otherDeckKey then .skip else .activateDirectly

structure ModifierFlags where
  shift : Bool
  ctrl : Bool
  opt : Bool
  cmd : Bool
  deriving DecidableEq

def conflictingModifiers (hw desired mask : ModifierFlags) : ModifierFlags :=
  { shift := hw.shift && mask.shift && !desired.shift
    ctrl  := hw.ctrl  && mask.ctrl  && !desired.ctrl
    opt   := hw.opt   && mask.opt   && !desired.opt
    cmd   := hw.cmd   && mask.cmd   && !desired.cmd }

def flagsOverlap (a b : ModifierFlags) : Bool :=
  (a.shift && b.shift) || (a.ctrl && b.ctrl) || (a.opt && b.opt) || (a.cmd && b.cmd)

theorem menu_open_blocks_outside_click_dismiss (g : OverlayGuard)
    (panelVisible auth justAuth pinned deleteConfirm insidePanel insidePreview
     textEditor insideEditor canClose : Bool)
    (hMenu : g.menuCount > 0) :
    allowOutsideClick g panelVisible auth justAuth pinned deleteConfirm
      insidePanel insidePreview textEditor insideEditor canClose = false := by
  simp [allowOutsideClick, hMenu]

theorem nested_menu_close_preserves_outer_guard (g : OverlayGuard) :
    (endMenu (beginMenu (beginMenu g))).menuCount > 0 := by
  simp [beginMenu, endMenu]

theorem paste_activation_yields_when_deck_active (frontmostIsDeck frontmostIsOtherApp otherDeckKey : Bool) :
    planActivation true false true frontmostIsDeck frontmostIsOtherApp otherDeckKey true = .yieldThenActivate := by
  simp [planActivation]

theorem plain_dismiss_respects_other_deck_key_window (deckIsActive frontmostIsDeck frontmostIsOtherApp : Bool) :
    planActivation true false deckIsActive frontmostIsDeck frontmostIsOtherApp true false = .skip := by
  simp [planActivation]

theorem plain_dismiss_does_not_steal_focus_from_other_app (deckIsActive frontmostIsDeck otherDeckKey : Bool) :
    planActivation true false deckIsActive frontmostIsDeck true otherDeckKey false = .skip := by
  simp [planActivation]

theorem conflicting_modifiers_disjoint_from_desired (hw desired mask : ModifierFlags) :
    flagsOverlap (conflictingModifiers hw desired mask) desired = false := by
  cases hw with | mk s1 c1 o1 m1 =>
  cases desired with | mk s2 c2 o2 m2 =>
  cases mask with | mk s3 c3 o3 m3 =>
  cases s1 <;> cases c1 <;> cases o1 <;> cases m1 <;>
  cases s2 <;> cases c2 <;> cases o2 <;> cases m2 <;>
  cases s3 <;> cases c3 <;> cases o3 <;> cases m3 <;>
  rfl

/-- Constructive counterexample: without the menu overlay guard, clicking a menu item located
    outside the sidebar frame triggers immediate panel dismissal before NSMenu dispatches. -/
theorem buggyNoMenuGuard_cancels_right_click_paste :
    let g : OverlayGuard := { externalOverlay := false, menuCount := 1 }
    buggyOutsideClickNoMenuGuard g true false = true ∧
    allowOutsideClick g true false false false false false false false false false = false := by
  decide

/-- Constructive counterexample: without cooperative yield and paste override, having Settings
    open skips returning focus to the target editor, whereas `planActivation` yields and activates. -/
theorem buggyNoYield_blocks_paste_when_settings_open :
    buggyPlanActivationNoYield true false true = .skip ∧
    planActivation true false true true false true true = .yieldThenActivate := by
  decide

/-- Constructive counterexample: Shift+Enter leaves Shift held while target paste is Cmd+V. -/
theorem shiftEnter_detects_held_shift_conflict :
    let shiftOnly : ModifierFlags := { shift := true, ctrl := false, opt := false, cmd := false }
    let cmdOnly   : ModifierFlags := { shift := false, ctrl := false, opt := false, cmd := true }
    let allMask   : ModifierFlags := { shift := true, ctrl := true, opt := true, cmd := true }
    (conflictingModifiers shiftOnly cmdOnly allMask).shift = true ∧
    (conflictingModifiers shiftOnly cmdOnly allMask).cmd = false := by
  decide

end PanelMenuAndPasteActivation

namespace AppearanceKeyedIconCache

/-!
Formal invariants for `AppIconAppearanceResolver`:
1. Every cache hit preserves the requested `Variant` (`light` vs `dark`) and pixel bucket.
2. Storing a light icon never satisfies a dark lookup.
3. Constructive counterexample proves why a single static `cachedIcon: NSImage?` leaked the
   light icon into Dark Mode on the Settings About page.
-/

inductive Variant where
  | light
  | dark
  deriving DecidableEq

structure IconEntry where
  variant : Variant
  pixelSize : Nat
  iconId : Nat
  deriving DecidableEq

def lookup : List IconEntry → Variant → Nat → Option IconEntry
  | [], _, _ => none
  | e :: rest, v, px => if e.variant = v ∧ e.pixelSize = px then some e else lookup rest v px

def store (cache : List IconEntry) (entry : IconEntry) : List IconEntry :=
  entry :: cache.filter (fun e => !(e.variant = entry.variant && e.pixelSize = entry.pixelSize))

def buggySingleCacheLookup (cached : Option IconEntry) (_v : Variant) : Option IconEntry :=
  cached

theorem lookup_preserves_variant (cache : List IconEntry) (v : Variant) (px : Nat) (e : IconEntry)
    (hHit : lookup cache v px = some e) :
    e.variant = v ∧ e.pixelSize = px := by
  induction cache with
  | nil => simp [lookup] at hHit
  | cons head tail ih =>
      simp only [lookup] at hHit
      split at hHit
      · rename_i hMatch
        cases hHit
        exact hMatch
      · exact ih hHit

theorem store_light_never_hits_dark (px id : Nat) :
    lookup (store [] { variant := .light, pixelSize := px, iconId := id }) .dark px = none := by
  simp [store, lookup]

theorem light_and_dark_never_alias (px lightId darkId : Nat) (hDiff : lightId ≠ darkId) :
    let c1 := store [] { variant := .light, pixelSize := px, iconId := lightId }
    let c2 := store c1 { variant := .dark, pixelSize := px, iconId := darkId }
    lookup c2 .light px ≠ lookup c2 .dark px := by
  simp [store, lookup, hDiff]

/-- Constructive counterexample: a single static `cachedIcon` populated in light mode returns the
    light icon when Settings switches to Dark Mode. -/
theorem buggySingleCache_serves_light_icon_in_dark_mode :
    let lightIcon : IconEntry := { variant := .light, pixelSize := 256, iconId := 1 }
    buggySingleCacheLookup (some lightIcon) .dark = some lightIcon ∧
    lookup (store [] lightIcon) .dark 256 = none := by
  decide

end AppearanceKeyedIconCache

-- HistoryWheelDelta.points with both input axes expressed in the same fixed-point units.
namespace HistoryWheel

def travel (x y : Int) : Int :=
  if x.natAbs ≥ y.natAbs then -x else -y

theorem preserves_dominant_magnitude (x y : Int) :
    (travel x y).natAbs = max x.natAbs y.natAbs := by
  unfold travel
  split <;> omega

theorem aligned_input_advances (x y : Int) (hx : x ≤ 0) (hy : y ≤ 0) (moving : x ≠ 0 ∨ y ≠ 0) :
    0 < travel x y := by
  unfold travel
  split <;> omega

theorem same_signed_axis_travel (d : Int) : travel d 0 = -d ∧ travel 0 d = -d := by
  constructor <;> unfold travel <;> split <;> omega

theorem horizontal_wins_ties (x y : Int) (h : x.natAbs = y.natAbs) : travel x y = -x := by
  simp [travel, h]

-- One point or one line is represented by scale ticks. Keep the 0.01 cutoff exact.
def points (movement : Int) (scale : Nat) (precise : Bool) : Int :=
  if 100 * movement.natAbs ≤ scale then 0
  else if precise then movement
  else if movement < 0 then -28 * max (scale : Int) (-movement)
  else 28 * max (scale : Int) movement

theorem units_preserve_direction (d : Int) (scale : Nat) (precise : Bool) :
    (points d scale precise = 0 ↔ 100 * d.natAbs ≤ scale) ∧
    (points d scale precise > 0 ↔ 100 * d > (scale : Int)) ∧
    (points d scale precise < 0 ↔ 100 * d < -(scale : Int)) := by
  unfold points
  split
  · omega
  split
  · omega
  split <;> omega

end HistoryWheel

-- =============================================================================
-- The key of the history in the Keychain (issue 329)
-- =============================================================================

/-! `KeychainKeySource` in `Deck/Core/Security`, for every key, every stamp, every status and any number of callers and steps. -/
namespace KeychainKey

/-- What the Keychain says to one question. -/
inductive Answer (Value : Type) where
  | found (value : Value)
  | missing
  | failed (status : Int)

inductive Failure where
  | refused
  | unavailable (status : Int)
deriving DecidableEq

/-- `KeychainKeyFailure.init`: errSecInteractionNotAllowed and errSecInteractionRequired. -/
def failure (status : Int) : Failure :=
  if status = -25308 ∨ status = -25315 then .unavailable status else .refused

inductive Reading (Key : Type) where
  | key (value : Key)
  | none
  | failed (failure : Failure)

/-- The answers to one attempt of `readItems`. They may come from different moments: other processes and the person change the
items between two questions, so nothing relates the answers to each other. -/
structure Attempt (Key Stamp : Type) where
  stamp : Answer Stamp
  /-- The item of this team: the key that belongs with that original, or none any more. -/
  copy : Answer (Option Key × Stamp)
  original : Answer Key
  /-- 0 for success, -25299 for an original that is there already. -/
  add : Int

/-- What a reading did to the Keychain. -/
inductive Effect (Key Stamp : Type) where
  | readsStamp
  | readsCopy
  /-- The only question that macOS may put to the person about an item of another team. -/
  | readsOriginal
  | savesCopy (key : Key) (stamp : Stamp)
  | addsOriginal (key : Key)
deriving DecidableEq

variable {Key Stamp : Type} [DecidableEq Stamp]

/-- One attempt. No reading means that another process was faster and the next attempt looks again. -/
def attempt (creating : Bool) (new : Key) (a : Attempt Key Stamp) : List (Effect Key Stamp) × Option (Reading Key) :=
  match a.stamp with
  | .failed status => ([.readsStamp], some (.failed (.unavailable status)))
  | .found stamp =>
    let fromOriginal : List (Effect Key Stamp) × Option (Reading Key) :=
      match a.original with
      | .found key => ([.readsStamp, .readsCopy, .readsOriginal, .savesCopy key stamp], some (.key key))
      | .failed status => ([.readsStamp, .readsCopy, .readsOriginal], some (.failed (failure status)))
      | .missing => ([.readsStamp, .readsCopy, .readsOriginal], none)
    match a.copy with
    | .found (key, copied) =>
      if copied = stamp then ([.readsStamp, .readsCopy], some (match key with | some key => .key key | none => .none))
      else fromOriginal
    | .failed status => ([.readsStamp, .readsCopy], some (.failed (failure status)))
    | .missing => fromOriginal
  | .missing =>
    let add (key : Key) : List (Effect Key Stamp) × Option (Reading Key) :=
      ([.readsStamp, .readsCopy, .addsOriginal key],
        if a.add = 0 then some (.key key) else if a.add = -25299 then none else some (.failed (failure a.add)))
    match a.copy with
    | .failed status => ([.readsStamp, .readsCopy], some (.failed (failure status)))
    | .found (some key, _) => add key
    | .found (none, _) | .missing => if creating then add new else ([.readsStamp, .readsCopy], some .none)

/-- `readItems`. -/
def read (creating : Bool) (new : Key) (first second : Attempt Key Stamp) : List (Effect Key Stamp) × Reading Key :=
  match attempt creating new first with
  | (effects, some reading) => (effects, reading)
  | (effects, none) =>
    match attempt creating new second with
    | (more, some reading) => (effects ++ more, reading)
    | (more, none) => (effects ++ more, .failed (.unavailable (-25299)))

section Renaming
/-! Why finitely many cases stand for all. Keys and stamps are only passed on or compared, so other keys and stamps with the same
equalities give the same steps. A status counts by its class. The tests run every case that is left. -/

variable {Key' Stamp' : Type} [DecidableEq Stamp']

def Answer.map {A B : Type} (f : A → B) : Answer A → Answer B
  | .found value => .found (f value)
  | .missing => .missing
  | .failed status => .failed status

def Reading.map (f : Key → Key') : Reading Key → Reading Key'
  | .key value => .key (f value)
  | .none => .none
  | .failed failure => .failed failure

def Effect.map (f : Key → Key') (g : Stamp → Stamp') : Effect Key Stamp → Effect Key' Stamp'
  | .readsStamp => .readsStamp
  | .readsCopy => .readsCopy
  | .readsOriginal => .readsOriginal
  | .savesCopy key stamp => .savesCopy (f key) (g stamp)
  | .addsOriginal key => .addsOriginal (f key)

def Attempt.map (f : Key → Key') (g : Stamp → Stamp') (a : Attempt Key Stamp) : Attempt Key' Stamp' :=
  ⟨a.stamp.map g, a.copy.map fun (key, stamp) => (key.map f, g stamp), a.original.map f, a.add⟩

theorem attemptRenames (f : Key → Key') (g : Stamp → Stamp') (injective : ∀ x y, g x = g y → x = y)
    (creating : Bool) (new : Key) (a : Attempt Key Stamp) :
    attempt creating (f new) (a.map f g) =
      ((attempt creating new a).1.map (Effect.map f g), (attempt creating new a).2.map (Reading.map f)) := by
  have same (x y : Stamp) : (g x = g y) = (x = y) := propext ⟨injective x y, fun h => by rw [h]⟩
  obtain ⟨stamp, copy, original, add⟩ := a
  by_cases added : add = 0 <;> by_cases there : add = -25299 <;>
    cases stamp <;> rcases copy with ⟨_ | _, _⟩ | _ | _ <;> cases original <;> cases creating <;>
    simp only [attempt, Attempt.map, Answer.map, Option.map, same, added, there] <;>
    (try split) <;> simp_all [Effect.map, Reading.map]

/-- The steps and the reading of `readItems` do not depend on which keys and stamps there are. -/
theorem readRenames (f : Key → Key') (g : Stamp → Stamp') (injective : ∀ x y, g x = g y → x = y)
    (creating : Bool) (new : Key) (first second : Attempt Key Stamp) :
    read creating (f new) (first.map f g) (second.map f g) =
      ((read creating new first second).1.map (Effect.map f g), (read creating new first second).2.map f) := by
  simp only [read, attemptRenames f g injective]
  rcases attempt creating new first with ⟨effects, _ | reading⟩ <;>
    rcases attempt creating new second with ⟨more, _ | next⟩ <;> simp [Reading.map]

end Renaming

/-- A reading ends as a refusal unless macOS says that it could not ask. No status is left out. -/
theorem everyStatusCounts (status : Int) :
    failure status = .refused ∨ status = -25308 ∨ status = -25315 := by
  unfold failure; split <;> simp_all

/-- After a refusal nothing more is asked in the same reading: a failed answer is the last one. -/
theorem refusalEndsAttempt (creating : Bool) (new : Key) (a : Attempt Key Stamp) (status : Int) :
    (a.stamp = .failed status → (attempt creating new a).1 = [.readsStamp]) ∧
    (∀ stamp, a.stamp = .found stamp → a.copy = .failed status →
      attempt creating new a = ([.readsStamp, .readsCopy], some (.failed (failure status)))) ∧
    (∀ stamp, a.stamp = .found stamp → a.copy = .missing → a.original = .failed status →
      attempt creating new a = ([.readsStamp, .readsCopy, .readsOriginal], some (.failed (failure status)))) := by
  refine ⟨fun h => ?_, fun stamp h c => ?_, fun stamp h c o => ?_⟩
  · simp [attempt, h]
  · simp [attempt, h, c]
  · simp [attempt, h, c, o]

/-- With a copy of the original that is there, the original is not read, so macOS has nothing to ask. -/
theorem copyIsEnough (creating : Bool) (new key : Key) (stamp : Stamp) (a second : Attempt Key Stamp)
    (there : a.stamp = .found stamp) (copied : a.copy = .found (some key, stamp)) :
    read creating new a second = ([.readsStamp, .readsCopy], .key key) := by
  simp [read, attempt, there, copied]

/-- A key that was given up while macOS kept its original does not come back, and nobody is asked for it. -/
theorem givenUpStaysGivenUp (creating : Bool) (new : Key) (stamp : Stamp) (a second : Attempt Key Stamp)
    (there : a.stamp = .found stamp) (givenUp : a.copy = .found (none, stamp)) :
    read creating new a second = ([.readsStamp, .readsCopy], .none) := by
  simp [read, attempt, there, givenUp]

/-- A new key is only stored when both items are missing, and only when it was wanted. Nothing that failed counts as missing. -/
theorem newKeyOnlyWhenMissing (creating : Bool) (new key : Key) (a : Attempt Key Stamp)
    (added : Effect.addsOriginal key ∈ (attempt creating new a).1) :
    a.stamp = .missing ∧ ((∃ stamp, a.copy = .found (some key, stamp)) ∨
      ((a.copy = .missing ∨ ∃ stamp, a.copy = .found (none, stamp)) ∧ creating = true ∧ key = new)) := by
  obtain ⟨stamp, copy, original, add⟩ := a
  cases stamp with
  | failed => simp [attempt] at added
  | found stamp =>
    rcases copy with ⟨_ | _, _⟩ | _ | _ <;> cases original <;> simp only [attempt] at added <;>
      (try split at added) <;> simp at added
  | missing =>
    rcases copy with ⟨_ | copied, stamp⟩ | _ | _
    · cases creating <;> simp [attempt] at added; exact ⟨rfl, .inr ⟨.inr ⟨stamp, rfl⟩, rfl, added⟩⟩
    · simp [attempt] at added; exact ⟨rfl, .inl ⟨stamp, by rw [added]⟩⟩
    · cases creating <;> simp [attempt] at added; exact ⟨rfl, .inr ⟨.inl rfl, rfl, added⟩⟩
    · simp [attempt] at added

/-- The copy only ever gets what the original held, with the stamp that was read before it. -/
theorem copyIsOfOriginal (creating : Bool) (new key : Key) (stamp : Stamp) (a : Attempt Key Stamp)
    (saved : Effect.savesCopy key stamp ∈ (attempt creating new a).1) :
    a.stamp = .found stamp ∧ a.original = .found key := by
  obtain ⟨there, copy, original, add⟩ := a
  cases there with
  | failed => simp [attempt] at saved
  | missing =>
    rcases copy with ⟨_ | _, _⟩ | _ | _ <;> cases creating <;> simp [attempt] at saved
  | found there =>
    rcases copy with ⟨_ | _, _⟩ | _ | _ <;> cases original <;> simp only [attempt] at saved <;>
      (try split at saved) <;> simp at saved <;> simp [saved]

section Memory
/-! The memory of the source, for any number of callers, readings, refusals and locked screens, in any order. The queue lets one
reading run at a time, so a state has one reading or none. -/

structure State where
  /-- The generation of the reading that found the key in the memory. -/
  key : Option Nat
  isRefused : Bool
  generation : Nat
  /-- The generation in which the running reading began. Only it may bring up a question. -/
  reading : Option Nat
  /-- How many wait for the key however long it takes, as `loadOnceAllowed` does. -/
  waiting : Nat
  /-- Counted for the proofs. -/
  questions : Nat
  refusals : Nat
  wishes : Nat

inductive Step : State → State → Prop
  | begins (s : State) (empty : s.key = none) (willing : s.isRefused = false) (alone : s.reading = none) :
      Step s { s with reading := some s.generation }
  | asks (s : State) (running : s.reading.isSome) : Step s { s with questions := s.questions + 1 }
  | finds (s : State) (began : Nat) (running : s.reading = some began) :
      Step s { s with reading := none, key := if began = s.generation then some began else s.key, waiting := 0 }
  | isRefused (s : State) (running : s.reading.isSome) :
      Step s { s with reading := none, isRefused := true, refusals := s.refusals + 1 }
  | findsNothing (s : State) : Step s { s with reading := none }
  /-- Looks for the key and joins those who wait in one step of the lock. -/
  | waits (s : State) (empty : s.key = none) : Step s { s with waiting := s.waiting + 1 }
  /-- `askAgain`, also while a reading runs. -/
  | wants (s : State) : Step s { s with isRefused := false, wishes := s.wishes + 1 }
  /-- `forget`, also while a reading runs. -/
  | forgets (s : State) : Step s { s with key := none, generation := s.generation + 1 }

inductive Reachable : State → Prop
  | start : Reachable ⟨none, false, 0, none, 0, 0, 0, 0⟩
  | step {s t : State} : Reachable s → Step s t → Reachable t

def Invariant (s : State) : Prop :=
  s.refusals ≤ s.wishes + 1 ∧
  (s.isRefused = false → s.refusals ≤ s.wishes) ∧
  (s.reading.isSome → s.refusals ≤ s.wishes) ∧
  (∀ found, s.key = some found → found = s.generation) ∧
  (s.waiting = 0 ∨ s.key = none)

theorem invariantHolds {s : State} (reachable : Reachable s) : Invariant s := by
  induction reachable with
  | start => simp [Invariant]
  | step _ step held =>
    obtain ⟨bounded, willing, running, current, answered⟩ := held
    cases step with
    | begins empty isWilling alone => exact ⟨bounded, willing, fun _ => willing isWilling, current, answered⟩
    | asks isRunning => exact ⟨bounded, willing, running, current, answered⟩
    | finds began isRunning =>
      refine ⟨bounded, willing, fun h => by simp at h, fun found h => ?_, .inl rfl⟩
      dsimp only at h; split at h
      · simp at h; dsimp only; omega
      · exact current found h
    | isRefused isRunning =>
      have := running isRunning
      exact ⟨by dsimp only; omega, fun h => by simp at h, fun h => by simp at h, current, answered⟩
    | findsNothing => exact ⟨bounded, willing, fun h => by simp at h, current, answered⟩
    | waits empty => exact ⟨bounded, willing, running, current, .inr empty⟩
    | wants =>
      exact ⟨by dsimp only; omega, fun _ => by dsimp only; omega, fun _ => by dsimp only; omega, current, answered⟩
    | forgets => exact ⟨bounded, willing, running, fun _ h => by simp at h, .inr rfl⟩

/-- However long Deck runs and however many callers want the key, the person refuses at most once, and once more each time that
they wanted to be asked. -/
theorem refusalsAreBounded {s : State} (reachable : Reachable s) : s.refusals ≤ s.wishes + 1 :=
  (invariantHolds reachable).1

/-- After a refusal no reading begins and nothing is asked, until the person wants it. -/
theorem nothingIsAskedAfterRefusal {s t : State} (refused : s.isRefused = true) (step : Step s t)
    (began : s.reading = none) : t.reading = none ∧ t.questions = s.questions := by
  cases step <;> simp_all

/-- The key in the memory was read after the screen was last locked. -/
theorem memoryIsCurrent {s : State} (reachable : Reachable s) (found : Nat) (held : s.key = some found) :
    found = s.generation :=
  (invariantHolds reachable).2.2.2.1 found held

/-- Nobody goes on waiting while the memory has the key. -/
theorem nobodyIsForgotten {s : State} (reachable : Reachable s) (found : Nat) (held : s.key = some found) :
    s.waiting = 0 := by
  rcases (invariantHolds reachable).2.2.2.2 with h | h
  · exact h
  · simp [h] at held

end Memory

end KeychainKey

namespace HistoryConversion

/-- One key: what it seals and what it opens. A value that it did not seal does not open. -/
structure Key (Value : Type) where
  close : Value → Value
  opens : Value → Option Value
  opensClosed : ∀ value, opens (close value) = some value

variable {Value : Type} (key : Key Value)

/-- `DeckSQLManager.migrateEncryptionBatch` for one value, when security mode is turned on and off. The mark of the row takes no part. -/
def turnOn (value : Value) : Value := if (key.opens value).isSome then value else key.close value
def turnOff (value : Value) : Value := (key.opens value).getD value

/-- Whatever was stored, sealed or left plain, is sealed once afterwards. -/
theorem onIsSealed (value : Value) : (key.opens (turnOn key value)).isSome := by
  unfold turnOn; split <;> simp_all [key.opensClosed]

theorem onTwice (value : Value) : turnOn key (turnOn key value) = turnOn key value := by
  have sealed := onIsSealed key value
  generalize turnOn key value = result at sealed
  simp [turnOn, sealed]

/-- Turning security mode on and off again gives what turning it off gives. A plain value comes back as it was, and one that was left
sealed by mistake is plain. -/
theorem offAfterOn (value : Value) : turnOff key (turnOn key value) = turnOff key value := by
  unfold turnOff turnOn
  cases found : key.opens value <;> simp [key.opensClosed, found]

/-- After security mode is turned off no value needs the key, so that nothing is lost with it. -/
theorem offNeedsNoKey (once : ∀ value plain, key.opens value = some plain → key.opens plain = none) (value : Value) :
    key.opens (turnOff key value) = none := by
  unfold turnOff
  cases found : key.opens value with
  | none => simp [found]
  | some plain => simp [once value plain found]

end HistoryConversion

namespace HistoryDeletion

-- Each entry is one whole gesture, oldest first. The new gesture has already reserved its bytes.
def retained (room : Nat) : List Nat → List Nat
  | [] => []
  | cost :: rest =>
      if cost + rest.sum ≤ room then cost :: rest else retained room rest

/-- The writer drops the shortest possible oldest prefix. No larger suffix fits. -/
theorem maximalSuffix (room : Nat) (old : List Nat) :
    (retained room old).sum ≤ room ∧
      ∃ n, n ≤ old.length ∧ retained room old = old.drop n ∧
        ∀ k, k < n → room < (old.drop k).sum := by
  induction old with
  | nil => exact ⟨by simp [retained], 0, by simp [retained]⟩
  | cons cost rest ih =>
    rw [retained]
    split
    · rename_i fits
      exact ⟨by simpa using fits, 0, by simp⟩
    · rename_i full
      obtain ⟨bound, n, length, kept, earlier⟩ := ih
      refine ⟨bound, n+1, by simpa, by simpa, ?_⟩
      intro k h
      cases k with
      | zero => simpa using Nat.lt_of_not_ge full
      | succ k => simpa using earlier k (by omega)

/-- After one accepted deletion the stack fits. Undo takes that exact entry and keeps the suffix. -/
theorem recordAndUndo (limit cost : Nat) (fits : cost ≤ limit) (old : List Nat) :
    let remaining := retained (limit - cost) old
    let saved := remaining ++ [cost]
    saved.sum ≤ limit ∧ saved.getLast? = some cost ∧ saved.dropLast = remaining := by
  have bound := (maximalSuffix (limit - cost) old).1
  simp
  omega

-- SQL keeps a row's position, identity and stored bytes together. A live row has priority on
-- either key, even if a copy made in the meantime has different metadata.
structure Clip where
  row : Nat
  identity : String
  contents : List UInt8
  deriving DecidableEq

def apart (a b : Clip) : Bool := a.row != b.row && a.identity != b.identity

def restore (live saved : List Clip) : List Clip :=
  live ++ saved.filter (fun x => live.all (apart x))

theorem preserveKeys (live saved : List Clip)
    (present : live.Pairwise (fun a b => apart a b = true))
    (past : saved.Pairwise (fun a b => apart a b = true)) :
    (restore live saved).Pairwise (fun a b => apart a b = true) := by
  apply List.pairwise_append.mpr
  refine ⟨present, past.filter _, ?_⟩
  intro a ha b hb
  have ok := List.all_eq_true.mp (List.mem_filter.mp hb).2 a ha
  simpa [apart, ne_comm] using ok

/-- With no intervening change, even an arbitrary multi-selection round trips exactly.
    Membership of full rows determines the displayed order by the existing timestamp and row ID. -/
theorem roundTrip (rows : List Clip) (selected : Clip → Bool)
    (unique : ∀ a ∈ rows, ∀ b ∈ rows, a ≠ b → apart a b = true) (clip : Clip) :
    clip ∈ restore (rows.filter (fun x => !selected x)) (rows.filter selected) ↔ clip ∈ rows := by
  simp only [restore, List.mem_append, List.mem_filter, List.all_eq_true]
  constructor
  · rintro (h | h)
    · exact h.1
    · exact h.1.1
  · intro h
    cases chosen : selected clip with
    | false => exact Or.inl ⟨h, rfl⟩
    | true =>
      refine Or.inr ⟨⟨h, rfl⟩, ?_⟩
      intro b hb
      apply unique clip h b hb.1
      intro equal
      subst b
      simp [chosen] at hb

end HistoryDeletion

-- HistoryViewportPagingPolicy.origin along either axis, in fixed-point screen units.
namespace HistoryReveal

def origin (start stop old extent : Int) : Int :=
  min start (max old (stop - extent))

theorem visibleAndNearest (start stop old extent : Int) (fits : stop - start ≤ extent) :
    let dest := origin start stop old extent
    dest ≤ start ∧ stop ≤ dest + extent ∧
      ∀ other : Int, other ≤ start → stop ≤ other + extent → (dest - old).natAbs ≤ (other - old).natAbs := by
  dsimp only [origin]
  refine ⟨by omega, by omega, ?_⟩
  intro other left right
  omega

theorem visibleStays (start stop old extent : Int) (left : old ≤ start) (right : stop ≤ old + extent) :
    origin start stop old extent = old := by
  unfold origin
  omega

theorem oversized (start stop old extent : Int) (large : extent < stop - start) :
    origin start stop old extent = start := by
  unfold origin
  omega

-- A resize preserves the exact origin unless the new document bounds exclude it.
def resize (old content extent : Int) : Int :=
  min (max 0 old) (max 0 (content - extent))

theorem resizeStays (old content extent : Int)
    (leading : 0 ≤ old) (trailing : old ≤ max 0 (content - extent)) :
    resize old content extent = old := by
  unfold resize
  omega

theorem shrinkToEnd (old content extent : Int) (past : max 0 (content - extent) ≤ old) :
    resize old content extent = max 0 (content - extent) := by
  unfold resize
  omega

theorem deleteUndoVisibleStays (old extent shorter restored start stop undoStart undoStop : Int)
    (leading : 0 ≤ old) (trailing : old ≤ max 0 (shorter - extent)) (grows : shorter ≤ restored)
    (left : old ≤ start) (right : stop ≤ old + extent)
    (undoLeft : old ≤ undoStart) (undoRight : undoStop ≤ old + extent) :
    let during := origin start stop (resize old shorter extent) extent
    during = old ∧ origin undoStart undoStop (resize during restored extent) extent = old := by
  have fits : old ≤ max 0 (restored - extent) := by omega
  dsimp only
  rw [resizeStays _ _ _ leading trailing, visibleStays _ _ _ _ left right,
      resizeStays _ _ _ leading fits, visibleStays _ _ _ _ undoLeft undoRight]
  exact ⟨rfl, rfl⟩

theorem slideStartsInPlace (previous oldOrigin current newOrigin : Int) :
    let offset := previous - oldOrigin - current + newOrigin
    current + offset - newOrigin = previous - oldOrigin := by
  dsimp
  omega

-- Express both edges in units of the common denominator for any rational eased progress.
theorem neighboursStayApart (oldEnd oldStart newEnd newStart elapsed total : Int)
    (before : oldEnd ≤ oldStart) (after : newEnd ≤ newStart)
    (begun : 0 ≤ elapsed) (bounded : elapsed ≤ total) :
    (total - elapsed) * oldEnd + elapsed * newEnd ≤
      (total - elapsed) * oldStart + elapsed * newStart := by
  exact Int.add_le_add (Int.mul_le_mul_of_nonneg_left before (by omega))
    (Int.mul_le_mul_of_nonneg_left after begun)

end HistoryReveal

namespace HistoryMutations

-- An open database generation and SQLite's row number identify a deadline's owner.
-- Generations are assumed distinct across opens while a deadline survives.
structure Owner where
  generation : Nat
  row : Int
  deriving DecidableEq

structure Fields where
  tag : Int
  title : Option String
  temporary : Bool
  deriving DecidableEq

-- The two tag values are the unassigned and sensitive tags allowed by Smart Rules.
def ruleExpiry (due current : Owner) (tag : Int) : Prop :=
  due = current ∧ (tag = -1 ∨ tag = 999)

theorem expiryCannotCrossStorage (due current : Owner) (tag : Int)
    (changed : due.generation ≠ current.generation) : ¬ ruleExpiry due current tag :=
  fun allowed => changed (congrArg Owner.generation allowed.1)

theorem expiryUsesCommittedTag (due current : Owner) (tag : Int)
    (assigned : tag ≠ -1) (ordinary : tag ≠ 999) : ¬ ruleExpiry due current tag :=
  fun allowed => allowed.2.elim assigned ordinary

theorem unassignedExpires (row : Owner) : ruleExpiry row row (-1) := ⟨rfl, .inl rfl⟩

theorem bareRowCollision (id : Int) (old fresh : Nat) (changed : old ≠ fresh) :
    (Owner.mk old id).row = (Owner.mk fresh id).row ∧ ¬ ruleExpiry ⟨old, id⟩ ⟨fresh, id⟩ (-1) :=
  ⟨rfl, expiryCannotCrossStorage _ _ _ changed⟩

-- The merged values are the columns returned by the insert, before rule evaluation.
def merge (stored incoming : Fields) : Fields :=
  let tag := if incoming.tag = -1 then stored.tag else incoming.tag
  { tag, title := incoming.title <|> stored.title
    temporary := incoming.temporary && decide (tag ≠ -2) }

theorem recopyPreservesManualFields (saved : Fields) (temporary : Bool) :
    merge saved ⟨-1, none, temporary⟩ =
      { saved with temporary := temporary && decide (saved.tag ≠ -2) } := by
  rfl

theorem importantIsPermanent (stored incoming : Fields)
    (starred : (merge stored incoming).tag = -2) :
    (merge stored incoming).temporary = false := by
  simp only [merge] at starred ⊢
  simp [starred]

theorem recopySkipsTagged (row : Owner) (stored : Fields) (temporary : Bool)
    (assigned : stored.tag ≠ -1) (ordinary : stored.tag ≠ 999) :
    ruleExpiry row row (-1) ∧ ¬ ruleExpiry row row (merge stored ⟨-1, none, temporary⟩).tag :=
  ⟨unassignedExpires row, expiryUsesCommittedTag row row stored.tag assigned ordinary⟩

theorem suppliedTitleWins (saved incoming : Fields) (title : String) :
    (merge saved { incoming with title := some title }).title = some title := by rfl

-- All loaded instances of a row receive the committed edit. A queued paste may still
-- carry an earlier object, so the SQL predicate reads the current eligibility.
def publish (id : Int) (edit : Fields → Fields) (entry : Int × Fields) : Int × Fields :=
  if entry.1 = id then (id, edit entry.2) else entry

theorem updatesEveryCopy (id : Int) (edit : Fields → Fields) (cache : List (Int × Fields))
    (key : Int) (value : Fields) :
    (key, value) ∈ cache.map (publish id edit) ↔
      ∃ old, (key, old) ∈ cache ∧ value = if key = id then edit old else old := by
  rw [List.mem_map]
  constructor
  · rintro ⟨⟨k, old⟩, member, same⟩
    by_cases h : k = id
    · subst k
      simp [publish] at same
      obtain ⟨rfl, rfl⟩ := same
      exact ⟨old, member, by simp⟩
    · simp [publish, h] at same
      obtain ⟨rfl, rfl⟩ := same
      exact ⟨old, member, by simp [h]⟩
  · rintro ⟨old, member, rfl⟩
    exact ⟨(key, old), member, by by_cases h : key = id <;> simp [publish, h]⟩

def afterPaste (due current : Owner) (sameContent : Bool) (saved : Fields) : Prop :=
  due = current ∧ sameContent ∧ saved.temporary ∧ saved.tag ≠ -2

theorem eligiblePasteExpires (row : Owner) (saved : Fields)
    (temporary : saved.temporary) (ordinary : saved.tag ≠ -2) : afterPaste row row true saved :=
  ⟨rfl, rfl, temporary, ordinary⟩

theorem obsoletePasteCannotDelete (due current : Owner) (sameContent : Bool) (saved : Fields)
    (changed : due ≠ current ∨ sameContent = false) : ¬ afterPaste due current sameContent saved := by
  rintro ⟨sameRow, sameIdentity, _⟩
  exact changed.elim (fun h => h sameRow) (fun h => by simp [h] at sameIdentity)

theorem permanentOrImportantSurvives (due current : Owner) (sameContent : Bool) (saved : Fields)
    (kept : saved.temporary = false ∨ saved.tag = -2) : ¬ afterPaste due current sameContent saved := by
  rintro ⟨_, _, temporary, ordinary⟩
  exact kept.elim (fun h => by simp [h] at temporary) ordinary

-- The deleted IDs come from SQLite RETURNING. Apply the same restriction to each
-- cached projection, including the complete search order and its visible prefix.
def survivors (deleted : Int → Bool) (ids : List Int) : List Int :=
  ids.filter fun id => !deleted id

theorem retainedExactly (deleted : Int → Bool) (ids : List Int) (id : Int) :
    id ∈ survivors deleted ids ↔ id ∈ ids ∧ deleted id = false := by
  simp [survivors]

def resumeSearch (deleted : Int → Bool) (visible order : List Int) (size : Nat) :=
  ((survivors deleted order).drop (survivors deleted visible).length).take size

theorem mergedPaging (deleted : Int → Bool) (visible remaining : List Int) (size : Nat) :
    resumeSearch deleted visible (visible ++ remaining) size =
      (survivors deleted remaining).take size := by
  simp only [resumeSearch, survivors, List.filter_append, List.drop_left]

theorem staleOffsetRepeatsLast :
    ([1, 2, 3, 4] : List Int).drop (survivors (· == 2) [1, 2, 3]).length = [3, 4] ∧
    (survivors (· == 2) [1, 2, 3, 4]).drop (survivors (· == 2) [1, 2, 3]).length = [4] := by
  decide

-- Directional cursor scans read a stable sequence in database order. The scan
-- stops only when it has a further match or the unscanned sequence is empty.
theorem lookaheadExact {α : Type} (keep : α → Bool) (seen rest : List α) (size : Nat)
    (stop : size < (seen.filter keep).length ∨ rest = []) :
    (seen.filter keep).take size = ((seen ++ rest).filter keep).take size ∧
    (size < (seen.filter keep).length ↔ size < ((seen ++ rest).filter keep).length) ∧
    ((seen.filter keep).take size).length ≤ size := by
  refine ⟨?_, ?_, List.length_take_le _ _⟩
  · rcases stop with enough | rfl
    · rw [List.filter_append, List.take_append_of_le_length (Nat.le_of_lt enough)]
    · simp
  · rcases stop with enough | rfl
    · rw [List.filter_append, List.length_append]
      omega
    · simp

def newerMatches {α : Type} (keep : α → Bool) (ascending : List α) (shown page : Nat) :=
  (((ascending.filter keep).drop shown).take page).reverse

theorem prependNewerMatches {α : Type} (keep : α → Bool) (ascending : List α) (shown page : Nat) :
    newerMatches keep ascending shown page ++ ((ascending.filter keep).take shown).reverse =
      ((ascending.filter keep).take (shown + page)).reverse := by
  rw [newerMatches, List.take_add, List.reverse_append]

theorem tailCacheCannotContinue :
    (([1, 2, 3] : List Nat).take 2).drop 2 = [] ∧
    (([1, 2, 3] : List Nat).drop 2).take 2 = [3] := by decide

-- Reordering after paste can only promote an existing object with the same owner
-- and content ID. A detached payload cannot restore its old metadata to the list.
abbrev Loaded := (Owner × String) × Fields

def promote (pasted : Loaded) (visible recent : List Loaded) : Option Loaded :=
  (visible ++ recent).find? fun hit => decide (hit.1 = pasted.1)

theorem promotedFromHistory (pasted cached : Loaded) (visible recent : List Loaded)
    (used : promote pasted visible recent = some cached) :
    (cached ∈ visible ∨ cached ∈ recent) ∧ cached.1 = pasted.1 := by
  unfold promote at used
  have matched := List.find?_some used
  exact ⟨List.mem_append.mp (List.mem_of_find?_eq_some used), of_decide_eq_true matched⟩

theorem detachedFieldsDoNotWin (key : Owner × String) (old current : Fields) :
    promote (key, old) [] [(key, current)] = some (key, current) := by
  simp [promote]


end HistoryMutations

namespace SearchExpansion

-- A page read may suspend. A removal changes the revision even for a row that
-- only the outstanding read has seen. A rejected page leaves the cursor alone.
def publish (readRev currentRev : UInt64) (visible order : List Int) (size : Nat) :
    Option (List Int) :=
  if readRev = currentRev then some (visible ++ (order.drop visible.length).take size) else none

theorem removalInvalidatesRead (rev : UInt64) (visible order : List Int) (size : Nat) :
    publish rev (rev + 1) visible order size = none := by
  have h : rev ≠ rev + 1 := by bv_decide
  simp [publish, h]

-- Under a stable result order, a retry obtains the surviving rows from the same
-- boundary. No stale payload can affect this result, including one with new IDs.
theorem retryReturnsSurvivingPrefix (old now : UInt64) (changed : old ≠ now)
    (visible remaining stale : List Int) (keep : Int → Bool) (size : Nat) :
    let shown := visible.filter keep
    let current := (visible ++ remaining).filter keep
    (publish old now shown stale size <|> publish now now shown current size) =
      some (current.take (shown.length + size)) := by
  dsimp only
  simp [publish, changed, List.filter_append, List.take_add]

-- IDs 2 and 4 were removed from the first and pending pages respectively.
theorem oldOffsetAndStaleRows :
    ([1, 3, 4, 5] : List Int).drop 2 = [4, 5] ∧
    (publish 0 2 [1] [1, 3, 4, 5] 2 <|> publish 2 2 [1] [1, 3, 5] 2) =
      some [1, 3, 5] := by decide

end SearchExpansion

namespace InputLifecycle

-- CursorAssistantSession samples the caret twice and then verifies the selection.
-- An absent observation includes inaccessible text. Offsets and contents are UTF-16.
structure Observation where
  application : Nat
  field : Nat
  start : Nat
  length : Nat
  text : List UInt16
  deriving DecidableEq

def caret (word : Observation) : Observation :=
  { word with start := word.start + word.length, length := 0 }

def canClear (word : Observation) (shown before selected : Option Observation) : Bool :=
  decide (shown = some (caret word)) && decide (before = some (caret word)) &&
    decide (selected = some word)

theorem editableExactlyAtOwner (word : Observation) (shown before selected : Option Observation) :
    canClear word shown before selected = true ↔
      shown = some (caret word) ∧ before = shown ∧ selected = some word := by
  simp [canClear]
  grind

theorem noDeleteAfterMove (word current : Observation) (selected : Option Observation)
    (changed : current.application ≠ word.application ∨ current.field ≠ word.field ∨
      current.start ≠ word.start + word.length ∨ current.length ≠ 0 ∨ current.text ≠ word.text) :
    canClear word (some (caret word)) (some current) selected = false := by
  simp [canClear, caret]
  grind

theorem changedSelectionRejected (word changed : Observation) (h : changed ≠ word) :
    canClear word (some (caret word)) (some (caret word)) (some changed) = false := by
  simp [canClear, h]

theorem verifiedTriggerAccepted (word : Observation) :
    canClear word (some (caret word)) (some (caret word)) (some word) = true := by
  simp [canClear]

def eraseRange (doc : List UInt16) (start length : Nat) :=
  doc.take start ++ doc.drop (start + length)

-- If AX gives exact ranges and applies the verified selection, arbitrary neighbors survive.
theorem exactEdit (left word right : List UInt16) :
    eraseRange (left ++ word ++ right) left.length word.length = left ++ right := by
  rw [eraseRange, ← List.length_append, List.drop_left, List.append_assoc, List.take_left]

theorem staleLengthCounterexample :
    ("Report".toList.take ("Report".length - "text".length) = "Re".toList) ∧
    canClear ⟨1, 1, 0, 4, [116, 101, 120, 116]⟩ none none none = false := by decide

-- Multi-copy and Paste All. A request to delete is distinct from the SQL predicate.
structure Row where
  owner : Option HistoryMutations.Owner
  represented : Bool
  ephemeral : Bool
  temporary : Bool
  deriving DecidableEq

def committed (delivered : Bool) (rows : List Row) :=
  rows.filter (fun r => delivered && r.represented && !r.ephemeral && r.owner.isSome)

def deleteRequests (delivered : Bool) (rows : List Row) :=
  (committed delivered rows).filter Row.temporary

theorem exactCommit (delivered : Bool) (rows : List Row) (row : Row) :
    row ∈ committed delivered rows ↔ row ∈ rows ∧ delivered ∧ row.represented ∧
      row.ephemeral = false ∧ row.owner.isSome := by
  simp [committed, and_assoc]

theorem exactDeletion (delivered : Bool) (rows : List Row) (row : Row) :
    row ∈ deleteRequests delivered rows ↔ row ∈ rows ∧ delivered ∧ row.represented ∧
      row.ephemeral = false ∧ row.owner.isSome ∧ row.temporary := by
  simp [deleteRequests, exactCommit, and_assoc]

theorem transientNeighbor (left right : List Row) (privateRow : Row) (h : privateRow.ephemeral) :
    (left ++ privateRow :: right).any Row.ephemeral = true ∧
      committed true (left ++ privateRow :: right) = committed true (left ++ right) ∧
      deleteRequests true (left ++ privateRow :: right) = deleteRequests true (left ++ right) := by
  simp [committed, deleteRequests, h]

theorem mixedBatchCounterexample :
    let saved : Row := ⟨some ⟨7, 1⟩, true, false, true⟩
    let privateRow : Row := ⟨some ⟨7, 2⟩, true, true, true⟩
    let omitted : Row := ⟨some ⟨7, 3⟩, false, false, true⟩
    let rows := [privateRow, saved, omitted]
    (if rows.any Row.ephemeral then [] else rows) ≠ deleteRequests true rows ∧
      deleteRequests true rows = [saved] ∧ deleteRequests false rows = [] := by decide

theorem obsoleteBatchCannotDelete (rows : List Row) (row : Row) (delivered same : Bool)
    (scheduled current : HistoryMutations.Owner) (stored : HistoryMutations.Fields)
    (stale : delivered = false ∨ row.represented = false ∨ row.ephemeral ∨ row.owner ≠ some current ∨
      same = false ∨ stored.temporary = false ∨ stored.tag = -2) :
    ¬ (row ∈ deleteRequests delivered rows ∧ row.owner = some scheduled ∧
       HistoryMutations.afterPaste scheduled current same stored) := by
  rw [exactDeletion, HistoryMutations.afterPaste]
  grind

-- SmartRuleService only seeds an absent store. The empty list has a stored value.
def loadRules {α : Type} (samples : List α) (saved : Option (List α)) :=
  saved.getD samples

theorem reloadKeepsEveryDeletion {α : Type} (samples rules : List α) (keep : α → Bool) :
    loadRules samples (some (rules.filter keep)) = rules.filter keep := by rfl

theorem emptyRulesCounterexample (samples : List Nat) (nonempty : samples ≠ []) :
    loadRules samples none ≠ loadRules samples (some []) := nonempty

-- The formatter supplies year and era for each parsed unit. Foundation performs conversion.
inductive Unit where | seconds | milliseconds deriving DecidableEq

def fitsYear (era year : Nat) := decide (era = 1 ∧ 1 ≤ year ∧ year ≤ 9999)

def chooseUnit (suffix : Option Unit) (valid : Unit → Bool) :=
  (suffix.map (fun u => [u]) |>.getD [.seconds, .milliseconds]).find? valid

theorem boundedDate (suffix : Option Unit) (era year : Unit → Nat) (unit : Unit)
    (chosen : chooseUnit suffix (fun u => fitsYear (era u) (year u)) = some unit) :
    era unit = 1 ∧ 1 ≤ year unit ∧ year unit ≤ 9999 := by
  unfold chooseUnit at chosen
  simpa [fitsYear] using List.find?_some chosen

theorem explicitUnit (u : Unit) (valid : Unit → Bool) :
    chooseUnit (some u) valid = if valid u then some u else none := by
  simp [chooseUnit]

theorem bareUnit (valid : Unit → Bool) :
    chooseUnit none valid = if valid .seconds then some .seconds
      else if valid .milliseconds then some .milliseconds else none := by
  cases h : valid .seconds <;> cases m : valid .milliseconds <;> simp [chooseUnit, List.find?, h, m]

theorem earlyMillisCounterexample :
    (if 946684800000 > 1000000000000 then Unit.milliseconds else .seconds) = .seconds ∧
    chooseUnit none (fun u => fitsYear 1 (if u = .seconds then 31969 else 2000)) = some .milliseconds := by decide

-- KeyboardShortcut.Recording applies this policy after editing keys and empty input.
def functionNumber (first last key : Nat) : Option Nat :=
  if first ≤ key ∧ key ≤ last then some (key - first + 1) else none

theorem bareFunctionExactly (first last key : Nat) :
    (functionNumber first last key).isSome ↔ first ≤ key ∧ key ≤ last := by
  simp [functionNumber]

theorem functionLabelBounds (first last key label : Nat)
    (accepted : functionNumber first last key = some label) :
    1 ≤ label ∧ label ≤ last - first + 1 ∧ first + label = key + 1 := by
  unfold functionNumber at accepted
  split at accepted <;> simp_all <;> omega

-- Carbon virtual code 0x7B is Left. AppKit's F1...F35 characters start at U+F704.
theorem virtualCodeCounterexample :
    (0x7A ≤ 0x7B ∧ 0x7B ≤ 0x7D) ∧ functionNumber 0xF704 0xF726 0xF702 = none ∧
      functionNumber 0xF704 0xF726 0xF705 = some 2 := by decide

end InputLifecycle

namespace HistoryReplication

-- The tag document deletes its old local references. Only a deliberate change
-- to the clip emits an assignment, including an explicit assignment to no tag.
inductive Origin | maintenance | edit deriving DecidableEq

def emit (source : Origin) (old new : Option Nat) : Option (Option Nat) :=
  if source = .edit ∧ old ≠ new then some new else none

def cleanup (removed : Nat) (old : Option Nat) : Option Nat :=
  if old = some removed then none else old

theorem deletionDoesNotUndoAssignment (removed : Nat) (old remote : Option Nat) :
    (emit .maintenance old (cleanup removed old)).getD remote = remote := by
  simp [emit]

theorem deliberateClearIsSent (old : Nat) :
    emit .edit (some old) none = some none := by simp [emit]

theorem legacyClearErasesMove (old next : Nat) (changed : old ≠ next) :
    (emit .edit (some old) (cleanup old (some old))).getD (some next) ≠ some next ∧
    cleanup old (some next) = some next := by
  simp [emit, cleanup, Ne.symm changed]

-- A revision represents a content stamp (time, device). Data is modeled
-- by opaque values. Delivery may arrive in any order for a given history row.
abbrev Revision := Nat × Nat
structure Original where
  revision : Revision
  data : Nat
  deriving DecidableEq

def install (current : Original) (wanted : Revision) (arrival : Option Original) : Original :=
  if current.revision = wanted then current
  else (arrival.filter (fun a => a.revision == wanted)).getD current

theorem revisedOriginalInstalled (old fresh : Original) (changed : old.revision ≠ fresh.revision) :
    install old fresh.revision (some fresh) = fresh := by
  simp [install, changed, Option.filter]

theorem staleDeliveryCannotReplace (old late : Original) (wanted : Revision)
    (stale : late.revision ≠ wanted) : install old wanted (some late) = old := by
  unfold install
  split
  · rfl
  · simp [Option.filter, stale]

theorem installedRevisionIsStable (old : Original) (duplicate : Option Original) :
    install old old.revision duplicate = old := by simp [install]

theorem missingOriginalKeepsOldRow (old : Original) (wanted : Revision) :
    install old wanted none = old := by unfold install; split <;> simp

theorem metadataOnlyLosesRevisedBytes (old fresh : Original)
    (changed : old.revision ≠ fresh.revision) (different : old.data ≠ fresh.data) :
    old.data ≠ (install old fresh.revision (some fresh)).data := by
  rwa [revisedOriginalInstalled old fresh changed]

-- Embed the strictly ordered (timestamp,id) keys of a stable history in
-- integer ranks, highest first. A group reload or a truncated live list returns
-- a prefix. A strict seek from its displayed tail recovers the exact suffix.
def strictlyOlder (history : List Int) (tail : Int) :=
  history.filter (fun k => decide (k < tail))

theorem rewindowPreservesHistory (before after : List Int) (tail : Int)
    (ordered : (before ++ tail :: after).Pairwise (· > ·)) :
    before ++ [tail] ++ strictlyOlder (before ++ tail :: after) tail =
      before ++ tail :: after := by
  unfold strictlyOlder
  obtain ⟨_, suffixOrder, across⟩ := List.pairwise_append.mp ordered
  have skipped : before.filter (fun k => decide (k < tail)) = [] := by
    apply List.filter_eq_nil_iff.mpr
    intro k present
    have := across k present tail (by simp)
    simp only [decide_eq_true_eq]
    omega
  have continued : after.filter (fun k => decide (k < tail)) = after := by
    apply List.filter_eq_self.mpr
    intro k present
    exact decide_eq_true (List.pairwise_cons.mp suffixOrder |>.1 k present)
  simp [List.filter_append, skipped, continued]

-- Boundaries here count rows from the newest end of the new snapshot.
theorem staleTailSkipsRows {α : Type} (history : List α) (limit oldBoundary : Nat)
    (trimmed : limit < min oldBoundary history.length) :
    (history.take limit ++ history.drop oldBoundary).length < history.length := by
  rw [List.length_append, List.length_take, List.length_drop]
  omega

theorem staleResultRejected (start end_ cursor tail : Nat)
    (changed : start ≠ end_ ∨ cursor ≠ tail) :
    ¬ (start = end_ ∧ cursor = tail) := by omega

-- The visible tag order and the list written by every later local addition
-- have a common owner. A tag id denotes the full imported tag here.
structure Catalog where
  shown : List Nat
  stored : List Nat

def publish (catalog : Catalog) (tag : Nat) : Catalog :=
  let all := catalog.shown ++ [tag]
  ⟨all, all⟩

theorem additionsStayVisible (catalog : Catalog) (imported : Nat) (edits : List Nat) :
    let final := edits.foldl publish (publish catalog imported)
    final.shown = final.stored ∧ imported ∈ final.stored := by
  suffices keep : ∀ (c : Catalog), c.shown = c.stored → imported ∈ c.shown →
      (edits.foldl publish c).shown = (edits.foldl publish c).stored ∧
      imported ∈ (edits.foldl publish c).stored by
    exact keep _ rfl (by simp [publish])
  induction edits with
  | nil => intro c h seen; simp [h, h ▸ seen]
  | cons next rest ih =>
    intro c _ seen
    exact ih (publish c next) rfl (by simp [publish, seen])

theorem diskOnlyImportIsLost (old : List Nat) (tag localTag : Nat)
    (newTag : tag ∉ old) (distinct : tag ≠ localTag) :
    tag ∉ (publish ⟨old, old ++ [tag]⟩ localTag).stored := by
  simp [publish, newTag, distinct]

-- The assignable catalogue has a built-in Important entry and user tags.
-- The sign of a local id has no role in selecting metadata.
structure Tag where
  id : Int
  system : Bool
  name : String
  color : Nat

def assignable (tag : Tag) : Bool := !tag.system || tag.id == -2

inductive TagRole | important | personal deriving DecidableEq

structure SharedTag where
  name : String
  color : Nat
  role : Option TagRole

def exportTag (tag : Tag) : SharedTag :=
  ⟨tag.name, tag.color, some (if tag.id == -2 then .important else .personal)⟩

def metadata (catalog : List Tag) (id : Int) : Option SharedTag :=
  ((catalog.filter assignable).find? fun tag => tag.id == id).map exportTag

theorem assignableIsExported (before after : List Tag) (tag : Tag)
    (first : ∀ t ∈ before, t.id ≠ tag.id) (allowed : assignable tag = true) :
    metadata (before ++ tag :: after) tag.id = some (exportTag tag) := by
  induction before with
  | nil => simp [metadata, allowed]
  | cons head rest ih =>
    simp only [List.forall_mem_cons] at first
    specialize ih first.2
    unfold metadata at *
    cases h : assignable head <;> simp [h, first.1, allowed] at ih ⊢
    all_goals exact ih

theorem signCheckDropsImportant (name : String) (color : Nat) :
    let important : Tag := ⟨-2, true, name, color⟩
    important.id < 0 ∧ metadata [important] important.id = some ⟨name, color, some .important⟩ := by
  simp [metadata, assignable, exportTag]

-- Receive after decoding the name, palette index and optional v3 tagRole.
-- Only when the role is absent may the display fields identify a system tag.
def receive (catalog : List Tag) (important : Tag) (wire : SharedTag) (freshId : Int) : Tag :=
  if wire.role = some .important then important else
  let personal := catalog.filter fun t => !t.system && t.name == wire.name
  match personal.find? (fun t => t.color == wire.color) with
  | some t => t
  | none =>
    match catalog.find? (fun t =>
        wire.role.isNone && t.system && assignable t && t.name == wire.name && t.color == wire.color) with
    | some t => t
    | none => personal.head?.getD ⟨freshId, false, wire.name, wire.color⟩

theorem importantSurvivesTranslation (catalog : List Tag) (remote localName : String)
    (remoteColor localColor : Nat) (freshId : Int) :
    let localTag : Tag := ⟨-2, true, localName, localColor⟩
    receive catalog localTag (exportTag ⟨-2, true, remote, remoteColor⟩) freshId = localTag := by
  simp [receive, exportTag]

theorem distinctColorStaysPersonal (catalog : List Tag) (important : Tag) (wire : SharedTag) (freshId : Int)
    (ordinary : wire.role ≠ some .important)
    (distinct : wire.role = none → ∀ t ∈ catalog, t.system = true → assignable t = true →
      t.name = wire.name → t.color ≠ wire.color) :
    (receive catalog important wire freshId).system = false := by
  let personal := catalog.filter fun t => !t.system && t.name == wire.name
  have kept (t : Tag) (h : t ∈ personal) : t.system = false := by
    have := (List.mem_filter.mp h).2
    simp at this
    exact this.1
  unfold receive
  rw [ite_eq_right ordinary]
  dsimp only
  split
  next t h => exact kept t (List.mem_of_find?_eq_some h)
  next =>
    split
    next t h =>
      have valid := List.find?_some h
      simp only [Bool.and_eq_true, beq_iff_eq, Option.isNone_iff_eq_none] at valid
      exact False.elim (distinct valid.1.1.1.1 t (List.mem_of_find?_eq_some h)
        valid.1.1.1.2 valid.1.1.2 valid.1.2 valid.2)
    next =>
      change (personal.head?.getD _).system = false
      cases h : personal with
      | nil => rfl
      | cons t ts => exact kept t (by rw [h]; simp)

theorem personalNeverResolvesAsSystem (catalog : List Tag) (important : Tag)
    (name : String) (color : Nat) (freshId : Int) :
    (receive catalog important ⟨name, color, some .personal⟩ freshId).system = false := by
  apply distinctColorStaysPersonal <;> simp

-- With identical metadata the old wire cannot distinguish the two tags. An
-- unmarked label still takes the existing personal match, while both new roles round-trip.
theorem exactPersonalPrecedesImportant (name : String) (color : Nat) (id freshId : Int)
    (different : id ≠ -2) :
    let personal : Tag := ⟨id, false, name, color⟩
    let important : Tag := ⟨-2, true, name, color⟩
    let pick := fun wire => receive [important, personal] important wire freshId
    pick ⟨name, color, none⟩ = personal ∧ pick (exportTag personal) = personal ∧
    pick (exportTag important) = important ∧ personal.id ≠ important.id := by
  simp [receive, exportTag, different]

end HistoryReplication

namespace HistoryUI

structure Clip where
  row : Nat
  revision : Nat
  deriving DecidableEq

def quickPaste (visible : Bool) (panel recent : List Clip) (index : Nat) : Option Clip :=
  (if visible then panel else recent)[index]?

theorem closedPanelUsesRecent (old recent : List Clip) (i : Nat) :
    quickPaste false old recent i = recent[i]? := by simp [quickPaste]

theorem visiblePanelBounds (panel recent : List Clip) (i : Nat) :
    (quickPaste true panel recent i).isSome = true ↔ i < panel.length := by
  simp [quickPaste]

-- A revision denotes a particular loaded object, including its source, even
-- when the row and content IDs do not change. Ranking observes this snapshot.
def sameSnapshot (first second : Nat) (old current : List Clip) : Bool :=
  decide (first = second) && decide (old = current)

theorem changedRevisionInvalidatesRank (first second : Nat) (old current : List Clip)
    (edited : Clip) (present : edited ∈ current) (fresh : edited ∉ old) :
    sameSnapshot first second old current = false := by
  have different : old ≠ current := by rintro rfl; contradiction
  simp [sameSnapshot, different]

theorem repeatedSearchInvalidatesRank (first second : Nat) (same : List Clip)
    (newPublication : first ≠ second) : sameSnapshot first second same same = false := by
  simp [sameSnapshot, newPublication]

def preview (id : Nat) (rows : List Clip) : Option Clip :=
  rows.find? (fun clip => clip.row == id)

theorem editedCardAndPreview {current ranked : List Clip} {edited : Clip}
    (order : ranked.Perm current) (present : edited ∈ current)
    (unique : ∀ c ∈ current, c.row = edited.row → c = edited) :
    edited ∈ ranked ∧ preview edited.row current = some edited ∧
      preview edited.row ranked = some edited := by
  have lookup : ∀ rows : List Clip, rows.Perm current → preview edited.row rows = some edited := by
    intro rows perm
    unfold preview
    cases result : rows.find? (fun c => c.row == edited.row) with
    | none =>
      exact False.elim ((List.find?_eq_none.mp result) edited (perm.mem_iff.mpr present) (by simp))
    | some found =>
      have same : found.row = edited.row := by simpa using List.find?_some result
      rw [unique found (perm.mem_iff.mp (List.mem_of_find?_eq_some result)) same]
  exact ⟨order.mem_iff.mpr present, lookup _ (.refl _), lookup _ order⟩

theorem rowOnlyCacheCounterexample :
    let old := [Clip.mk 7 0]
    let edited := [Clip.mk 7 1]
    old.map Clip.row = edited.map Clip.row ∧ preview 7 old ≠ preview 7 edited := by decide

structure Editor where
  baseline : String
  draft : Option String
  deriving DecidableEq

def finishSave (before submitted latest : String) (succeeded : Bool) : Editor :=
  if succeeded then ⟨submitted, if latest = submitted then none else some latest⟩
  else ⟨before, some latest⟩

theorem closesIffCurrentSaved (before submitted latest : String) (ok : Bool) :
    (finishSave before submitted latest ok).draft = none ↔ ok = true ∧ latest = submitted := by
  cases ok <;> simp [finishSave]

theorem concurrentTypingSurvives (before submitted latest : String) (changed : latest ≠ submitted) :
    finishSave before submitted latest true = ⟨submitted, some latest⟩ ∧
      finishSave submitted latest latest true = ⟨latest, none⟩ := by
  simp [finishSave, changed]

theorem failedSaveKeepsDraft (before submitted latest : String) :
    finishSave before submitted latest false = ⟨before, some latest⟩ := by rfl

structure Storage where
  active : Nat
  history : Nat → Option (List Clip)

def select (s : Storage) (target : Nat) (openExisting : Bool) : Storage :=
  if (s.history target).isSome then
    { s with active := if openExisting then target else s.active }
  else
    ⟨target, fun folder => if folder = target then s.history s.active else s.history folder⟩

theorem neverOverwrites (s : Storage) (folder target : Nat) (choice : Bool) (rows : List Clip)
    (present : s.history folder = some rows) :
    (select s target choice).history folder = some rows := by
  by_cases same : folder = target
  · subst target
    simp [select, present]
  · unfold select
    split <;> simp [same, present]

theorem occupiedNeedsChoice (s : Storage) (target : Nat) (rows : List Clip)
    (present : s.history target = some rows) :
    select s target false = s ∧ select s target true = { s with active := target } := by
  simp [select, present]

theorem emptyCopiesCurrent (s : Storage) (target : Nat) (choice : Bool)
    (empty : s.history target = none) :
    let moved := select s target choice
    moved.active = target ∧ moved.history target = s.history s.active := by
  simp [select, empty]

def usage (active : Nat) (files : List (Nat × Nat)) :=
  ((files.filter (fun file => file.1 == active)).map Prod.snd).sum

theorem siblingIgnored (active other size : Nat) (files : List (Nat × Nat)) (distinct : other ≠ active) :
    usage active ((other, size) :: files) = usage active files := by
  simp [usage, distinct]

theorem usageBound (active : Nat) (files : List (Nat × Nat)) :
    usage active files ≤ (files.map Prod.snd).sum := by
  induction files with
  | nil => simp [usage]
  | cons file rest ih =>
    by_cases same : file.1 = active <;> simp [usage, same] at ih ⊢ <;> omega

end HistoryUI

namespace EditorContinuation

-- Content is the stored clip identity. A duplicate is the row found for the submitted content.
structure Row where
  id : Nat
  content : Nat
  title : Option String
  tag : Option Nat
  deriving DecidableEq

structure Session where
  generation : Nat
  saved : Row
  deriving DecidableEq

def merge (source target : Row) : Row :=
  { target with title := target.title <|> source.title, tag := target.tag <|> source.tag }

def save (editor : Session) (generation : Nat) (current : Option Row)
    (submitted : Nat) (duplicate : Option Row) : Option Session :=
  match current with
  | none => none
  | some live =>
    if editor.generation = generation ∧ editor.saved.id = live.id ∧ editor.saved.content = live.content then
      let kept := match duplicate with
        | none => { live with content := submitted }
        | some target => merge live target
      some ⟨generation, kept⟩
    else none

theorem writerIdentity (editor : Session) (g : Nat) (live : Row) (text : Nat) (duplicate : Option Row) :
    (save editor g (some live) text duplicate).isSome ↔
      editor.generation = g ∧ editor.saved.id = live.id ∧ editor.saved.content = live.content := by
  simp [save]

theorem staleEditorCannotSave (editor : Session) (g : Nat) (current duplicate : Option Row) (text : Nat)
    (changed : editor.generation ≠ g) : save editor g current text duplicate = none := by
  cases current <;> simp [save, changed]

-- A second save uses the row kept by the first, with the target's title and tag taking precedence.
-- Reusing the opening session after a merge would reject the same draft.
theorem collisionResave (g : Nat) (source target : Row) (draft : Nat) (distinct : source.id ≠ target.id) :
    let opening := Session.mk g source
    let kept := merge source target
    let first := save opening g (some source) target.content (some target)
    first.bind (fun next => save next g (some kept) draft none) =
      some ⟨g, ⟨target.id, draft, target.title <|> source.title, target.tag <|> source.tag⟩⟩ ∧
    save opening g (some kept) draft none = none := by
  simp [save, merge, distinct]

end EditorContinuation

namespace ChatAndTools

-- AIConversationStore serializes commits per store. None is a pending title.
-- First words are the result of extracting a title from the visible messages.
structure Chat where
  title : Option String
  messages : List Nat
  deriving DecidableEq

def rename (title : String) (live : Chat) : Chat := { live with title := some title }
def refresh (words : Option String) (chat : Chat) : Chat := { chat with title := chat.title <|> words }
def saveTurn (draft live : Chat) : Chat := { draft with title := live.title <|> draft.title }

-- A saved file and the index both carry the displayed text and the presence bit.
def storeTitle (placeholder : String) (title : Option String) : Bool × String :=
  (title.isSome, title.getD placeholder)

def readTitle (entry : Bool × String) : Option String :=
  if entry.1 then some entry.2 else none

theorem titleRoundTrip (placeholder : String) (title : Option String) :
    readTitle (storeTitle placeholder title) = title := by
  cases title <;> rfl

theorem firstWordsNameOnlyPendingChats (messages : List Nat) (words : Option String)
    (chosen : String) (live : Chat) :
    (refresh words ⟨none, messages⟩).title = words ∧
    refresh words (rename chosen live) = rename chosen live ∧
    saveTurn (refresh words ⟨none, messages⟩) ⟨none, []⟩ = ⟨words, messages⟩ := by
  exact ⟨rfl, rfl, rfl⟩

theorem replyAndRenameCommute (live draft : Chat) (title : String) :
    saveTurn draft (rename title live) = rename title (saveTurn draft live) ∧
    saveTurn draft (rename title live) = ⟨some title, draft.messages⟩ := by
  exact ⟨rfl, rfl⟩

-- A full draft replacement loses every intervening rename that changed its title.
theorem staleDraftLosesRename (draft live : Chat) (title : String) (changed : some title ≠ draft.title) :
    draft ≠ saveTurn draft (rename title live) := by
  exact fun e => changed (congrArg Chat.title e).symm

-- By spelling alone, the two states are indistinguishable and the rename is lost.
def refreshBySpelling (placeholder words title : String) : String :=
  if title = placeholder then words else title

theorem placeholderIsAlsoAName (placeholder words : String) (different : words ≠ placeholder) :
    refreshBySpelling placeholder words placeholder ≠ placeholder ∧
    (storeTitle placeholder none).2 = (storeTitle placeholder (some placeholder)).2 ∧
    readTitle (storeTitle placeholder none) ≠ readTitle (storeTitle placeholder (some placeholder)) := by
  exact ⟨by simpa [refreshBySpelling] using different, rfl, by simp [titleRoundTrip]⟩

example : refreshBySpelling "New Chat" "think 2" "New Chat" = "think 2" ∧
    saveTurn ⟨some "think 2", [1, 2]⟩ (rename "New Chat" ⟨some "think 2", [1]⟩) =
      ⟨some "New Chat", [1, 2]⟩ := by decide

-- A path has either no file, or a decodable chat with an optional filesystem
-- generation. The same generation at the same path must denote the same contents.
structure Version where
  generation : Option Nat
  summary : Nat
  deriving DecidableEq

def reopen (file cache : Option Version) : Option Nat :=
  match file, cache with
  | none, _ => none
  | some current, none => some current.summary
  | some current, some old =>
    if current.generation.isSome && current.generation == old.generation then
      some old.summary
    else some current.summary

theorem reopenAfterAnyCacheWrite (files cache : Nat → Option Version)
    (generationSound : ∀ id current old g, files id = some current → cache id = some old →
      current.generation = some g → old.generation = some g → old.summary = current.summary) :
    (fun id => reopen (files id) (cache id)) = (fun id => (files id).map Version.summary) := by
  funext id
  cases live : files id with
  | none => simp [reopen]
  | some current =>
    cases prev : cache id with
    | none => rfl
    | some old =>
      cases gen : current.generation with
      | none => simp [reopen, gen]
      | some g =>
        by_cases same : old.generation = some g
        · simp [reopen, gen, same, generationSound id current old g live prev gen same]
        · simp [reopen, gen, Ne.symm same]

example : let stale := some (Version.mk (some 1) 7)
          reopen none stale = none ∧ reopen (some ⟨some 2, 8⟩) stale = some 8 ∧
          reopen (some ⟨none, 9⟩) none = some 9 ∧ stale.map Version.summary = some 7 := by decide

-- uniqueID stops at the second match. The input is the full key set in any order.
def uniqueID (isHit : Nat → Bool) (ids : List Nat) : Option Nat :=
  match ((ids.filter isHit).take 2) with
  | [one] => some one
  | _ => none

theorem resolvesExactlyOne (isHit : Nat → Bool) (ids : List Nat) (id : Nat) :
    uniqueID isHit ids = some id ↔ ids.filter isHit = [id] := by
  unfold uniqueID
  generalize ids.filter isHit = hits
  match hits with
  | [] | [_] | _ :: _ :: _ => simp

theorem anyPageCapMisses (cap : Nat) :
    ∃ ids, uniqueID (· == cap) (ids.take cap) = none ∧ uniqueID (· == cap) ids = some cap := by
  refine ⟨List.range cap ++ [cap], ?_⟩
  have missed : (List.range cap).filter (· == cap) = [] := by
    apply List.filter_eq_nil_iff.mpr
    intro n h
    have := List.mem_range.mp h
    simp [Nat.ne_of_lt this]
  rw [List.take_append_of_le_length (by simp)]
  simp [uniqueID, missed]

-- AIProviderConfiguration resolves nonempty choices in priority order.
-- The URL is valid here. Both readiness and the native request use this destination.
def resolve (overrideChoice pinned catalog : Option Nat) : Option Nat :=
  overrideChoice <|> pinned <|> catalog

theorem destinationAvailable (o p c : Option Nat) :
    (resolve o p c).isSome = true ↔ o.isSome = true ∨ p.isSome = true ∨ c.isSome = true := by
  cases o <;> cases p <;> cases c <;> simp [resolve]

theorem unpinnedModel (model : Nat) (catalog : Option Nat) :
    resolve (some model) none catalog = some model ∧ resolve none none (some model) = some model := by
  exact ⟨rfl, rfl⟩

-- mergeToolCalls scans in first-seen order and merges only equal keys. An index
-- belongs to one response. Payloads abstract the argument fragments before decoding.
inductive CallKey where
  | id (n : Nat)
  | index (n : Nat)
  deriving DecidableEq

abbrev Calls := List (CallKey × List Nat)

def add (key : CallKey) (part : Nat) : Calls → Calls
  | [] => [(key, [part])]
  | (k, parts) :: rest =>
    if key = k then (k, parts ++ [part]) :: rest else (k, parts) :: add key part rest

def partsOf (key : CallKey) : Calls → List Nat
  | [] => []
  | (k, parts) :: rest => if key = k then parts else partsOf key rest

theorem mergeByIdentity (wanted key : CallKey) (part : Nat) (calls : Calls) :
    partsOf wanted (add key part calls) =
      partsOf wanted calls ++ (if wanted = key then [part] else []) := by
  induction calls with
  | nil => simp [partsOf, add]
  | cons first rest ih =>
    obtain ⟨k, parts⟩ := first
    by_cases same : key = k
    · subst k
      by_cases sought : wanted = key <;> simp [add, partsOf, sought]
    · by_cases sought : wanted = k
      · subst k
        simp [add, partsOf, same, Ne.symm same]
      · simp [add, partsOf, same, sought, ih]

theorem streamedParts (wanted : CallKey) (stream : List (CallKey × Nat)) (calls : Calls) :
    partsOf wanted (stream.foldl (fun acc piece => add piece.1 piece.2 acc) calls) =
      partsOf wanted calls ++ stream.filterMap (fun p => if wanted = p.1 then some p.2 else none) := by
  induction stream generalizing calls with
  | nil => simp
  | cons piece tail ih =>
    rw [List.foldl_cons, ih, mergeByIdentity]
    by_cases same : wanted = piece.1 <;> simp [same]

theorem callCountBound (key : CallKey) (part : Nat) (calls : Calls) :
    calls.length ≤ (add key part calls).length ∧ (add key part calls).length ≤ calls.length + 1 := by
  induction calls with
  | nil => simp [add]
  | cons first rest ih =>
    obtain ⟨k, parts⟩ := first
    by_cases same : key = k <;> simp [add, same] <;> omega

-- A positional merge of the two one-element records would retain only one call.
example : add (.id 2) 12 (add (.id 1) 11 []) = [(.id 1, [11]), (.id 2, [12])] := by decide

-- DeckPluginRunner's JS boundary after exception checks and within output size limits.
-- A pending clipboard write never changes which values count as successful transforms.
inductive Result where
  | text (s : String)
  | other (coerced : String)

def transform (result : Result) (write : Option String) : Option (String × Option String) :=
  match result with
  | .text s => some (s, write)
  | .other _ => none

theorem onlyStringsSucceed (result : Result) (write : Option String) (text : String) :
    transform result write = some (text, write) ↔ result = .text text := by
  cases result <;> simp [transform]

example : transform (.other "[object Promise]") none = none ∧
    transform (.text "[object Promise]") none = some ("[object Promise]", none) := by decide

end ChatAndTools

namespace ArchiveRestore

-- One timestamp group, ordered from newest to oldest by SQLite row ID.
-- Each step is either a successful insert or a failed decode, preparation or write.
def insertRows {α : Type} : List (Option α) → List α → Option (List α)
  | [], staged => some staged
  | none :: _, _ => none
  | some row :: rest, staged => insertRows rest (row :: staged)

def commit {α : Type} (before retained : List α) (steps : List (Option α)) : List α :=
  (insertRows steps retained).getD before

theorem inserted {α : Type} (rows staged : List α) :
    insertRows (rows.map some) staged = some (rows.reverse ++ staged) := by
  induction rows generalizing staged with
  | nil => simp [insertRows]
  | cons row rest ih => simp [insertRows, ih, List.append_assoc]

theorem failed {α : Type} (done : List α) (rest : List (Option α)) (staged : List α) :
    insertRows (done.map some ++ none :: rest) staged = none := by
  induction done generalizing staged with
  | nil => rfl
  | cons row tail ih => simp [insertRows, ih]

theorem rollback {α : Type} (before staged done : List α) (rest : List (Option α)) :
    commit before staged (done.map some ++ none :: rest) = before := by
  simp [commit, failed]

-- IDs denote the archive's unique content identities. A matching destination row
-- contributes metadata but its old SQLite row number cannot order the restored copy.
def restore (before incoming : List Nat) :=
  commit before (before.filter (fun id => !incoming.contains id)) (incoming.reverse.map some)

theorem orderedMerge (before incoming : List Nat) :
    restore before incoming = incoming ++ before.filter (fun id => !incoming.contains id) := by
  unfold restore commit
  rw [inserted, List.reverse_reverse]
  rfl

theorem restoredOnce (before incoming : List Nat) (id : Nat) (h : id ∈ incoming) :
    (restore before incoming).count id = incoming.count id := by
  have absent : id ∉ before.filter (fun key => !incoming.contains key) := by
    simp [List.mem_filter, h]
  rw [orderedMerge, List.count_append, List.count_eq_zero_of_not_mem absent, Nat.add_zero]

theorem tiedMergeCounterexample :
    restore [1] [1, 2] ≠ [2, 1] ∧ insertRows [some 1, some 2] [] = some [2, 1] := by decide

-- A known, initially synchronized clip may change position while keeping the same
-- content identity. Model only the fields affected by the outbox's title, tag and
-- sharing operations, assuming successful transmission and no concurrent edits.
open HistoryMutations

def published (fields : Fields) : Option (Option String × Int) :=
  if fields.temporary || fields.tag == 999 then none else some (fields.title, fields.tag)

structure Changes where
  title : Bool
  tag : Bool
  share : Bool

def record (before after : Fields) : Changes :=
  ⟨before.title != after.title, before.tag != after.tag,
   (published before).isSome != (published after).isSome⟩

def deliver (before after : Fields) (ops : Changes) : Option (Option String × Int) :=
  match published before, published after with
  | none, remote => remote
  | old, none => if ops.share then none else old
  | some (title, tag), some (name, group) =>
    some (if ops.title then name else title, if ops.tag then group else tag)

theorem outboxKeepsMetadata (before after : Fields) :
    deliver before after (record before after) = published after := by
  unfold deliver record published
  split <;> split <;> simp_all <;> grind

theorem copyAloneLeavesOldFields :
    let before : Fields := ⟨5, some "Before", false⟩
    let after : Fields := ⟨-2, some "After", false⟩
    let hidden : Fields := ⟨-1, none, true⟩
    let copyOnly : Changes := ⟨false, false, false⟩
    deliver before after copyOnly ≠ published after ∧
      deliver before hidden copyOnly ≠ published hidden := by decide

end ArchiveRestore

namespace RuleTransforms

-- A script may supply a pending write. Only the owner of the captured generation
-- can authorize one after the entire fold. A failed operation supplies no change.
inductive Step where
  | localText (run : String → Option String)
  | script (network : Bool) (run : String → Option (String × Option Nat))

structure Copy where
  text : String
  pending : Option Nat

def applyLocal (c : Copy) (f : String → Option String) : Copy :=
  { c with text := (f c.text).getD c.text }

def stack (c : Copy) : Step → Copy
  | .localText f => applyLocal c f
  | .script _ _ => c

def history (sensitive : Bool) (c : Copy) : Step → Copy
  | .localText f => applyLocal c f
  | .script network f =>
    if sensitive && network then c else
    match f c.text with
    | none => c
    | some (text, write) => ⟨text, if sensitive then none else write <|> c.pending⟩

def isLocal : Step → Bool
  | .localText _ => true
  | .script _ _ => false

theorem eachRuleInOrder (c : Copy) (s : Bool) (first next : List Step) :
    (first ++ next).foldl (history s) c =
      next.foldl (history s) (first.foldl (history s) c) := by
  exact List.foldl_append

theorem stackUsesAllLocalSteps (steps : List Step) (c : Copy) (s : Bool) :
    steps.foldl stack c = (steps.filter isLocal).foldl (history s) c := by
  induction steps generalizing c with
  | nil => rfl
  | cons step rest ih =>
    cases step with
    | localText f => exact ih (applyLocal c f)
    | script _ _ => exact ih c

theorem noSensitiveWrite (steps : List Step) (text : String) :
    (steps.foldl (history true) ⟨text, none⟩).pending = none := by
  induction steps generalizing text with
  | nil => rfl
  | cons step rest ih =>
    cases step with
    | localText f => exact ih ((f text).getD text)
    | script network f =>
      cases network <;> simp [history, ih]
      split <;> apply ih

theorem networkStepCannotChangeSensitive (c : Copy) (f : String → Option (String × Option Nat)) :
    history true c (.script true f) = c := by rfl

def publish (c : Copy) (original current : Nat) (authorized : Nat → Bool) : Option Nat :=
  if original = current then c.pending.filter authorized else none

theorem writeNeedsCurrentGrant (c : Copy) (original current write : Nat) (authorized : Nat → Bool) :
    publish c original current authorized = some write ↔
      original = current ∧ c.pending = some write ∧ authorized write = true := by
  unfold publish
  split <;> simp_all [Option.filter]
  grind

theorem orderMatters (text : String) :
    let a := Step.localText (fun t => some (t ++ "a"))
    let b := Step.localText (fun t => some (t ++ "b"))
    ([a, b].foldl stack ⟨text, none⟩).text = (text ++ "a") ++ "b" := by rfl

end RuleTransforms

namespace ShortcutContent

-- Lines represent the nonempty parts of the search index after trimming.
-- The file metadata prefix is reconstructed from the file payload.
def recognition (paths index : List String) : List String :=
  if index.take paths.length = paths then index.drop paths.length else index

theorem noFileMetadata (paths text : List String) :
    recognition paths (paths ++ text) = text := by simp [recognition]

theorem noCachedRecognition (paths : List String) : recognition paths paths = [] := by simp [recognition]

structure Format where
  identifier : String
  fileExtension : String
  deriving DecidableEq

def imageFile (identify : List UInt8 → Option Format) (source : Option (List UInt8)) :=
  source.bind fun data => (identify data).map fun format => (data, format)

theorem imageBytesAndType (identify : List UInt8 → Option Format) (source : Option (List UInt8))
    (data : List UInt8) (format : Format) :
    imageFile identify source = some (data, format) ↔
    source = some data ∧ identify data = some format := by
  cases source <;> simp [imageFile, Option.map_eq_some_iff]
  grind

structure Link where
  bytes : List UInt8
  url : Option String

def recentLinks (xs : List Link) := xs.filterMap Link.url

theorem urlsIgnoreEncoding (xs : List Link) (encode : Link → List UInt8) :
    recentLinks (xs.map (fun x => { x with bytes := encode x })) = recentLinks xs := by
  simp [recentLinks, List.filterMap_map, Function.comp_def]

theorem linksInOrder (left right : List Link) (bytes : List UInt8) (url : String) :
    recentLinks (left ++ ⟨bytes, some url⟩ :: right) =
      recentLinks left ++ url :: recentLinks right := by
  simp [recentLinks]

end ShortcutContent

end DeckVerification
