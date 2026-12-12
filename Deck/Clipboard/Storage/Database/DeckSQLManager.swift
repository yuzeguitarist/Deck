// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

//  DeckSQLManager: SQLite persistence and search for Deck clipboard history (singleton `DeckSQLManager.shared`).
//
//  Responsibilities
//  - Lifecycle: open/close, PRAGMA tuning (mmap_size 128MB), throttled startup integrity check (24h,
//    `integrityCheckInterval`), automatic backup and restore from `.bak`, corruption recovery,
//    `PRAGMA user_version` schema migrations (aligned with `currentSchemaVersion`).
//  - CRUD: insert/update/delete, paged lists, single fetch. Payloads above `Const.largeBlobThreshold`
//    (512KB) go to BlobStorage with `blob_path`. `unique_id` UPSERT falls back to delete+insert.
//  - Search: FTS5 (optional trigram, minimum query length), structured filters, sqlite-vec semantic
//    vectors (per-dimension tables, disabled in security mode), and in-memory fallbacks
//    (`searchEncrypted`, `searchWithRegexInMemory`; keyset batches of 500 rows).
//  - Security mode (`DeckUserDefaults.securityModeEnabled`): `data`, `search_text`, `app_name`,
//    `custom_title` and `embedding` are encrypted at rest, so FTS5 and vector similarity are
//    unavailable and in-memory search is used. The encrypted search cache limits
//    repeated decryption and is cleared on app/session focus loss (`handleSensitiveCacheInvalidation`).
//  - List mode projects `data` in SQL so large blobs are not materialized in Swift.
//
//  Threading
//  A single SQLite Connection is not thread-safe; writer and reader each get their own serial queue.
//  - Writer: `dbSerialQueue` (`.userInitiated`) is the real serial target. `dbQueue` (interactive;
//    `withDB` / `withDBAsync`) and `dbBackgroundQueue` (`.utility`; migrations, VACUUM, backfills;
//    `withDBAsyncBackground`) both target it. `dbQueueKey` is set on all three so `syncOnDBQueue` etc.
//    can detect the queue and re-enter without deadlock.
//  - Reader: `dbReadQueue` owns the read-only connection (`withReadDB` / `withReadDBAsync`) and falls
//    back to the writer if that connection is unavailable.
//  - `embeddingQueue` (`.utility`) runs CPU-heavy embedding work off the DB queues; `errorStateQueue`
//    guards error counters and notification flags.
//
//  Security-mode scan caps (approximate; the code is authoritative)
//  - `searchWithRegexInMemory`: maxScan = min(5000, max(limit * 50, 1000)), batch 500
//  - `searchEncrypted`: maxScan = min(max(5000, limit * 200), 20000)
//  - Vector backfill batch: 300 rows in security mode, 1000 otherwise
//
//  Storage and schema (PRAGMA user_version, currently 10; history at `currentSchemaVersion`)
//  - Default path `~/Library/Application Support/Deck/Deck.sqlite3`, backup `Deck.sqlite3.bak`. A custom
//    directory uses a security-scoped bookmark; `currentDBPath` caches the resolved path.
//  - Vec tables: `ClipboardHistory_embedding_vec_{dimension}`, created on demand (`ensureVecTable`) with
//    cascade-delete triggers. `cleanupLegacyVecTableIfNeeded` drops the old unsuffixed table. The active
//    table map persists (`vecActiveTablesDefaultsKey`) so recovery survives a dimension change.
//  - Errors: `consecutiveErrorCount` >= `errorThreshold` (3) notifies the user; severe I/O or
//    corruption errors trigger recovery and `reinitialize`.

import AppKit
import Foundation
import os.lock
@preconcurrency import SQLite
import SQLite3

final class DeckSQLManager: NSObject, @unchecked Sendable {
    nonisolated static let shared = DeckSQLManager()
    nonisolated(unsafe) static var isInitialized = false
    nonisolated static let initLock = NSLock()

    // MARK: - Thread Safety
    
