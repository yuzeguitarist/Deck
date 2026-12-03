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
//    (`searchWithLike`, `searchWithRegexInMemory`; keyset batches of 500 rows).
//  - Security mode (`DeckUserDefaults.securityModeEnabled`): `data`, `search_text`, `app_name`,
//    `custom_title` and `embedding` are encrypted at rest, so FTS5 and vector similarity are
//    unavailable and in-memory search is used. `searchTextCache` (NSCache, 300 entries / 4MB) limits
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
//  - `searchWithLike`: maxScan = min(max(5000, limit * 200), 20000); unlimited outside security mode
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
@preconcurrency import SQLite
import SQLite3
import Darwin
import Accelerate
import CryptoKit
import os.lock

enum Col {
    // Column descriptors are immutable constants; Expression has been Sendable since SQLite.swift 0.16.0.
    nonisolated static let id = Expression<Int64>("id")
    nonisolated static let uniqueId = Expression<String>("unique_id")
    nonisolated static let type = Expression<String>("type")
    nonisolated static let itemType = Expression<String>("item_type")
    nonisolated static let data = Expression<Data>("data")
    nonisolated static let previewData = Expression<Data?>("preview_data")
    nonisolated static let clipboardRepresentations = Expression<Data?>("clipboard_representations")
    nonisolated static let hasClipboardRepresentations = Expression<Bool>(literal: "clipboard_representations IS NOT NULL")
    nonisolated static let ts = Expression<Int64>("timestamp")
    nonisolated static let appPath = Expression<String>("app_path")
    nonisolated static let appName = Expression<String>("app_name")
    nonisolated static let customTitle = Expression<String?>("custom_title")
    nonisolated static let sourceAnchor = Expression<String?>("source_anchor")
    nonisolated static let searchText = Expression<String>("search_text")
    nonisolated static let length = Expression<Int>("content_length")
    nonisolated static let tagId = Expression<Int>("tag_id")
    nonisolated static let blobPath = Expression<String?>("blob_path")
    nonisolated static let isTemporary = Expression<Bool>("is_temporary")
    nonisolated static let isEncrypted = Expression<Bool>("is_encrypted")
    nonisolated static let receivedFromLan = Expression<Bool>("received_from_lan")
}


enum EmbeddingCol {
    nonisolated static let id = Expression<Int64>("id")
    nonisolated static let textHash = Expression<String>("text_hash")
    nonisolated static let embedding = Expression<Data>("embedding")
}

// MARK: - Search Cache Entry

/// Search cache entry: decrypted, lowercased search text and app name
final class SearchCacheEntry: NSObject {
    let searchText: String
    let appName: String
    let customTitle: String
    let estimatedCost: Int

    init(searchText: String, appName: String, customTitle: String) {
        self.searchText = searchText
        self.appName = appName
        self.customTitle = customTitle
        self.estimatedCost = (searchText.utf16.count + appName.utf16.count + customTitle.utf16.count) * 2
    }
}

nonisolated struct DatabaseQueues: @unchecked Sendable {
    let serial: DispatchQueue
    let interactive: DispatchQueue
    let background: DispatchQueue
    let reader: DispatchQueue
    let vectorReader: DispatchQueue

    init() {
        let serial = DispatchQueue(label: "com.deck.sqlite.queue.serial", qos: .userInitiated)
        self.serial = serial
        self.interactive = DispatchQueue(label: "com.deck.sqlite.queue.interactive", qos: .userInitiated, target: serial)
        self.background = DispatchQueue(label: "com.deck.sqlite.queue.background", qos: .utility, target: serial)
        self.reader = DispatchQueue(label: "com.deck.sqlite.queue.reader", qos: .userInitiated)
        self.vectorReader = DispatchQueue(label: "com.deck.sqlite.queue.vector-reader", qos: .userInitiated)
    }
}

nonisolated final class SQLWorkBox<T>: @unchecked Sendable {
    let work: () throws -> T

    init(_ work: @escaping () throws -> T) {
        self.work = work
    }
}

nonisolated final class WeakWriterConnection: @unchecked Sendable {
    // After initialization, only the writer queue reads this weak reference.
    private(set) weak var value: Connection?

    init(_ value: Connection) {
        self.value = value
    }
}

final class DeckSQLManager: NSObject, @unchecked Sendable {
    nonisolated static let shared = DeckSQLManager()
    static var isInitialized = false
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
    nonisolated(unsafe) var vecReadsSuspendedForEncryption = false
    var encryptionMigrationInProgress = false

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
    nonisolated static let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    /// Inline-data threshold in list mode (keep in sync with `rowToClipboardItem(loadFullData: false)`)
    private nonisolated static let listInlineBytesForNonImage = 32 * 1024
    private nonisolated static let listInlineBytesForFile = 256 * 1024
    private nonisolated static let listInlineBytesForImageWithoutPreview = 256 * 1024

