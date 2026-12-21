---------------------------- MODULE PersonalSync ----------------------------
(***************************************************************************)
(* Multi-device keyboard personalization CRDT sync over DeckSync:          *)
(*   - iCloud: isolated iOS-only CloudKit zone `Keyboard-<keyID>` sealed   *)
(*     with `Sealer.Purpose.keyboard` (`Sealer.keyboardName(of:)`),        *)
(*     leaving all production Mac zones (`Vault`/`Documents`/`Blobs`/      *)
(*     `Relay`) untouched.                                                 *)
(*   - Nearby: direct peer-to-peer delivery via `NearbyLink.sendKeyboard`  *)
(*     / `NearbyMessage.keyboard` (wire tag 26) over LAN/AWDL and BLE.     *)
(*                                                                         *)
(* State is a product join-semilattice:                                    *)
(*   - `barrier`: globally monotonic `EpochStamp = (epoch, stamp)` Clear-  *)
(*     All barrier. Incrementing `epoch` annihilates pre-ClearAll writes   *)
(*     unconditionally, even from offline devices with skewed wall clocks. *)
(*   - `own[d]` / `cache[d][p]`: single-writer per-device shard ordered by *)
(*     `(epoch, seq)`, holding bounded phrase/rejection slots (`<= Cap`)   *)
(*     and per-entry Forget tombstones.                                    *)
(*                                                                         *)
(* Positive and negative counts are summed across surviving device slots,  *)
(* matching the fixed-point Q16.16 exponential-decay semigroup algebra.    *)
(***************************************************************************)
EXTENDS Integers, FiniteSets, TLC

CONSTANTS
    Devices,        \* e.g. {d1, d2} or {d1, d2, d3}
    Entries,        \* e.g. {e1, e2}
    MaxOps,         \* bound on user actions
    Cap,            \* max live slots per device shard (e.g. 1 forces eviction)
    MaxReplays,     \* bound on adversarial rollback / stale deliveries
    Cloud,          \* TRUE: iCloud Documents-<keyID> zone active
    Nearby,         \* TRUE: direct LAN/AWDL/BLE peer exchange active
    Bug             \* "none", or one of 5 deliberate protocol bugs

VARIABLES
    clock,              \* monotonic abstract HLC counter
    barrier,            \* barrier[d]: device d's Clear-All EpochStamp
    seenEpoch,          \* ghost: true Clear-All epoch observed by device d
    own,                \* own[d]: device d's authoritative single-writer shard
    cache,              \* cache[d][p]: device d's cached shard of device p
    cloudBarrier,       \* current CloudKit barrier record
    cloudBarrierEpoch,  \* ghost: true Clear-All epoch of cloudBarrier
    cloudShard,         \* cloudShard[p]: current CloudKit shard of device p
    barrierHist,        \* historical barriers published (for rollback adversary)
    shardHist,          \* shardHist[p]: historical shards of p (for rollback adversary)
    ops,                \* count of user operations
    replays,            \* count of adversarial rollback / stale deliveries
    \* Ghost truth oracles:
    truthBarrier,       \* max_lex true EpochStamp of all ClearAll actions
    truthEpoch,         \* max true ClearAll epoch ever issued
    truthLearns,        \* truthLearns[d][e]: positive learns by d on e
    truthLastLearn,     \* truthLastLearn[d][e]: true EpochStamp of d's last learn on e
    truthForget,        \* truthForget[e]: max true EpochStamp of any Forget on e
    hadEviction,        \* TRUE iff capacity eviction dropped a live slot
    hadClearOrForget    \* TRUE iff ClearAll or LocalForget ran

ghostVars == <<seenEpoch, cloudBarrierEpoch, truthBarrier, truthEpoch,
               truthLearns, truthLastLearn, truthForget, hadEviction, hadClearOrForget>>
vars == <<clock, barrier, own, cache, cloudBarrier, cloudShard,
          barrierHist, shardHist, ops, replays, ghostVars>>

------------------------------------------------------------------------------
(* Orders & join-semilattice primitives *)