    /// Database queues. A SQLite connection is not thread-safe, so each connection is isolated on its own serial queue.
    ///
    /// The writer has interactive and background-maintenance queues that both target the single serial `dbSerialQueue`.
    /// Readers use a separate `dbReadQueue` with a read-only connection to exploit WAL read/write concurrency:
    /// - user-triggered search/list/stats do not wait behind writer maintenance
    /// - backfill / vacuum / migration stay at `.utility` to avoid CPU and energy spikes
    /// - writer and reader each access their own Connection serially; a connection is never shared across queues
    // Keep the serial queue user-initiated so panel-open queries are not downgraded.
    nonisolated let dbQueues = DatabaseQueues()
    private nonisolated var dbSerialQueue: DispatchQueue { dbQueues.serial }
    nonisolated var dbQueue: DispatchQueue { dbQueues.interactive }
    nonisolated var dbBackgroundQueue: DispatchQueue { dbQueues.background }
    nonisolated var dbReadQueue: DispatchQueue { dbQueues.reader }
    
    /// Queue-specific key to detect code already running on a writer queue (via `DispatchQueue.getSpecific`), so re-entrant sync cannot deadlock.
    nonisolated let dbQueueKey = DispatchSpecificKey<Void>()
    nonisolated let dbReadQueueKey = DispatchSpecificKey<Void>()
    
    /// Queue for semantic-vector work (embedding, similarity); separate from the DB queues so it never blocks DB access. QoS .utility.
    nonisolated let embeddingQueue = DispatchQueue(label: "com.deck.semantic.embedding", qos: .utility)

    // MARK: - Database Core
    
    /// SQLite connection (not thread-safe; access only on dbQueue)
    nonisolated(unsafe) var db: Connection?

    /// Read-only SQLite connection (not thread-safe; access only on dbReadQueue).
    /// Separate from the writer so WAL reads are not queued behind migrations, checkpoints or backfills.
    /// If it fails to open, `withReadDB*` falls back to the writer connection.
    nonisolated(unsafe) var readerDb: Connection?
    // Confined to vectorReader so a nearest-neighbor scan cannot block payload reads.
    nonisolated(unsafe) var vectorReader: (generation: UUID, connection: Connection)?
    
    nonisolated(unsafe) var table: Table?

    /// Cached path of the open database file, so hot paths avoid re-resolving the security-scoped bookmark / UserDefaults.
    /// Refreshed by `openDatabase` / `reinitialize`.
    nonisolated(unsafe) var currentDBPath: String?
    nonisolated let dbPathLock = NSLock()

    // Protected by dbPathLock and published only after a real readonly open.
    nonisolated(unsafe) var snapshotSearchGeneration: UUID?
    // Protected by dbPathLock. Also tracks replacement when reads fall back to the writer.
    nonisolated(unsafe) var storageGeneration: UInt64 = 0
    nonisolated(unsafe) var cachedStorageBinding: ClipboardStorageBinding?
    nonisolated var currentStorageGeneration: UInt64 { dbPathLock.withLock { storageGeneration } }
    nonisolated(unsafe) var vecReadsSuspendedForEncryption = false
    private nonisolated(unsafe) var _encryptionMigrationInProgress = false
    nonisolated var encryptionMigrationInProgress: Bool {
        get { dbPathLock.withLock { _encryptionMigrationInProgress } }
        set { dbPathLock.withLock { _encryptionMigrationInProgress = newValue } }
    }

    nonisolated func beginEncryptionMigration() -> Bool {
        dbPathLock.withLock {
            guard !_encryptionMigrationInProgress else { return false }
            _encryptionMigrationInProgress = true
            return true
        }
    }

    /// Throttle for database file validity checks (avoids fileExists/readable syscalls on every DB operation)
    nonisolated(unsafe) var lastDBFileCheckAt: TimeInterval = 0
    nonisolated(unsafe) var lastDBFileCheckResult: Bool = true
    nonisolated let dbFileCheckThrottle: TimeInterval = 0.5
    var idleWALCheckpointTask: Task<Void, Never>?

    /// Whether UPSERT(unique_id) + RETURNING is usable (depends on SQLite version and unique index readiness).
    /// After the first failure it falls back to delete+insert so the error path is not hit every time.
    // Access is confined to the SQLite serial target queue. This must remain
    // nonisolated because hot-path inserts execute on `com.deck.sqlite.queue.*`,
    // not on MainActor under Swift 6 default actor isolation.
    nonisolated(unsafe) var supportsUniqueIdUpsert: Bool = true
    nonisolated(unsafe) var upsertClipboardHistoryStatement: OpaquePointer?
    // Access confined to `dbReadQueue`. Finalized before `readerDb` is closed or replaced.
    nonisolated(unsafe) var readerReadPreviewDataStatement: OpaquePointer?
    nonisolated(unsafe) var readerRankedFallbackStatement: OpaquePointer?
    nonisolated static let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    /// Inline-data threshold in list mode (keep in sync with `rowToClipboardItem(loadFullData: false)`)
    private nonisolated static let listInlineBytesForNonImage = 32 * 1024
    private nonisolated static let listInlineBytesForFile = 256 * 1024

