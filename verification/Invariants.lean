import Std

set_option warningAsError true

namespace DeckVerification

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
end DeckVerification