Max(a, b) == IF a >= b THEN a ELSE b

ESZero == [epoch |-> 0, stamp |-> 0]

ESGt(a, b) ==
    \/ a.epoch > b.epoch
    \/ (a.epoch = b.epoch /\ a.stamp > b.stamp)

ESLeq(a, b) == ~ESGt(a, b)

ESMax(a, b) == IF ESGt(a, b) THEN a ELSE b

\* Bug "clear-no-epoch" compares wall-clock stamps only, ignoring epoch.
BarrierGt(a, b) ==
    IF Bug = "clear-no-epoch" THEN a.stamp > b.stamp ELSE ESGt(a, b)

BarrierMax(a, b) == IF BarrierGt(a, b) THEN a ELSE b

\* Single-writer shard version order: lexicographic (epoch, seq).
VerGt(a, b) ==
    \/ a.epoch > b.epoch
    \/ (a.epoch = b.epoch /\ a.seq > b.seq)

VerLeq(a, b) == ~VerGt(a, b)

EmptySlot == [posEs |-> ESZero, negEs |-> ESZero, pos |-> 0, neg |-> 0, gen |-> 0]
EmptySlots == [e \in Entries |-> EmptySlot]
EmptyTombs == [e \in Entries |-> ESZero]
EmptyShard == [epoch |-> 0, seq |-> 0, slots |-> EmptySlots, tombs |-> EmptyTombs]

SlotLive(slot) == slot.posEs # ESZero \/ slot.negEs # ESZero
LiveSlots(s) == {e \in Entries : SlotLive(s.slots[e])}
SlotStamp(slot) == ESMax(slot.posEs, slot.negEs)

SlotGt(a, b) ==
    \/ ESGt(SlotStamp(a), SlotStamp(b))
    \/ (SlotStamp(a) = SlotStamp(b) /\ a.pos > b.pos)
    \/ (SlotStamp(a) = SlotStamp(b) /\ a.pos = b.pos /\ a.neg > b.neg)

SlotMax(a, b) == IF SlotGt(a, b) THEN a ELSE b

FilterSlot(slot, b) ==
    LET keepPos == slot.posEs # ESZero /\ BarrierGt(slot.posEs, b)
        keepNeg == slot.negEs # ESZero /\ BarrierGt(slot.negEs, b)
    IN  [posEs |-> IF keepPos THEN slot.posEs ELSE ESZero,
         negEs |-> IF keepNeg THEN slot.negEs ELSE ESZero,
         pos   |-> IF keepPos THEN slot.pos ELSE 0,
         neg   |-> IF keepNeg THEN slot.neg ELSE 0,
         gen   |-> IF keepPos \/ keepNeg THEN slot.gen ELSE 0]

FilterShard(s, b) ==
    [epoch |-> s.epoch,
     seq   |-> s.seq,
     slots |-> [e \in Entries |-> FilterSlot(s.slots[e], b)],
     tombs |-> [e \in Entries |-> IF s.tombs[e] # ESZero /\ BarrierGt(s.tombs[e], b)
                                  THEN s.tombs[e] ELSE ESZero]]

\* When a higher barrier alters a device's own shard, advance its epoch and bump
\* `seq` so the wiped envelope strictly dominates any older shard on iCloud or peers.
ApplyBarrierToOwn(s, b) ==
    LET f == [FilterShard(s, b) EXCEPT !.epoch = Max(s.epoch, b.epoch)]
    IN  IF f # s THEN [f EXCEPT !.seq = s.seq + 1] ELSE s

JoinShard(cur, inc, b) ==
    IF Bug = "blind-shard-overwrite" THEN
        FilterShard(inc, b)
    ELSE IF Bug = "evict-union-drift" THEN
        LET win == IF VerGt(inc, cur) THEN inc ELSE cur
            mergedSlots == [e \in Entries |-> SlotMax(cur.slots[e], inc.slots[e])]
            mergedTombs == [e \in Entries |-> ESMax(cur.tombs[e], inc.tombs[e])]
        IN  FilterShard([win EXCEPT !.slots = mergedSlots, !.tombs = mergedTombs], b)
    ELSE
        LET win == IF VerGt(inc, cur) THEN inc
                   ELSE IF VerGt(cur, inc) THEN cur
                   ELSE [cur EXCEPT
                           !.slots = [e \in Entries |-> SlotMax(cur.slots[e], inc.slots[e])],
                           !.tombs = [e \in Entries |-> ESMax(cur.tombs[e], inc.tombs[e])]]
        IN  FilterShard(win, b)