    /// Bounded SQLite page cache budgets (in KiB). Reads lean on mmap; keeping the heap
    /// page cache compact prevents multi-megabyte idle dirty memory while retaining hot B-tree pages.
    nonisolated static let writerCacheSizeKB = 1024
    nonisolated static let readerCacheSizeKB = 512

    /// `data` projection in list mode (allocated once; reused on every list query and row decode):
    /// - large payloads and all non-fileURL image rows return an empty BLOB (X'') so list
    ///   pagination keeps `DeckDataStore.items` strictly metadata-only and hydrates images
    ///   on demand for visible cards via `readPreviewData(forItemId:)` / `fetchHistoryImageData`.
    nonisolated static let listModeProjectedDataExpr = Expression<Data>(literal: """
        CASE
            WHEN blob_path IS NOT NULL THEN X''
            WHEN item_type = 'image' AND type != '\(PasteboardType.fileURL.rawValue)' THEN X''
            WHEN item_type = 'file' AND content_length > \(listInlineBytesForFile) THEN X''
            WHEN item_type != 'file' AND item_type != 'image' AND content_length > \(listInlineBytesForNonImage) THEN X''
            ELSE data
        END AS data
        """)
    nonisolated static let listModeProjectedDataBlobExpr = Expression<Blob>(listModeProjectedDataExpr)

    nonisolated var listModeProjectedDataExpr: Expression<Data> {
        Self.listModeProjectedDataExpr
    }

    /// Lock-protected read-only snapshot of FTS and sqlite-vec topology published by the writer queue.
    /// Allows search fast paths to resolve tokenizer mode and ready vec tables in O(1) without stalling behind writer work.
    nonisolated struct SearchTopologyState {
        var dbOpen = false
        var ftsUsesTrigram = false
        var vecIndexEnabled = false
        var vecReadyDimensions: Set<Int> = []
        var vecBrokenDimensions: Set<Int> = []
        var vecActiveTableNames: [Int: String] = [:]
    }

    nonisolated let searchTopologyLock = OSAllocatedUnfairLock(initialState: SearchTopologyState())

    nonisolated func publishSearchTopologySnapshot() {
        let open = (db != nil)
        let trigram = ftsUsesTrigram
        let vecEnabled = vecIndexEnabled
        let ready = vecReadyDimensions
        let broken = vecBrokenDimensions
        let active = vecActiveTableNames
        searchTopologyLock.withLock { state in
            state.dbOpen = open
            state.ftsUsesTrigram = trigram
            state.vecIndexEnabled = vecEnabled
            state.vecReadyDimensions = ready
            state.vecBrokenDimensions = broken
            state.vecActiveTableNames = active
        }
    }
    
    /// Security-scoped URL of the custom storage path (released in deinit)
    nonisolated(unsafe) var securityScopedURL: URL?
    /// Guards security-scoped access state
    nonisolated let securityScopeLock = NSLock()
    /// Whether startAccessingSecurityScopedResource() succeeded
    nonisolated(unsafe) var securityScopedAccessActive = false
    
    /// Whether FTS5 uses the trigram tokenizer (needed for CJK)
    nonisolated(unsafe) var ftsUsesTrigram = false
    
    /// Minimum query length for trigram FTS5 (shorter queries skip FTS5)
    let ftsTrigramMinQueryLength = 3
    
    nonisolated let backupFileName = "Deck.sqlite3.bak"
    
    nonisolated let backupInterval: TimeInterval = 24 * 60 * 60
    
    /// Time of last init failure, for retry backoff
    nonisolated(unsafe) var lastInitFailureAt: Date?
    /// Init retry backoff in seconds
    nonisolated let initRetryBackoff: TimeInterval = 60

    /// Startup integrity check interval (default: 24 hours).
    nonisolated let integrityCheckInterval: TimeInterval = 24 * 60 * 60
    nonisolated let integrityCheckLastRunKey = "com.deck.sqlite.integrityCheck.lastRun"
    // MARK: - Vector Index (sqlite-vec)
    