    /// `data` projection in list mode:
    /// - large payloads return an empty BLOB (X'') so they are not materialized into Swift Data
    /// - images prefer preview_data only
    nonisolated var listModeProjectedDataExpr: Expression<Data> {
        Expression<Data>(literal: """
            CASE
                WHEN blob_path IS NOT NULL THEN X''
                WHEN item_type = 'image' AND type != '\(PasteboardType.fileURL.rawValue)' AND preview_data IS NOT NULL AND length(preview_data) > 0 THEN X''
                WHEN item_type = 'file' AND content_length > \(Self.listInlineBytesForFile) THEN X''
                WHEN item_type != 'file' AND item_type != 'image' AND content_length > \(Self.listInlineBytesForNonImage) THEN X''
                WHEN item_type = 'image' AND (preview_data IS NULL OR length(preview_data) = 0) AND content_length > \(Self.listInlineBytesForImageWithoutPreview) THEN X''
                ELSE data
            END AS data
            """)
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
    
    let backupFileName = "Deck.sqlite3.bak"
    
    nonisolated let backupInterval: TimeInterval = 24 * 60 * 60
    
    /// Time of last init failure, for retry backoff
    var lastInitFailureAt: Date?
    /// Init retry backoff in seconds
    let initRetryBackoff: TimeInterval = 60

    /// Startup integrity check interval (default: 24 hours).
    let integrityCheckInterval: TimeInterval = 24 * 60 * 60
    let integrityCheckLastRunKey = "com.deck.sqlite.integrityCheck.lastRun"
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

    /// Guards the semantic backfill flag
    nonisolated let semanticEmbeddingBackfillStateQueue = DispatchQueue(label: "com.deck.semantic.backfill.state")

    nonisolated struct SemanticEmbeddingBackfillResult: Sendable {
        let attempted: Int
        let advanced: Int
        let retryableFailures: Int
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
    
    /// Protects error counters and notification state
    nonisolated let errorStateQueue = DispatchQueue(label: "com.deck.sqlite.error.state")
    nonisolated let errorStateQueueKey = DispatchSpecificKey<Void>()

    // MARK: - Search Cache (security mode)
    
    /// Search cache: avoids repeated decryption and lowercasing (cleared on focus loss in security mode).
    /// - Key: row.id (NSNumber)
    /// - Value: SearchCacheEntry (decrypted, lowercased searchText + appName + customTitle)
    /// - Limit: 300 entries / 4MB cost (balances speed and memory)
    /// - Invalidated by `reinitialize()` / `invalidateSearchCache()`
    nonisolated(unsafe) let searchTextCache: NSCache<NSNumber, SearchCacheEntry> = {
        let cache = NSCache<NSNumber, SearchCacheEntry>()
        cache.countLimit = 300
        cache.totalCostLimit = 4 * 1024 * 1024
        return cache
    }()

    nonisolated struct CompletedLiteralSearch {
        let keyword: String
        let escaped: String
        let itemTypes: [String]
        let tagId: Int?
        let generation: UUID
        let dataVersion: Int64
        let ids: [Int64]
    }

    // Access only on dbReadQueue. data_version only compares on the same connection.
    nonisolated(unsafe) var completedLiteralSearch: CompletedLiteralSearch?

    /// Backfill cache for legacy rows with empty unique_id values.
    /// Keeps a stable generated UUID per row until the DB update succeeds.
    /// - Important: Access only through the pending-unique-id helpers below so
    ///   read mapping and background metadata backfill stay serialized on the
    ///   writer DB queue.
    nonisolated(unsafe) var pendingUniqueIdBackfill: [Int64: String] = [:]
    nonisolated(unsafe) var readPathMetadataBackfillScheduled = false
    private var hasConfiguredSensitiveCacheObservation = false

    /// Singleton init; sets up queue detection.
    nonisolated override private init() {
        super.init()
        // Both queues target the same serial queue, so all three set the specific key to keep deadlock detection reliable.
        dbSerialQueue.setSpecific(key: dbQueueKey, value: ())
        dbQueue.setSpecific(key: dbQueueKey, value: ())
        dbBackgroundQueue.setSpecific(key: dbQueueKey, value: ())
        dbReadQueue.setSpecific(key: dbReadQueueKey, value: ())
        errorStateQueue.setSpecific(key: errorStateQueueKey, value: ())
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
        invalidateSearchCache()
    }
    
    deinit {
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        syncOnDBQueue {
            finalizeCachedStatements()
        }
        stopSecurityScopedAccess()
    }
}
