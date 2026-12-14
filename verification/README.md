# Deck formal verification

Run the Lean 4 model checks from the repository root with `elan` installed. The toolchain is pinned in [`lean-toolchain`](lean-toolchain). The proof file uses only Lean's standard library and treats warnings, including incomplete proofs, as errors.

```sh
cd verification
lean Invariants.lean
```

Lean checks the theorems below for arbitrary inputs satisfying their stated assumptions. They describe models of specific Swift functions. Xcode tests exercise the production functions and their integration with SQLite and Foundation. Review both when a modeled algorithm changes.

## Checked invariants

| Production code | Lean proofs | Assumptions |
| --- | --- | --- |
| [`DeckSQLManager.fetchListPage` and `fetchListNewerPage`](../Deck/Clipboard/Storage/Database/DeckSQLManager+ListPages.swift) | The timestamp and row ID form a strict total ordering of distinct keys. The cursor excludes itself and the already scanned prefix in either direction. A cursor from the last raw row leaves exactly the unscanned suffix. Each nonempty positive-size scan reduces the number of unscanned rows. | The ordered rows come from one unchanged snapshot with non-null keys. SQLite's primary key distinguishes rows at the same timestamp. The model assumes successful reads, stable membership and the same sort keys across pages. |
| [`DeckDataStore` list pagination](../Deck/Clipboard/Storage/DataStore/DeckDataStore+Pagination.swift) | Combining filtered raw slices produces the same result as filtering the complete snapshot. The oldest prefix retains the true oldest eligible row when that row is in the fetched slice, and a visible prefix shorter than its eligible input implies a remainder. | Per-row filter results stay fixed. The scan budget and cache can constrain which rows reach the model. |
| [`SmartTextService.syntaxViewportWindow`](../Deck/Core/Text/SmartTextService+SyntaxHighlighting.swift) | The checkpoint binary search retains the last qualifying index and strictly decreases its search interval. The resulting copy window contains the requested range and stays in the document. | Checkpoints are sorted, nonempty, and start at zero. The requested range is valid in UTF-16 units. The scan stop is at or after the requested end and at or before document end. Context and lookahead are nonnegative, and Swift's intermediate `Int` arithmetic fits. |
| [`HistoryStripView.minX(of:)` and `place(at:)`](../Deck/Features/Panel/History/HistoryStripView.swift) | The strip starts every card where the lazy stack started it: after the slots of the shown places before it, while places that fold away take no room. A point in the slot of a shown place finds that place, so `place(at:)` undoes `minX(of:)` and never lands on a place that folds away. | The folding places form a set and the pitch is positive. Positions are exact, while the Swift code rounds in `CGFloat`. Callers clamp points before the first slot. |
| [`OCRWorkerMessage.Frames`](../Deck/Core/OCR/OCRWorkerMessage.swift) and the loops that read it in [`OCRWorker`](../Deck/Features/OCR/OCRWorker.swift) and [`OCRWorkerConnection`](../Deck/Features/OCR/OCRWorkerConnection.swift) | However the pipe splits the bytes, the reader receives every message once and in order, and keeps no bytes. Bytes after a complete frame never change how it is read, and reading a buffer in two parts gives what reading it at once gives. | Bodies are shorter than 2^32 bytes and the pipe delivers every byte in order. The model covers the framing; Swift tests round-trip the fields inside a body. |
| [`ProcessRenewal`](../Deck/App/ProcessRenewal.swift) hand-over between two processes | No copy is recorded twice: each process records a clipboard generation at most once, and the new process records none that the old one recorded. The new process tracks a count no newer than the clipboard, so its next check records whatever was copied since the old process ended. The two never record at once. | The old process goes on recording until it ends, ends only while no capture is in flight, and leaves its tracked count in the same step, which `reasonToStay`, `end(leaving:)` and `ClipboardService.isHandedOver` provide. The new process starts only after the old one has exited, and not at all once the old one went on without it, which the mark it leaves provides. If the new process has to end an old one that hung, it starts from the count of the moment the hand-over began, so the newest copy may be saved again; saving the same content updates its row. The system generation only grows. The model covers the counts, not the saving of items. |
| [Successful clipboard capture](../Deck/Clipboard/Pasteboard/ClipboardService+Capture.swift) | Finalizing an accepted snapshot preserves an explicit acknowledgment made during processing. A later unacknowledged system generation remains pending when capture is active. | MainActor owns the compared state and the finalization code runs synchronously. An explicit acknowledgment is observable when it changes the tracked number. This covers the successful snapshot path through enqueue. |
| [`DeckSQLManager` composite tuple cursors](../Deck/Clipboard/Storage/Database/DeckSQLManager+ListPages.swift) (`TupleCursor`) | SQLite row-value `(timestamp, id) < (?, ?)` and `> (?, ?)` are logically equivalent to the legacy `OR` predicates, form a strict total order, and yield identical filtered lists. | Non-null signed 64-bit `(timestamp, id)` keys from one snapshot. |
| [`FuseSearch` `maxLastIdx` and best-score pruning](../Deck/Core/Search/FuseSearch.swift) (`FusePruning`) | Exact integer algebraic identity (`scoreNum10`), strict monotonicity in `last`, anti-monotonicity caution in `first`, zero-false-negative soundness of rational and `0.6`-threshold pruning (including cross-field best-score pruning), and a tight `score == 0.6` boundary guard (`n=20, m=2, first=3, last=19`). | Integer-scaled exact arithmetic; Swift adds `+1` safety margin and NaN guards for IEEE-754 rounding. |
| [`SearchService` & `FuseSearch` branchless ASCII/UTF-8 kernels](../Deck/Clipboard/Search/SearchService.swift) (`AsciiAndUtf8`) | Branchless/NEON ASCII lowercase is bit-exact with scalar folding across all 256 `UInt8` values, idempotent, preserves `isByteSearchCharacter` and 7-bit ASCII; counting UTF-8 non-continuation bytes `(b & 0xC0) != 0x80` equals Unicode scalar length for all valid RFC 3629 sequences and is invariant under arbitrary SIMD chunk splits. | Valid RFC 3629 UTF-8 byte sequences (guaranteed by Swift `String.utf8`). |
| [`DeckDataStore` sliding-window hydration cache](../Deck/Clipboard/Storage/DataStore/DeckDataStore+Mutation.swift) (`SlidingWindowHydration`) | Evicting off-window `previewData` preserves list length, item identity, metadata, and visible order; preserves cache coherence with SQLite backing store; never evicts visible viewport slots; guarantees exact backing-store hydration on visible indices; bounds resident hydrated slots to `O(viewport + 2*prefetch)`; proves mutation invalidation coherence + stale-cache counterexample. | Authoritative SQLite store reads match `store id`; mutations invalidate cached slots for the mutated ID. |
| [`HorizontalHistoryCardView` / `HistoryStripView` pure-AppKit layout & recycling](../Deck/Features/Panel/Cards/HorizontalHistoryCardView.swift) (`HorizontalStripBijection`) | Strictly disjoint card geometry (`cardMaxX i ≤ cardMinX j`), exact hit-test bijection (`indexAtX_left_inverse`, `indexAtX_sound`, `indexAtX_gap_none`), viewport visibility completeness (`visibleRange_complete`), fixed-size recycled cell-pool non-aliasing (`i % poolCap = j % poolCap → i = j`), and valid selection bounds after deletion. | Positive card width and exact integer pixel coordinates (`CGFloat` rounding stays within layout bounds). |
| [`CardTextSurfacePool`](../Deck/Features/Panel/Cards/CardTextSurfacePool.swift) (`CardTextSurfacePool`) | Lock-free pooled `BGRA8` `IOSurface` slot selection (`findWritableFreeIdx_sound`: strictly `inUseByWS = false ∧ owner = none`, eliminating `CABackingStoreSynchronize` writer-reader races), bounded capacity (`bindSlot_preserves_bounded`), `NoSharedOwner` preservation, exact `(itemID, isDark, minuteBucket)` cache-hit soundness (with guaranteed miss on appearance flip or minute tick), and zero-leak `purge` leaving only WindowServer-pinned unowned slots (empty once WS finishes). | `IOSurfaceIsInUse` reflects WindowServer read lock; caller unbinds or purges on panel/chat close. |
| [`AIChatTypesetter.internFont`](../Deck/Features/AI/Chat/Transcript/AIChatTypesetter.swift) (`NSFontInterning`) | Exact `(fontName, pointSize, symbolicTraits, matrix)` semantic key preservation (`intern_preserves_key`, guaranteeing bit-identical glyphs), `ValidTable` uniqueness preservation, deduplication of duplicate allocations to identical canonical object identity, idempotence, zero-growth hit, and `O(\|palette\|)` cardinality bound independent of table-cell count. | Equality on semantic key determines identical font glyph/metric rendering. |
| [`ClipboardItem`](../Deck/Clipboard/Items/ClipboardItem.swift) packed flags (`ClipboardItemBitfield`) | Generic 16-bit bitfield get/set round-trip, orthogonal non-interference (`i ≠ j`), overwrite, idempotence, distinct-bit commutativity, and complete two-sided bijection (`unpack_pack_roundtrip`, `pack_unpack_canonical`, `pack_injective`) over all 11 `Bool` flags plus 2-bit tri-state `Option Bool` `cachedIsMarkdown`. | Each flag group is accessed under its designated lock (`@MainActor`, `dataLock`, or `analysisLock`). |
| [`CardTextSurfacePool`](../Deck/Features/Panel/Cards/CardTextSurfacePool.swift) Tier A cache (`ImmutableTextSurfaceCache`) | Content-addressed write-once `IOSurface` cache soundness (`lookup_sound`), cross-item bit-identical pixel sharing across distinct `item.uniqueId`s (`sharing_across_items_pixel_exact`), multi-layer concurrent read safety independent of `IOSurfaceIsInUse` (`multi_layer_concurrent_read_safe`), capacity-bounded insertion (`insert_preserves_valid`), retained live-layer handle preservation across eviction (`evict_preserves_retained_handle`), and zero-leak panel-close `purge`. | Tier A surfaces are write-once immutable after initial rasterization; `render` is a pure function of `ContentKey`. |
| [`DeckFuseSearchNEON.c`](../Deck/Core/Search/DeckFuseSearchNEON.c) coalesced ranges (`CoalescedRangeMerge`) | Merging consecutive sorted matched UTF-8 byte indices into half-open `[lo, hi)` intervals preserves exact membership (`mergeIndices_exact_membership`), non-empty bounds (`lo < hi`), strict separation & maximal coalescing (`a.hi < b.lo`), pairwise disjointness, stack-buffer length bound (`≤ xs.length`), and exact total matched span conservation (`totalSpan = xs.length`). | Input matched byte indices are strictly increasing. |