    /// Base vec table name; the actual name gets a dimension suffix (e.g. _384, _1024)
    nonisolated let vecTableBaseName = "ClipboardHistory_embedding_vec"
    
    /// Candidate sqlite-vec extension file names, searched in priority order
    nonisolated let vecExtensionFileNames = [
        "vec0",
        "vec0.dylib",
        "sqlite-vec",
        "sqlite-vec.dylib",
        "libsqlite_vec.dylib"
    ]
    
    /// Locale for parsing vector numbers (fixed decimal separator)
    private nonisolated let vecNumberLocale = Locale(identifier: "en_US_POSIX")
    
    /// Whether the sqlite-vec module is registered on the writer connection.
    /// It is registered even in security mode so SQLite can parse and clean up vec0 virtual tables and triggers left in a restored backup;
    /// actual vec search/writes stay disabled by the call sites' `!DeckUserDefaults.securityModeEnabled` guard.
    nonisolated(unsafe) var vecIndexEnabled = false
    
    /// Dimensions with a created vec table (e.g. [384, 1024])
    nonisolated(unsafe) var vecReadyDimensions: Set<Int> = []
    
    /// Whether the legacy vec table (no dimension suffix) has been cleaned up
    nonisolated(unsafe) var vecLegacyTableCleaned = false
    
    /// Vec index backfill in progress (prevents duplicate starts)
    nonisolated(unsafe) var vecBackfillInProgress = false
    
    /// Guards vecBackfillInProgress
    nonisolated let vecBackfillStateQueue = DispatchQueue(label: "com.deck.vec.backfill.state")

    /// Semantic embedding cache backfill in progress (prevents schema migration and startup catch-up from running it twice)
    nonisolated(unsafe) var semanticEmbeddingBackfillInProgress = false
    /// Keyset cursor for semantic backfill rounds so unreadable rows at the front never starve later rows.
    nonisolated(unsafe) var semanticEmbeddingBackfillCursor: (storageGeneration: UInt64, lastSeenID: Int64) = (0, 0)
    nonisolated(unsafe) var semanticEmbeddingConsecutiveWriteFailures = 0

    /// Guards the semantic backfill flag and cursor
    nonisolated let semanticEmbeddingBackfillStateQueue = DispatchQueue(label: "com.deck.semantic.backfill.state")

    /// Pause gate preventing multi-thread `NLEmbedding` (`libBNNS`) backfill from competing with
    /// interactive UI while the panel is presenting or open.
    nonisolated struct EmbeddingBackfillPauseState {
        var paused = false
        var pendingResume = false
        var resumeTask: Task<Void, Never>?
    }
    nonisolated let embeddingBackfillPauseLock = OSAllocatedUnfairLock(initialState: EmbeddingBackfillPauseState())
    nonisolated var isEmbeddingBackfillPaused: Bool {
        embeddingBackfillPauseLock.withLock { $0.paused }
    }

    // Writer queue only. A complete scan applies to one connection and one database version.
    nonisolated(unsafe) var completedSemanticBackfillCheck: (connection: WeakWriterConnection, version: UInt32)?

    nonisolated struct SemanticEmbeddingBackfillResult: Sendable {
        let attempted: Int
        let advanced: Int
        let retryableFailures: Int
        let writeFailures: Int
        let lastSeenID: Int64
        let reachedEnd: Bool
    }

    nonisolated enum BackgroundStringDecryptionResult: Sendable {
        case text(String)
        case retry
    }
    
    /// Dimensions whose missing-table warning was already logged
    nonisolated(unsafe) var vecMissingDimensionLogged: Set<Int> = []

    /// Dimensions judged unusable this session (circuit breaker against repeated rebuild storms)
    nonisolated(unsafe) var vecBrokenDimensions: Set<Int> = []

    /// Dimensions whose unusable warning was already logged
    nonisolated(unsafe) var vecBrokenDimensionLogged: Set<Int> = []

    /// Active vec table name per dimension (can switch to a new table after recovery)
    nonisolated(unsafe) var vecActiveTableNames: [Int: String] = [:]

    /// Dimensions currently running a recovery backfill (prevents duplicate recovery)
    nonisolated(unsafe) var vecRecoveryInProgressDimensions: Set<Int> = []

    /// Recovery table sequence number (for unique names)
    nonisolated(unsafe) var vecRecoverySequence: Int64 = 0