\* Deterministic eviction victim when adding a new live entry to a full shard.
NeedsEvict(s, e) == e \notin LiveSlots(s) /\ Cardinality(LiveSlots(s)) >= Cap

Victim(s) ==
    CHOOSE v \in LiveSlots(s) :
        \A u \in LiveSlots(s) :
            \/ s.slots[v].pos < s.slots[u].pos
            \/ (s.slots[v].pos = s.slots[u].pos /\ ESLeq(SlotStamp(s.slots[v]), SlotStamp(s.slots[u])))

EvictIfNeeded(s, e) ==
    IF NeedsEvict(s, e)
    THEN [s.slots EXCEPT ![Victim(s)] = EmptySlot]
    ELSE s.slots

------------------------------------------------------------------------------
(* Effective merged lexicon view *)

RECURSIVE MaxESSet(_)
MaxESSet(S) ==
    IF S = {} THEN ESZero
    ELSE LET x == CHOOSE x \in S : TRUE
         IN  ESMax(x, MaxESSet(S \ {x}))

EffFloor(d, e) ==
    BarrierMax(barrier[d], MaxESSet({cache[d][p].tombs[e] : p \in Devices}))

VisibleOwnSlot(d, e) ==
    LET cur == own[d].slots[e]
        fl == EffFloor(d, e)
    IN  [posEs |-> IF BarrierGt(cur.posEs, fl) THEN cur.posEs ELSE ESZero,
         negEs |-> IF BarrierGt(cur.negEs, fl) THEN cur.negEs ELSE ESZero,
         pos   |-> IF BarrierGt(cur.posEs, fl) THEN cur.pos ELSE 0,
         neg   |-> IF BarrierGt(cur.negEs, fl) THEN cur.neg ELSE 0,
         gen   |-> cur.gen]

PosVisible(d, p, e) ==
    /\ cache[d][p].slots[e].pos > 0
    /\ cache[d][p].slots[e].posEs # ESZero
    /\ BarrierGt(cache[d][p].slots[e].posEs, EffFloor(d, e))

NegVisible(d, p, e) ==
    /\ cache[d][p].slots[e].neg > 0
    /\ cache[d][p].slots[e].negEs # ESZero
    /\ BarrierGt(cache[d][p].slots[e].negEs, EffFloor(d, e))

EntryAlive(d, e) == \E p \in Devices : PosVisible(d, p, e)

RECURSIVE SumPos(_, _, _)
SumPos(d, e, S) ==
    IF S = {} THEN 0
    ELSE LET p == CHOOSE p \in S : TRUE
         IN  cache[d][p].slots[e].pos + SumPos(d, e, S \ {p})

RECURSIVE SumNeg(_, _, _)
SumNeg(d, e, S) ==
    IF S = {} THEN 0
    ELSE LET p == CHOOSE p \in S : TRUE
         IN  cache[d][p].slots[e].neg + SumNeg(d, e, S \ {p})

TotalPos(d, e) ==
    LET surviving == {p \in Devices : PosVisible(d, p, e)}
    IN  IF surviving = {} THEN 0
        ELSE IF Bug = "lww-count" THEN
            LET winner == CHOOSE p \in surviving :
                    \A q \in surviving : ESLeq(cache[d][q].slots[e].posEs, cache[d][p].slots[e].posEs)
            IN  cache[d][winner].slots[e].pos
        ELSE SumPos(d, e, surviving)

TotalNeg(d, e) ==
    SumNeg(d, e, {p \in Devices : NegVisible(d, p, e)})