## TLA+ state-machine models (`verification/tla/`)

Run `verification/tla/check` to execute TLC on all safe models and deliberate `*-bug-*` counterexample configs:

- `PasteDelivery.tla`, `UpdatePipeline.tla`, `SecurityModeMigration.tla`, `LANProtocolV3.tla` — core security and paste-delivery state machines.
- [PasteboardXPCWatchdog.tla](tla/PasteboardXPCWatchdog.tla) models the public pasteboard timer staying armed while [ClipboardService](../Deck/Clipboard/Pasteboard/ClipboardService+PrivatePasteboardEvents.swift) listens, including silent XPC notification loss, sleep and wake, and process handover. The liveness check covers the latest generation once copying stops. Four deliberate defects must produce counterexamples.
- `ImagePipelineLifecycle.tla` — models [`ClipItemThumbnailDecodeGate`](../Deck/Features/Panel/Cards/ClipItemThumbnailDecodeGate.swift) and [`CardSurfacePool`](../Deck/Features/Panel/Cards/CardSurfacePool.swift) bounded decode concurrency (`DecodeLimit = 1, 2`), generation-token staleness rejection, bounded surface allocation, synchronous dwell/teardown waiter cancellation (`PanelCloseAlwaysReclaims`, `WaitersAlwaysResume`), plus 6 `*-bug-*` regression configs (including `dwell-strands-waiter`, which caught and prevented a real waiter-stranding defect).
- `ProcessSplitHandover.tla` — models experimental clipboard and hotkey handover between [`DeckAgent`](../DeckAgent/handover.c) and `DeckUI` in opt-in debug runs (`NoDuplicateCapture`, `SingleActiveRecorder`, `SingleUIInstance`, `ZeroIdleWakeups`, `OwnershipCoherent`, temporal `EventuallyCapturesLatest` [`NoLostCopy`] & `CrashAlwaysRecovers` [`CrashSafeRecovery`], plus 6 `*-bug-*` regression configs including `stale-crash-gen`, which enforces recovering strictly from SQLite WAL `dbCommittedGen`).
- [InputMonitoringPermission.tla](tla/InputMonitoringPermission.tla) models the key-down tap permission flow in [`PasteQueueService+EventTaps`](../Deck/Features/PasteQueue/PasteQueueService+EventTaps.swift): one needed permission request per process, no Input Monitoring prompt when the tap can already be created or Accessibility is still missing, tap attempts that are not gated by a stale preflight answer, one System Settings guide for a previously denied failure without overlapping an in-process system prompt, and eventual shortcut recovery once the needed permissions are present. Five deliberate defects must produce counterexamples.