    /// Persists the active vec table map so the recovered read/write target survives restarts
    nonisolated let vecActiveTablesDefaultsKey = "com.deck.vec.activeTables.v2"

    /// Old vec tables that could not be dropped yet (avoids retrying on every recovery)
    nonisolated(unsafe) var vecCleanupDeferredTables: Set<String> = []

    // MARK: - Error Tracking and Recovery
    
    /// Consecutive error count (reset after a successful operation)
    nonisolated(unsafe) var consecutiveErrorCount = 0
    
    nonisolated(unsafe) var lastErrorTime: Date?
    
    /// Consecutive errors at which the user is notified
    nonisolated let errorThreshold = 3
    
    /// Whether the user was already notified (prevents repeated alerts)
    nonisolated(unsafe) var hasNotifiedUser = false
    /// Whether an encryption failure was already reported (avoids repeated alerts)
    nonisolated(unsafe) var hasNotifiedEncryptionFailure = false
    
    /// Whether a database recovery is running (prevents concurrent recovery)
    nonisolated(unsafe) var recoveryInProgress = false
    
    /// Protects error counters and notification state without GCD queue dispatch overhead.
    nonisolated let errorStateLock = OSAllocatedUnfairLock<Void>(initialState: ())

    // MARK: - Search Cache (security mode)
    
    nonisolated let encryptedSearchCache = EncryptedSearchCache()

    nonisolated struct CompletedLiteralSearch {
        let keyword: String
        let itemTypes: [String]
        let tagId: Int?
        let generation: UUID
        let dataVersion: Int64
        let ids: [Int64]
    }

    nonisolated struct CachedDistinctApp: Sendable {
        let appName: String
        let appPath: String
        let bundleName: String
        let compactAppName: String
        let compactBundleName: String
    }

    // Access only on dbReadQueue. data_version only compares on the same connection.
    nonisolated(unsafe) var completedLiteralSearch: CompletedLiteralSearch?
    // Confined to dbReadQueue and cleared whenever its connection changes.
    nonisolated(unsafe) var readerPresentationCount: (dataVersion: Int64, count: Int)?
    // Confined to dbReadQueue and cleared whenever its connection changes.
    nonisolated(unsafe) var readerDistinctApps: (generation: UUID, dataVersion: Int64, apps: [CachedDistinctApp])?

    /// Backfill cache for legacy rows with empty unique_id values.
    /// Keeps a stable generated UUID per row until the DB update succeeds.
    /// - Important: Access only through the pending-unique-id helpers below so
    ///   read mapping and background metadata backfill stay serialized on the
    ///   writer DB queue.
    nonisolated(unsafe) var pendingUniqueIdBackfill: [Int64: String] = [:]
    nonisolated(unsafe) var readPathMetadataBackfillScheduled = false
    /// Hears of every change that sync has to pass on. Nil while sync is off. Access only on dbQueue.
    nonisolated(unsafe) var syncRecorder: (@Sendable () -> Void)?
    private var hasConfiguredSensitiveCacheObservation = false

    /// Singleton init; sets up queue detection.
    nonisolated override private init() {
        super.init()
        // Both queues target the same serial queue, so all three set the specific key to keep deadlock detection reliable.
        dbSerialQueue.setSpecific(key: dbQueueKey, value: ())
        dbQueue.setSpecific(key: dbQueueKey, value: ())
        dbBackgroundQueue.setSpecific(key: dbQueueKey, value: ())
        dbReadQueue.setSpecific(key: dbReadQueueKey, value: ())
    }

    @MainActor
    func configureSensitiveCacheObservation() {
        guard !hasConfiguredSensitiveCacheObservation else { return }
        hasConfiguredSensitiveCacheObservation = true

        NotificationCenter.default.addObserver(self, selector: #selector(handleSensitiveCacheInvalidation), name: NSApplication.willResignActiveNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(handleSensitiveCacheInvalidation), name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
    }

    @objc private func handleSensitiveCacheInvalidation() {
        guard DeckUserDefaults.securityModeEnabled else { return }
        encryptedSearchCache.invalidate(revokingScope: true)
    }
    
    deinit {
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        syncOnDBReadQueue {
            finalizeReaderCachedStatements()
        }
        syncOnDBQueue {
            finalizeCachedStatements()
        }
        stopSecurityScopedAccess()
    }
}