EffectiveView(d) ==
    [e \in Entries |-> [pos |-> TotalPos(d, e), neg |-> TotalNeg(d, e)]]

RECURSIVE SumTruthLearns(_, _)
SumTruthLearns(e, S) ==
    IF S = {} THEN 0
    ELSE LET d == CHOOSE d \in S : TRUE
         IN  truthLearns[d][e] + SumTruthLearns(e, S \ {d})

------------------------------------------------------------------------------
EmptyTruthLearns == [d \in Devices |-> [e \in Entries |-> 0]]
EmptyShardHist == [p \in Devices |-> {}]

Init ==
    /\ clock = 0
    /\ barrier = [d \in Devices |-> ESZero]
    /\ seenEpoch = [d \in Devices |-> 0]
    /\ own = [d \in Devices |-> EmptyShard]
    /\ cache = [d \in Devices |-> [p \in Devices |-> EmptyShard]]
    /\ cloudBarrier = ESZero
    /\ cloudBarrierEpoch = 0
    /\ cloudShard = [p \in Devices |-> EmptyShard]
    /\ barrierHist = {}
    /\ shardHist = EmptyShardHist
    /\ ops = 0
    /\ replays = 0
    /\ truthBarrier = ESZero
    /\ truthEpoch = 0
    /\ truthLearns = EmptyTruthLearns
    /\ truthLastLearn = [d \in Devices |-> [e \in Entries |-> ESZero]]
    /\ truthForget = [e \in Entries |-> ESZero]
    /\ hadEviction = FALSE
    /\ hadClearOrForget = FALSE

------------------------------------------------------------------------------
(* Local user actions *)

LocalLearn(d, e) ==
    /\ ops < MaxOps
    /\ seenEpoch[d] = truthEpoch
    /\ LET newStamp == clock + 1
           es == [epoch |-> barrier[d].epoch, stamp |-> newStamp]
           cur == VisibleOwnSlot(d, e)
           evicted == NeedsEvict(own[d], e)
           nextEvicted == hadEviction \/ evicted
           baseSlots == EvictIfNeeded(own[d], e)
           nextSlot == [cur EXCEPT !.posEs = es, !.pos = @ + 1, !.gen = seenEpoch[d]]
           newOwn == [own[d] EXCEPT !.seq = @ + 1, !.slots = [baseSlots EXCEPT ![e] = nextSlot]]
       IN  /\ clock' = newStamp
           /\ ops' = ops + 1
           /\ own' = [own EXCEPT ![d] = newOwn]
           /\ cache' = [cache EXCEPT ![d][d] = newOwn]
           /\ truthLearns' = IF nextEvicted \/ hadClearOrForget THEN EmptyTruthLearns
                             ELSE [truthLearns EXCEPT ![d][e] = @ + 1]
           /\ truthLastLearn' = [truthLastLearn EXCEPT ![d][e] = [epoch |-> seenEpoch[d], stamp |-> newStamp]]
           /\ hadEviction' = nextEvicted
           /\ UNCHANGED <<barrier, seenEpoch, cloudBarrier, cloudBarrierEpoch, cloudShard,
                          barrierHist, shardHist, replays, truthBarrier, truthEpoch,
                          truthForget, hadClearOrForget>>

LocalReject(d, e) ==
    /\ ops < MaxOps
    /\ LET newStamp == clock + 1
           es == [epoch |-> barrier[d].epoch, stamp |-> newStamp]
           cur == VisibleOwnSlot(d, e)
           evicted == NeedsEvict(own[d], e)
           nextEvicted == hadEviction \/ evicted
           baseSlots == EvictIfNeeded(own[d], e)
           nextSlot == [cur EXCEPT !.negEs = es, !.neg = @ + 1, !.gen = seenEpoch[d]]
           newOwn == [own[d] EXCEPT !.seq = @ + 1, !.slots = [baseSlots EXCEPT ![e] = nextSlot]]
       IN  /\ clock' = newStamp
           /\ ops' = ops + 1
           /\ own' = [own EXCEPT ![d] = newOwn]
           /\ cache' = [cache EXCEPT ![d][d] = newOwn]
           /\ truthLearns' = IF nextEvicted \/ hadClearOrForget THEN EmptyTruthLearns ELSE truthLearns
           /\ hadEviction' = nextEvicted
           /\ UNCHANGED <<barrier, seenEpoch, cloudBarrier, cloudBarrierEpoch, cloudShard,
                          barrierHist, shardHist, replays, truthBarrier, truthEpoch,
                          truthLastLearn, truthForget, hadClearOrForget>>