## Counterexamples

### Corrected oldest-page omission

With more than one page of eligible rows in the ascending query, the previous `suffix(pageSize)` discarded the oldest row. Lean's `tailSuffixOmitsOldest` proves that omission with just one extra row. The implementation now selects the oldest prefix and reverses it for display. It keeps newer paging enabled whenever the fetched batch holds additional matches beyond the displayed page.

The headless [`paging` integration scenario](../Deck/App/Checks/MemOptBenchmark+Paging.swift) checks an isolated SQLite store with timestamp ties across page boundaries. It failed on the previous implementation at the new oldest-page assertion. With the fix, it walked all 158 history rows, 79 keyword rule matches, and 138 non-keyword rule matches in the expected order, and verified integrity after vacuum.

### Scan budget and sparse matches

For every finite scan limit, Lean's `cappedRuleScanCounterexample` constructs a full batch of rejected rows followed by an eligible row. A bare SQLite check with 2,000 adjacent rejections and a match immediately after them reproduced this shape. The head path can advertise exhaustion on a short visible page and the uncached newer-page path can stop on an empty visible page. The cached newer-page path has a separate limit for non-keyword language rules. The tail jump replaces its cache with the visible page, so the subsequent lookup finds the current first row at index zero and stops. A complete sparse scan with bounded per-fetch I/O would have to follow the last raw cursor until an eligible result, an exhausted raw batch, or cancellation.

