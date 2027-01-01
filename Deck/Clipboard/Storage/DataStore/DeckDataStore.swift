// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import CryptoKit
@preconcurrency import SQLite

typealias Expression = SQLite.Expression

/// DeckDataStore is @MainActor so all reads and writes of observable state happen on the main thread,
/// avoiding data races and state flicker.
@Observable
@MainActor
final class DeckDataStore {
    static let shared = DeckDataStore()
    
    var items: [ClipboardItem] = []
    /// The order of `items`.
    var listOrder = HistoryOrder.importantFirst
    /// Counts the changes of tags that loaded clips have. Cards that show a tag are drawn again for it.
    var tagRevision: UInt64 = 0
    /// Whether the list was opened at its oldest end. It then shows the history as it happened, without ranking.
    var startsAtOldest = false
    /// Where clips that were used stand until the list may move again. In the history they are the newest already.
    @ObservationIgnored
    var heldPlaces: [Int64: HistoryPlace] = [:]
    /// The history as the panel opens with it. Nil when only the database knows that.
    @ObservationIgnored
    var openingWindow: HistoryWindow<ClipboardItem>?
    /// Counts the changes that lists have to take. What was read before one is read again.
    @ObservationIgnored
    var historyRevision: UInt64 = 0
    #if DEBUG
    @ObservationIgnored
    var historyLoadGeneration: UInt64 = 0
    #endif
    var totalCount: Int = 0
    @ObservationIgnored
    var historyResetSerial: UInt64 = 0
    @ObservationIgnored
    var historyRemovalSerial: UInt64 = 0
    @ObservationIgnored
    private var historyCountRequestSerial: UInt64 = 0
    @ObservationIgnored
    private var historyCountAppliedSerial: UInt64 = 0
    @ObservationIgnored
    var captureCountRefresh: (storageGeneration: UInt64, task: Task<Void, Never>)?
    @ObservationIgnored
    var captureCountRequestSerial: UInt64 = 0
    var currentPage: Int = 0
    @ObservationIgnored
    var paginationCursor: DeckSQLManager.RowCursor? = nil
    var isLoading: Bool = false
    var hasMoreData: Bool = false
    var hasNewerDataBeforeCurrentWindow: Bool = false
    var isPanelActive: Bool = false
    var isPreparingInitialPresentation: Bool = false
    @ObservationIgnored
    var isPanelPresenting: Bool = false
    
    enum ChangeType: Equatable {
        case loadMore
        case loadPrevious
        case search
        case reset
        /// Items were added or changed while the list stays where it is.
        case update
        /// Fetches the last page from the database in one query and replaces the list (no intermediate pages).
        case listTail
        /// Opens the list at the newest item again and replaces it (mirrors listTail; used by Ctrl+A to truly return to the newest).
        case listHead
        /// Another device changed clips in the list. Nothing else about the list changes.
        case synced
        /// The person gave clips of the list another place, and they slide there.
        case moved(UUID)
    }
    var lastChangeType: ChangeType = .reset
    /// Set while the list must not move under the pointer, as when the panel is kept open or several items are selected.
    @ObservationIgnored var keepsListPosition = false
    var isFiltered: Bool = false
    
    var currentFilter: Expression<Bool>?
    var currentRuleFilters: SearchRuleFilters = .init()
    var searchTask: Task<Void, Error>?
    var isSearchResultPending: Bool { searchTask != nil }
    struct HistorySnapshot: Equatable {
        let searchPublication: UInt64
        let items: [ClipboardItem]