LocalForget(d, e) ==
    /\ ops < MaxOps
    /\ EntryAlive(d, e)
    /\ LET newStamp == clock + 1
           es == [epoch |-> barrier[d].epoch, stamp |-> newStamp]
           trueES == [epoch |-> seenEpoch[d], stamp |-> newStamp]
           newTombs == IF Bug = "forget-no-floor" THEN own[d].tombs
                       ELSE [own[d].tombs EXCEPT ![e] = ESMax(@, es)]
           newOwn == [own[d] EXCEPT !.seq = @ + 1, !.slots[e] = EmptySlot, !.tombs = newTombs]
       IN  /\ clock' = newStamp
           /\ ops' = ops + 1
           /\ own' = [own EXCEPT ![d] = newOwn]
           /\ cache' = [cache EXCEPT ![d][d] = newOwn]
           /\ truthLearns' = EmptyTruthLearns
           /\ truthForget' = [truthForget EXCEPT ![e] = ESMax(@, trueES)]
           /\ hadClearOrForget' = TRUE
           /\ UNCHANGED <<barrier, seenEpoch, cloudBarrier, cloudBarrierEpoch, cloudShard,
                          barrierHist, shardHist, replays, truthBarrier, truthEpoch,
                          truthLastLearn, hadEviction>>

ClearAll(d) ==
    /\ ops < MaxOps
    /\ LET newStamp == clock + 1
           newTrueEpoch == seenEpoch[d] + 1
           newB == IF Bug = "clear-no-epoch"
                   THEN [epoch |-> 0, stamp |-> newStamp]
                   ELSE [epoch |-> barrier[d].epoch + 1, stamp |-> newStamp]
           trueB == [epoch |-> newTrueEpoch, stamp |-> newStamp]
           newOwn == [epoch |-> newB.epoch, seq |-> own[d].seq + 1,
                      slots |-> EmptySlots, tombs |-> EmptyTombs]
       IN  /\ clock' = newStamp
           /\ ops' = ops + 1
           /\ barrier' = [barrier EXCEPT ![d] = newB]
           /\ seenEpoch' = [seenEpoch EXCEPT ![d] = newTrueEpoch]
           /\ own' = [own EXCEPT ![d] = newOwn]
           /\ cache' = [cache EXCEPT ![d] = [p \in Devices |->
                            IF p = d THEN newOwn ELSE FilterShard(cache[d][p], newB)]]
           /\ truthBarrier' = ESMax(truthBarrier, trueB)
           /\ truthEpoch' = Max(truthEpoch, newTrueEpoch)
           /\ truthLearns' = EmptyTruthLearns
           /\ hadClearOrForget' = TRUE
           /\ UNCHANGED <<cloudBarrier, cloudBarrierEpoch, cloudShard, barrierHist, shardHist,
                          replays, truthLastLearn, truthForget, hadEviction>>