### Corrected clipboard acknowledgment

When snapshot 11 finished processing after the system had advanced to 12, the
old success path acknowledged 12. The next comparison could then skip 12.
`unconditionalSystemCountSkipsUnseen` checks this trace. The implementation
acknowledges 11 and schedules another check when recording is active. The proof
assumes a successful enqueue. The earlier stale-snapshot and skip branches have
their own transitions, and SQLite persistence occurs later.

### Hand-over during a capture (guarded)

This hazard is prevented in production by `ProcessRenewal.reasonToStay`, which
checks `isCheckingForChanges` and `UnfinishedWork` immediately before stopping
recording and leaving the change count, with no wait in between, and
`ClipboardService.checkForChanges` records nothing after hand-over. The Lean
trace `handOverDuringCaptureRecordsTwice` demonstrates why that guard is
necessary: without it, an old process ending while a capture is in flight would
leave the old count for the successor and let both processes record the same
generation.

### Streamed import

[Streamed import](../Deck/Clipboard/Storage/DataExportService.swift) commits
batches of 200 for large files. A truncated file can fail after earlier batches
have committed. Whole-file atomicity would require a different import contract.

## Other production contracts and evidence

| Area | Invariant and evidence |
| --- | --- |
| Text transformations and previews | Swift tests check byte-exact round trips through supported codecs, persisted transform identifiers, fenced Markdown syntax, and grapheme-aware Markdown and LaTeX preview caps. |
| Terminal composer | Exhaustive small-input comparisons exercise row coverage, width constraints, soft and hard boundary ownership, click-to-cursor mapping and vertical movement. The fuzz target uses the same production module. The model uses Unicode scalars and the width values supplied by the library. Real terminal rendering can differ. |
| SQLite and blob storage | The `paging` and `deferred-text` integration scenarios exercise ordered rows, stale page rejection, vacuum integrity, byte fidelity and failed deferred reads. [Blob storage](../Deck/Clipboard/Storage/BlobStorage.swift) requires staged writes to exclude cleanup and cleanup to retain referenced files. Filesystem failures and crash recovery still require fault-injection coverage beyond the SQLite integrity unit tests. |
| Clipboard | [Paste queue](../Deck/Features/PasteQueue/PasteQueueService.swift) must keep its cursor within the queue and preserve the next item when deleting before the cursor. Real pasteboard delivery, accessibility and Universal Clipboard require separate environment checks. |
| Workers | Tests exercise release asset selection, conditional ETag responses, diagnostics bytes and metadata, and bounded paginated listing through the production handlers. Cloudflare cache, Durable Object and R2 behavior need tests on a Workers runtime. |

## Verification boundaries

The models assume the production code implements the stated transitions. Task cancellation and interleaving, SQLite writer activity, Unicode segmentation inside Foundation, and individual syntax token rules are outside the model scopes. Swift property tests and the headless paging scenario exercise selected production behaviors across those boundaries.
