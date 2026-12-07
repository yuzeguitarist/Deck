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
| [`AIStreamingTextAccumulator`](../Deck/Core/AI/AIStreamingTextAccumulator.swift) | Merging the overflow prefix preserves the complete text and tail in order. The segment count is the smaller of the original count and the configured cap. Counts are additive for concatenated token lists. | The input to compaction has already been split into lines and a tail, and the cap has been clamped to at least one. Counts after string concatenation additionally require that the chunks' token boundaries remain stable. |
| [`DeckSQLManager.fetchListPage` and `fetchListNewerPage`](../Deck/Clipboard/Storage/Database/DeckSQLManager+ListPages.swift) | The timestamp and row ID form a strict total ordering of distinct keys. The cursor excludes itself and the already scanned prefix in either direction. A cursor from the last raw row leaves exactly the unscanned suffix. Each nonempty positive-size scan reduces the number of unscanned rows. | The ordered rows come from one unchanged snapshot with non-null keys. SQLite's primary key distinguishes rows at the same timestamp. The model assumes successful reads, stable membership and the same sort keys across pages. |
| [`DeckDataStore` list pagination](../Deck/Clipboard/Storage/DataStore/DeckDataStore+Pagination.swift) | Combining filtered raw slices produces the same result as filtering the complete snapshot. The oldest prefix retains the true oldest eligible row when that row is in the fetched slice, and a visible prefix shorter than its eligible input implies a remainder. | Per-row filter results stay fixed. The scan budget and cache can constrain which rows reach the model. |
| [`SmartTextService.syntaxViewportWindow`](../Deck/Core/Text/SmartTextService+SyntaxHighlighting.swift) | The checkpoint binary search retains the last qualifying index and strictly decreases its search interval. The resulting copy window contains the requested range and stays in the document. | Checkpoints are sorted, nonempty, and start at zero. The requested range is valid in UTF-16 units. The scan stop is at or after the requested end and at or before document end. Context and lookahead are nonnegative, and Swift's intermediate `Int` arithmetic fits. |
| [Successful clipboard capture](../Deck/Clipboard/Pasteboard/ClipboardService+Capture.swift) | Finalizing an accepted snapshot preserves an explicit acknowledgment made during processing. A later unacknowledged system generation remains pending when capture is active. | MainActor owns the compared state and the finalization code runs synchronously. An explicit acknowledgment is observable when it changes the tracked number. This covers the successful snapshot path through enqueue. |

## Counterexamples

### Corrected oldest-page omission

With more than one page of eligible rows in the ascending query, the previous `suffix(pageSize)` discarded the oldest row. Lean's `tailSuffixOmitsOldest` proves that omission with just one extra row. The implementation now selects the oldest prefix and reverses it for display. It keeps newer paging enabled whenever the fetched batch holds additional matches beyond the displayed page.

The headless [`paging` integration scenario](../Deck/App/Checks/MemOptBenchmark+Paging.swift) checks an isolated SQLite store with timestamp ties across page boundaries. It failed on the previous implementation at the new oldest-page assertion. With the fix, it walked all 158 history rows, 79 keyword rule matches, and 138 non-keyword rule matches in the expected order, and verified integrity after vacuum.

### Scan budget and sparse matches

For every finite scan limit, Lean's `cappedRuleScanCounterexample` constructs a full batch of rejected rows followed by an eligible row. A bare SQLite check with 2,000 adjacent rejections and a match immediately after them reproduced this shape. The head path can advertise exhaustion on a short visible page and the uncached newer-page path can stop on an empty visible page. The cached newer-page path has a separate limit for non-keyword language rules. The tail jump replaces its cache with the visible page, so the subsequent lookup finds the current first row at index zero and stops. A complete sparse scan with bounded per-fetch I/O would have to follow the last raw cursor until an eligible result, an exhausted raw batch, or cancellation.

### Streaming grapheme boundaries

Swift treats `"e"` followed by `"\u{301}"` as one `Character` after concatenation. The actual accumulator reports two when those arrive as separate chunks. Appending `"\r"` and `"\n"` separately increments the LF counter even though the combined CRLF is one `Character` and creates no committed LF segment. These counters feed scroll thresholds and remain chunk-wise metrics. The compaction proof covers reconstruction of the materialized text independently of these counters.

### Corrected clipboard acknowledgment

When snapshot 11 finished processing after the system had advanced to 12, the
old success path acknowledged 12. The next comparison could then skip 12.
`unconditionalSystemCountSkipsUnseen` checks this trace. The implementation
acknowledges 11 and schedules another check when recording is active. The proof
assumes a successful enqueue. The earlier stale-snapshot and skip branches have
their own transitions, and SQLite persistence occurs later.

### Cloud synchronization and streamed import

[CloudKit pull](../Deck/Features/CloudSync/CloudSyncService.swift) persists the
checkpoint after each successfully fetched cloud page and applies changes after
the loop. A successful first page followed by a failed second page can leave the
checkpoint advanced past an unapplied page. This is a source-level trace for a
feature disabled by the production build flag.

[Streamed import](../Deck/Clipboard/Storage/DataExportService.swift) commits
batches of 200 for large files. A truncated file can fail after earlier batches
have committed. Whole-file atomicity would require a different import contract.

## Other production contracts and evidence

| Area | Invariant and evidence |
| --- | --- |
| Text transformations and previews | Swift tests check byte-exact round trips through supported codecs, persisted transform identifiers, fenced Markdown syntax, and grapheme-aware Markdown and LaTeX preview caps. |
| Terminal composer | Exhaustive small-input comparisons exercise row coverage, width constraints, soft and hard boundary ownership, click-to-cursor mapping and vertical movement. The fuzz target uses the same production module. The model uses Unicode scalars and the width values supplied by the library. Real terminal rendering can differ. |
| SQLite and blob storage | The `paging` and `deferred-text` integration scenarios exercise ordered rows, stale page rejection, vacuum integrity, byte fidelity and failed deferred reads. [Blob storage](../Deck/Clipboard/Storage/BlobStorage.swift) requires staged writes to exclude cleanup and cleanup to retain referenced files. Filesystem failures and crash recovery still require fault-injection coverage beyond the SQLite integrity unit tests. |
| Clipboard and sync | [Paste queue](../Deck/Features/PasteQueue/PasteQueueService.swift) must keep its cursor within the queue and preserve the next item when deleting before the cursor. [LAN transfer](../Deck/Features/IOSSync/IOSSyncService.swift) must accept completion only after a full local write with the declared byte count. Real pasteboard delivery, accessibility, Universal Clipboard and iPhone integration require separate environment checks. |
| Workers | Tests exercise release asset selection, conditional ETag responses, diagnostics bytes and metadata, and bounded paginated listing through the production handlers. Cloudflare cache, Durable Object and R2 behavior need tests on a Workers runtime. |

## Verification boundaries

The models assume the production code implements the stated transitions. Task cancellation and interleaving, SQLite writer activity, Unicode segmentation inside Foundation, and individual syntax token rules are outside the model scopes. Swift property tests and the headless paging scenario exercise selected production behaviors across those boundaries.