\* Offline device whose clock is skewed ahead of `truthBarrier.stamp` learns
\* before observing the latest ClearAll.
OfflineSkewedLearn(d, e) ==
    /\ ops < MaxOps
    /\ seenEpoch[d] < truthEpoch
    /\ LET newStamp == Max(clock, truthBarrier.stamp) + 1
           es == [epoch |-> barrier[d].epoch, stamp |-> newStamp]
           cur == VisibleOwnSlot(d, e)
           evicted == NeedsEvict(own[d], e)
           baseSlots == EvictIfNeeded(own[d], e)
           nextSlot == [cur EXCEPT !.posEs = es, !.pos = @ + 1, !.gen = seenEpoch[d]]
           newOwn == [own[d] EXCEPT !.seq = @ + 1, !.slots = [baseSlots EXCEPT ![e] = nextSlot]]
       IN  /\ clock' = newStamp
           /\ ops' = ops + 1
           /\ own' = [own EXCEPT ![d] = newOwn]
           /\ cache' = [cache EXCEPT ![d][d] = newOwn]
           /\ truthLastLearn' = [truthLastLearn EXCEPT ![d][e] = [epoch |-> seenEpoch[d], stamp |-> newStamp]]
           /\ hadEviction' = (hadEviction \/ evicted)
           /\ UNCHANGED <<barrier, seenEpoch, cloudBarrier, cloudBarrierEpoch, cloudShard,
                          barrierHist, shardHist, replays, truthBarrier, truthEpoch,
                          truthLearns, truthForget, hadClearOrForget>>

------------------------------------------------------------------------------
(* CloudKit delivery (isolated `Keyboard-<keyID>` zone + `Sealer.Purpose.keyboard`) *)

PushBarrier(d) ==
    /\ Cloud
    /\ BarrierGt(barrier[d], cloudBarrier)
    /\ LET nextB == BarrierMax(cloudBarrier, barrier[d])
           nextTE == Max(cloudBarrierEpoch, seenEpoch[d])
       IN  /\ cloudBarrier' = nextB
           /\ cloudBarrierEpoch' = nextTE
           /\ barrierHist' = IF replays < MaxReplays
                             THEN barrierHist \cup {[b |-> nextB, te |-> nextTE]}
                             ELSE {}
           /\ UNCHANGED <<clock, barrier, seenEpoch, own, cache, cloudShard, shardHist,
                          ops, replays, truthBarrier, truthEpoch, truthLearns,
                          truthLastLearn, truthForget, hadEviction, hadClearOrForget>>

PullBarrier(d) ==
    /\ Cloud
    /\ BarrierGt(cloudBarrier, barrier[d])
    /\ LET nextB == BarrierMax(barrier[d], cloudBarrier)
           newOwn == ApplyBarrierToOwn(own[d], nextB)
       IN  /\ barrier' = [barrier EXCEPT ![d] = nextB]
           /\ seenEpoch' = [seenEpoch EXCEPT ![d] = Max(@, cloudBarrierEpoch)]
           /\ own' = [own EXCEPT ![d] = newOwn]
           /\ cache' = [cache EXCEPT ![d] = [p \in Devices |->
                            IF p = d THEN newOwn ELSE FilterShard(cache[d][p], nextB)]]
           /\ UNCHANGED <<clock, cloudBarrier, cloudBarrierEpoch, cloudShard, barrierHist,
                          shardHist, ops, replays, truthBarrier, truthEpoch, truthLearns,
                          truthLastLearn, truthForget, hadEviction, hadClearOrForget>>

PushShard(d) ==
    /\ Cloud
    /\ own[d] # cloudShard[d]
    /\ cloudShard' = [cloudShard EXCEPT ![d] = own[d]]
    /\ shardHist' = IF replays < MaxReplays
                    THEN [shardHist EXCEPT ![d] = @ \cup {own[d]}]
                    ELSE EmptyShardHist
    /\ UNCHANGED <<clock, barrier, seenEpoch, own, cache, cloudBarrier, cloudBarrierEpoch,
                   barrierHist, ops, replays, truthBarrier, truthEpoch, truthLearns,
                   truthLastLearn, truthForget, hadEviction, hadClearOrForget>>

PullShard(d, p) ==
    /\ Cloud
    /\ p # d
    /\ LET joined == JoinShard(cache[d][p], cloudShard[p], barrier[d])
       IN  /\ joined # cache[d][p]
           /\ cache' = [cache EXCEPT ![d][p] = joined]
           /\ UNCHANGED <<clock, barrier, seenEpoch, own, cloudBarrier, cloudBarrierEpoch,
                          cloudShard, barrierHist, shardHist, ops, replays, truthBarrier,
                          truthEpoch, truthLearns, truthLastLearn, truthForget,
                          hadEviction, hadClearOrForget>>