        static func == (lhs: Self, rhs: Self) -> Bool {
            // A replacement may carry new source metadata even when the row and content IDs match.
            lhs.searchPublication == rhs.searchPublication && lhs.items.elementsEqual(rhs.items, by: ===)
        }
    }
    var searchPublicationSerial: UInt64 = 0
    var historySelectionUpdate: HistorySnapshot {
        HistorySnapshot(searchPublication: searchPublicationSerial, items: items)
    }
    /// Generation of the current search and list-navigation work.
    @ObservationIgnored
    var searchSerial: UInt64 = 0
    #if DEBUG
    @ObservationIgnored
    var appliedSearchSerial: UInt64 = 0
    enum BenchmarkSearchEvent {
        case started(keyword: String)
        case published, finished
    }
    @ObservationIgnored
    var benchmarkSearchEvent: ((BenchmarkSearchEvent, UInt64) -> Void)?
    @ObservationIgnored
    var benchmarkBeforeSearchPublication: ((UInt64) async -> Void)?
    @ObservationIgnored
    var benchmarkHybridProjectionCount = 0
    #endif
    var paginationTask: Task<Void, Never>?
    var searchResultsCache: [ClipboardItem] = []
    /// Full hit order without retaining every `ClipboardItem`. Pages are materialized on demand.
    var searchResultOrder: [Int64] = []
    struct SearchTitleOverride {
        var value: String?
    }
    var searchTitleOverrides: [Int64: SearchTitleOverride] = [:]
    var searchTextOverrides: [Int64: String] = [:]
    var isSearchCacheActive: Bool = false
    struct SearchContext: Equatable {
        let keyword: String
        let typeFilter: [String]?
        let tagId: Int
        let ruleFilters: SearchRuleFilters
        let mode: SearchMode
    }
    struct KeywordResults {
        let items: [ClipboardItem]
        var orderedIDs: [Int64]? = nil
        /// The candidate limit was reached, so there may be more matches.
        var isCut = false
    }
    var lastSearchContext: SearchContext?
    var searchCacheCandidateLimit: Int = 0
    @ObservationIgnored
    var searchCacheCanExpand = false
    var searchCacheTask: Task<Void, Never>?
    @ObservationIgnored
    var searchMemoryTrimTask: Task<Void, Never>?
    @ObservationIgnored
    var searchMemoryTrimDeadline = ContinuousClock.now
    @ObservationIgnored
    var searchMemoryTrimIsCloseOnly = false
    @ObservationIgnored
    var searchWriterMapNeedsTrim = false
    let sqlManager = DeckSQLManager.shared
    @ObservationIgnored let panelEdits = PanelHistoryEdits()
    /// Follows the history to its new protection, while the old key still exists.
    @ObservationIgnored
    var encryptionChanged: (() async -> Void)?
    /// Migrates template payloads and metadata alongside database encryption changes (D09).
    @ObservationIgnored
    var migrateTemplatesEncryption: ((Bool, SymmetricKey) async -> Bool)?
    /// Clears any pending template migration recovery marker after the new Security Mode flag is committed.
    @ObservationIgnored
    var finalizeTemplatesMigration: (() async -> Void)?
    /// Prefetches link metadata after Smart Rules confirm an item is neither ignored nor sensitive (CL-08).
    @ObservationIgnored
    var prefetchLinkMetadata: ((URL, Bool) -> Void)?
    @ObservationIgnored
    var preparedSnapshot: PreparedSnapshot?
    @ObservationIgnored
    var preparedSourceRepairIDs = Set<Int64>()
    @ObservationIgnored
    var preparedTask: Task<Void, Never>?
    @ObservationIgnored
    var preparedCommitArmed: Bool = false
    @ObservationIgnored
    var preparedCommitWhenReady: Bool = false
    @ObservationIgnored
    var preparedCommittedDuringPresentation: Bool = false
    @ObservationIgnored
    var pendingMissingFileUniqueIds: Set<String> = []
    @ObservationIgnored
    var preparedGeneration: UInt = 0
    var isPanelVisibleOrPresenting: Bool {
        isPanelActive || isPanelPresenting
    }

    var memoryPressureSource: DispatchSourceMemoryPressure?
    let memoryPressurePresentationCacheLimit = 12
    let initialPresentationPageSize = 24
    /// Optional viewport-driven page size computed by the active panel strip via `HistoryViewportPagingPolicy`.
    @ObservationIgnored
    var adaptivePresentationPageSizeHint: Int?

    var adaptiveInitialPresentationPageSize: Int {
        if let hint = adaptivePresentationPageSizeHint {
            return max(initialPresentationPageSize, min(hint, 96))
        }
        return initialPresentationPageSize
    }

    struct HistoryCountReading {
        let count: Int
        fileprivate let requestSerial: UInt64
        fileprivate let resetSerial: UInt64
        fileprivate let storageGeneration: UInt64
    }

    func readHistoryCount(reusingUnchanged: Bool = false) async -> HistoryCountReading {
        historyCountRequestSerial &+= 1
        let requestSerial = historyCountRequestSerial
        let resetSerial = historyResetSerial
        let storageGeneration = sqlManager.currentStorageGeneration
        let count = reusingUnchanged ? await sqlManager.countHistoryForPresentation() : await sqlManager.count()
        return HistoryCountReading(count: count, requestSerial: requestSerial, resetSerial: resetSerial,
                                   storageGeneration: storageGeneration)
    }

    @discardableResult
    func applyHistoryCount(_ reading: HistoryCountReading) -> Bool {
        guard reading.requestSerial > historyCountAppliedSerial,
              reading.resetSerial == historyResetSerial,
              reading.storageGeneration == sqlManager.currentStorageGeneration else { return false }
        historyCountAppliedSerial = reading.requestSerial
        totalCount = reading.count
        return true
    }
    
    private init() {
        startMemoryPressureMonitoring()
    }
}