------------------------------------------------------------------------------
(* Direct peer-to-peer delivery (`NearbyLink.sendKeyboard` / tag 26 over LAN/AWDL/BLE) *)

NearbyHand(src, dst) ==
    /\ Nearby
    /\ src # dst
    /\ LET nextB == BarrierMax(barrier[dst], barrier[src])
           newOwn == ApplyBarrierToOwn(own[dst], nextB)
           newRow == [p \in Devices |->
                         IF p = dst THEN newOwn
                         ELSE JoinShard(FilterShard(cache[dst][p], nextB), cache[src][p], nextB)]
       IN  /\ nextB # barrier[dst] \/ newRow # cache[dst]
           /\ barrier' = [barrier EXCEPT ![dst] = nextB]
           /\ seenEpoch' = [seenEpoch EXCEPT ![dst] = Max(@, seenEpoch[src])]
           /\ own' = [own EXCEPT ![dst] = newOwn]
           /\ cache' = [cache EXCEPT ![dst] = newRow]
           /\ barrierHist' = IF replays < MaxReplays
                             THEN barrierHist \cup {[b |-> barrier[src], te |-> seenEpoch[src]]}
                             ELSE {}
           /\ shardHist' = IF replays < MaxReplays
                           THEN [p \in Devices |-> shardHist[p] \cup {cache[src][p]}]
                           ELSE EmptyShardHist
           /\ UNCHANGED <<clock, cloudBarrier, cloudBarrierEpoch, cloudShard, ops, replays,
                          truthBarrier, truthEpoch, truthLearns, truthLastLearn,
                          truthForget, hadEviction, hadClearOrForget>>

------------------------------------------------------------------------------
(* Adversarial CloudKit rollback / delayed stale peer delivery *)

ReplayBarrier(d) ==
    /\ replays < MaxReplays
    /\ \E entry \in barrierHist :
        /\ entry.b # barrier[d]
        /\ LET nextB == BarrierMax(barrier[d], entry.b)
               newOwn == ApplyBarrierToOwn(own[d], nextB)
               nextReplays == replays + 1
           IN  /\ barrier' = [barrier EXCEPT ![d] = nextB]
               /\ seenEpoch' = [seenEpoch EXCEPT ![d] = IF BarrierGt(entry.b, barrier[d])
                                                        THEN Max(@, entry.te) ELSE @]
               /\ own' = [own EXCEPT ![d] = newOwn]
               /\ cache' = [cache EXCEPT ![d] = [p \in Devices |->
                                IF p = d THEN newOwn ELSE FilterShard(cache[d][p], nextB)]]
               /\ replays' = nextReplays
               /\ barrierHist' = IF nextReplays < MaxReplays THEN barrierHist ELSE {}
               /\ shardHist' = IF nextReplays < MaxReplays THEN shardHist ELSE EmptyShardHist
               /\ UNCHANGED <<clock, cloudBarrier, cloudBarrierEpoch, cloudShard, ops,
                              truthBarrier, truthEpoch, truthLearns, truthLastLearn,
                              truthForget, hadEviction, hadClearOrForget>>

ReplayShard(d, p) ==
    /\ replays < MaxReplays
    /\ p # d
    /\ \E oldS \in shardHist[p] :
        /\ oldS # cache[d][p]
        /\ LET nextReplays == replays + 1
           IN  /\ cache' = [cache EXCEPT ![d][p] = JoinShard(cache[d][p], oldS, barrier[d])]
               /\ replays' = nextReplays
               /\ barrierHist' = IF nextReplays < MaxReplays THEN barrierHist ELSE {}
               /\ shardHist' = IF nextReplays < MaxReplays THEN shardHist ELSE EmptyShardHist
               /\ UNCHANGED <<clock, barrier, seenEpoch, own, cloudBarrier, cloudBarrierEpoch,
                              cloudShard, ops, truthBarrier, truthEpoch, truthLearns,
                              truthLastLearn, truthForget, hadEviction, hadClearOrForget>>

------------------------------------------------------------------------------
Next ==
    \/ \E d \in Devices, e \in Entries :
        LocalLearn(d, e) \/ LocalReject(d, e) \/ LocalForget(d, e) \/ OfflineSkewedLearn(d, e)
    \/ \E d \in Devices :
        ClearAll(d) \/ PushBarrier(d) \/ PullBarrier(d) \/ PushShard(d) \/ ReplayBarrier(d)
    \/ \E d, p \in Devices :
        PullShard(d, p) \/ NearbyHand(d, p) \/ ReplayShard(d, p)

Spec == Init /\ [][Next]_vars

FairSpec ==
    /\ Spec
    /\ \A d \in Devices :
        /\ WF_vars(PushBarrier(d))
        /\ WF_vars(PullBarrier(d))
        /\ WF_vars(PushShard(d))
    /\ \A d, p \in Devices :
        /\ WF_vars(PullShard(d, p))
        /\ WF_vars(NearbyHand(d, p))

------------------------------------------------------------------------------
(* Safety invariants & temporal properties *)

ESDomain == [epoch: 0..MaxOps, stamp: Nat]

TypeOK ==
    /\ clock \in Nat
    /\ ops \in 0..MaxOps
    /\ replays \in 0..MaxReplays
    /\ \A d \in Devices :
        /\ barrier[d].epoch \in 0..MaxOps
        /\ barrier[d].stamp \in Nat
        /\ own[d].epoch \in 0..MaxOps
        /\ own[d].seq \in Nat
        /\ cache[d][d] = own[d]
        /\ \A p \in Devices :
            /\ cache[d][p].epoch \in 0..MaxOps
            /\ cache[d][p].seq \in Nat

BoundedState ==
    \A d, p \in Devices : Cardinality(LiveSlots(cache[d][p])) <= Cap

MonotonicBarrier ==
    [][\A d \in Devices : ESLeq(barrier[d], barrier'[d])]_vars

MonotonicPeerSeq ==
    [][\A d, p \in Devices : VerLeq(cache[d][p], cache'[d][p])]_vars

CloudSynced ==
    IF Cloud THEN
        /\ \A d \in Devices : barrier[d] = cloudBarrier
        /\ \A d \in Devices : own[d] = cloudShard[d]
        /\ \A d, p \in Devices : cache[d][p] = FilterShard(cloudShard[p], barrier[d])
    ELSE TRUE

NearbySynced ==
    IF Nearby THEN
        /\ \A d, e \in Devices : barrier[d] = barrier[e]
        /\ \A d, e, p \in Devices : cache[d][p] = cache[e][p]
    ELSE TRUE

Quiet ==
    /\ CloudSynced
    /\ NearbySynced
    /\ \A d \in Devices : cache[d][d] = own[d]
    /\ \A d, e \in Devices : barrier[d] = barrier[e]

ClearAllNonResurrection ==
    Quiet => \A d, p \in Devices, e \in Entries :
        PosVisible(d, p, e) =>
            /\ cache[d][p].slots[e].gen = truthEpoch
            /\ ESGt([epoch |-> cache[d][p].slots[e].gen,
                     stamp |-> cache[d][p].slots[e].posEs.stamp], truthBarrier)

ForgetNonResurrection ==
    Quiet => \A d \in Devices, e \in Entries :
        (truthForget[e] # ESZero /\ \A p \in Devices : ESLeq(truthLastLearn[p][e], truthForget[e]))
            => ~EntryAlive(d, e)

NoLostConcurrentUpdates ==
    (Quiet /\ ~hadEviction /\ ~hadClearOrForget) =>
        \A d \in Devices, e \in Entries :
            TotalPos(d, e) = SumTruthLearns(e, Devices)

StrongEventualConsistency ==
    Quiet => \A d1, d2 \in Devices : EffectiveView(d1) = EffectiveView(d2)

EventualConvergence ==
    <>[] (Quiet /\ \A d1, d2 \in Devices : EffectiveView(d1) = EffectiveView(d2))

Symmetry == Permutations(Devices)
==============================================================================
