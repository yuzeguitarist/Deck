// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CryptoKit
public import Foundation

/// What this device knows of all documents, in one SQLite file.
///
/// Every step here is one transaction and has its counterpart in Spec/Replica.tla: `edit` is
/// Copy, Rename and Delete, `outgoing` is Send, `confirm` is Saved, `merge` and `gone` are
/// Absorb, `receive` is Hand. The app can end between any two of them. What becomes of the large
/// data of clips is in Spec/Blobs.tla, and how two devices catch up directly in Spec/Direct.tla.
public actor Replica {
    public struct Change: Sendable {
        public let key: DocumentKey
        public let before: Document?
        /// Empty when the document is gone.
        public let after: Document
        public let origin: Origin
    }

    public enum Origin: Sendable { case person, sync }

    /// Tombstones are removed from the cloud after this time. A device that was away for longer
    /// hears only that the record is gone.
    public static let tombstoneLifetime: TimeInterval = 90 * 24 * 3600
    /// Maximum drift ahead of the local wall clock accepted on remote stamps.
    public static let maxClockDrift: TimeInterval = TimeInterval(HybridClock.maxDriftMilliseconds) / 1000

    /// Whether all stamps in `document` are within the allowed future drift of `now`.
    public static func isAcceptable(_ document: Document, now: Date = Date()) -> Bool {
        HybridClock.isWithinDrift(document.newest, now: milliseconds(now))
    }

    /// Keeps tables of the app in step with the documents, in the same transaction.
    public typealias Projection = @Sendable (Database, [Change]) throws -> Void

    /// Protects what is stored, for an app that encrypts its own data. See `convert`.
    public struct Protection: Sendable {
        public let seal: @Sendable (Data) throws -> Data
        public let open: @Sendable (Data) throws -> Data

        public init(seal: @escaping @Sendable (Data) throws -> Data, open: @escaping @Sendable (Data) throws -> Data) {
            self.seal = seal
            self.open = open
        }
    }

    public nonisolated let device: UInt64
    private let database: Database
    private let projection: Projection?
    private let protection: Protection?
    private let committed: @Sendable ([Change]) -> Void
    private var clock: HybridClock
    private var sealer: Sealer?
    /// Whether the run of the app that this is has a mark in the list of changes.
    private var isMarked = false

    /// - Parameters:
    ///   - device: A number that belongs to this installation alone. After a restore from a
    ///     backup onto another device it has to be a new one.
    ///   - activity: Called before a transaction; what it returns is called after it. The system
    ///     ends an app that it suspends while a file in a shared folder is locked.
    ///   - committed: Called after every transaction that changed documents.
    public init(
        path: String, device: UInt64, protection: Protection? = nil, projection: Projection? = nil,
        activity: Database.Activity? = nil, committed: @escaping @Sendable ([Change]) -> Void = { _ in }
    ) throws {
        let database = try Database(path: path, activity: activity)
        try Self.createTables(database)
        let hasProtectedRow = try database.first("SELECT 1 FROM sync_state WHERE key = ?", Self.protectedKey) { _ in true } ?? false
        if !hasProtectedRow {
            try database.run("INSERT OR IGNORE INTO sync_state(key, value) VALUES(?, ?)", Self.protectedKey, protection != nil)
        }
        database.shrinkMemory()
        self.device = device
        self.database = database
        self.projection = projection
        self.protection = protection
        self.committed = committed
        clock = HybridClock(device: device)
    }

    private static let schemaVersion = 1

    static func createTables(_ database: Database) throws {
        let currentVersion = try database.first("PRAGMA user_version") { $0.int(0) } ?? 0
        if currentVersion >= Self.schemaVersion {
            return
        }
        try database.transaction {
            try database.execute(
                """
                CREATE TABLE IF NOT EXISTS sync_documents(
                    kind INTEGER NOT NULL,
                    id TEXT NOT NULL,
                    name TEXT,
                    body BLOB NOT NULL,
                    unsent INTEGER NOT NULL DEFAULT 0,
                    copied INTEGER NOT NULL DEFAULT 0,
                    alive INTEGER NOT NULL DEFAULT 1,
                    base BLOB,
                    base_revision INTEGER NOT NULL DEFAULT 0,
                    sequence INTEGER NOT NULL DEFAULT 0,
                    PRIMARY KEY(kind, id)
                ) WITHOUT ROWID;
                CREATE UNIQUE INDEX IF NOT EXISTS sync_documents_name ON sync_documents(name) WHERE name IS NOT NULL;
                CREATE INDEX IF NOT EXISTS sync_documents_unsent ON sync_documents(unsent) WHERE unsent > 0;
                CREATE INDEX IF NOT EXISTS sync_documents_sequence ON sync_documents(sequence);
                CREATE INDEX IF NOT EXISTS sync_documents_deleted ON sync_documents(alive) WHERE alive = 0;
                CREATE TABLE IF NOT EXISTS sync_parked(
                    name TEXT PRIMARY KEY, body BLOB NOT NULL, base BLOB NOT NULL
                ) WITHOUT ROWID;
                CREATE TABLE IF NOT EXISTS sync_blobs(
                    id TEXT NOT NULL, time INTEGER NOT NULL, device INTEGER NOT NULL, action INTEGER NOT NULL,
                    parts INTEGER NOT NULL DEFAULT 0, done INTEGER NOT NULL DEFAULT 0, size INTEGER NOT NULL DEFAULT 0,
                    round INTEGER NOT NULL DEFAULT 0,
                    PRIMARY KEY(id, time, device)
                ) WITHOUT ROWID;
                CREATE INDEX IF NOT EXISTS sync_blobs_time ON sync_blobs(time);
                CREATE TABLE IF NOT EXISTS sync_graves(
                    kind INTEGER NOT NULL, id TEXT NOT NULL, time INTEGER NOT NULL, device INTEGER NOT NULL, sequence INTEGER NOT NULL,
                    PRIMARY KEY(kind, id)
                ) WITHOUT ROWID;
                CREATE INDEX IF NOT EXISTS sync_graves_sequence ON sync_graves(sequence);
                CREATE TABLE IF NOT EXISTS sync_runs(start INTEGER PRIMARY KEY, id INTEGER NOT NULL);
                CREATE TABLE IF NOT EXISTS sync_state(key TEXT PRIMARY KEY, value BLOB) WITHOUT ROWID;
                INSERT OR IGNORE INTO sync_state(key, value) VALUES('sequence', 0);
                """)
            // Files of development builds were made before these columns.
            let columns = Set(try database.query("PRAGMA table_info(sync_blobs)") { $0.string(1) })
            for column in ["parts", "done", "size", "round"] where !columns.contains(column) {
                try database.execute("ALTER TABLE sync_blobs ADD COLUMN \(column) INTEGER NOT NULL DEFAULT 0")
            }
            try database.execute("PRAGMA user_version = \(Self.schemaVersion)")
        }
    }

    // MARK: Reading

    public func document(_ key: DocumentKey) throws -> Document? {
        try stored(key)?.document
    }

    public func documents(_ kind: DocumentKey.Kind) throws -> [(DocumentKey, Document)] {
        try database.query("SELECT id, body FROM sync_documents WHERE kind = ?", Int(kind.rawValue)) { row in
            (DocumentKey(kind, row.string(0)), try decode(row.data(1)))
        }
    }

    /// Documents that changed after `sequence`, in the order of their last change. Those that are
    /// gone come as empty ones.
    public func changes(after sequence: Int, limit: Int) throws -> [(sequence: Int, key: DocumentKey, document: Document)] {
        try rows(after: sequence, through: .max, limit: limit) { row in
            (row.int(0), DocumentKey(try kind(row.int(1)), row.string(2)), try row.optionalData(3).map(decode) ?? Document())
        }
    }

    /// Rows have the sequence, the kind, the id, the body and the floor. Those that are gone have no body.
    private func rows<T>(after sequence: Int, through end: Int, limit: Int, _ row: (Row) throws -> T) throws -> [T] {
        try database.query(
            """
            SELECT sequence, kind, id, body, time, device FROM (
                SELECT * FROM (
                    SELECT sequence, kind, id, body, 0 AS time, 0 AS device FROM sync_documents
                    WHERE sequence > ?1 AND sequence <= ?2 ORDER BY sequence LIMIT ?3)
                UNION ALL
                SELECT * FROM (
                    SELECT sequence, kind, id, NULL, time, device FROM sync_graves
                    WHERE sequence > ?1 AND sequence <= ?2 ORDER BY sequence LIMIT ?3)
            ) ORDER BY sequence LIMIT ?3
            """, sequence, end, limit, row: row)
    }

    /// Ids of documents that were here once and whose records no longer exist.
    public func goneIDs(_ kind: DocumentKey.Kind) throws -> [String] {
        try database.query("SELECT id FROM sync_graves WHERE kind = ?", Int(kind.rawValue)) { $0.string(0) }
    }

    /// Documents whose records no longer exist, as empty ones. The floor is the stamp of the delete, or of the
    /// content before it when the delete was not heard.
    func graves(_ kind: DocumentKey.Kind) throws -> [(DocumentKey, Document)] {
        try database.query("SELECT id, time, device FROM sync_graves WHERE kind = ?", Int(kind.rawValue)) { row in
            (DocumentKey(kind, row.string(0)), Document(floor: Self.stamp(row.int(1), row.int(2)), fields: []))
        }
    }

    private func kind(_ value: Int) throws -> DocumentKey.Kind {
        guard let kind = DocumentKey.Kind(rawValue: UInt8(clamping: value)) else { throw WireError.malformed }
        return kind
    }

    public func state(_ key: String) throws -> Data? {
        try database.first("SELECT value FROM sync_state WHERE key = ?", key) { $0.optionalData(0) } ?? nil
    }

    public func setState(_ key: String, _ value: Data?) throws {
        try database.run("INSERT INTO sync_state(key, value) VALUES(?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value", key, value)
    }

    /// For the tables that the app keeps beside the documents.
    public func read<T: Sendable>(_ body: @Sendable (Database) throws -> T) throws -> T {
        try body(database)
    }

    // MARK: What people do

    /// Changes documents as the person asked for. Writing a value that is already there
    /// changes nothing, so a caller may repeat itself.
    @discardableResult
    public func edit(at date: Date = Date(), _ body: @Sendable (inout Editor) throws -> Void) throws -> [Change] {
        try commit(origin: .person) { changes in
            var editor = Editor(milliseconds: UInt64(max(0, date.timeIntervalSince1970 * 1000)), clock: clock) { key in
                try self.known(key)
            }
            try body(&editor)
            clock = editor.clock
            for key in editor.order {
                guard let edit = editor.edits[key], edit.after != edit.before ?? Document() else { continue }
                let copiedNow = edit.after.field(Document.content)?.stamp != edit.before?.field(Document.content)?.stamp && edit.after.isAlive
                let copied = try copiedNow || (edit.after.isAlive && self.stored(key)?.copied == true)
                try write(key, edit.after, unsent: .now, copied: copied)
                let (old, new) = (edit.before.flatMap { Blob(of: key, $0) }, Blob(of: key, edit.after))
                if old != new {
                    if let old, let before = edit.before { try queue(old, .delete, Self.layout(key, before)) }
                    if let new { try queue(new, .upload, Self.layout(key, edit.after)) }
                }
                changes.append(Change(key: key, before: edit.before, after: edit.after, origin: .person))
            }
        }
    }

    public struct Editor {
        fileprivate var clock: HybridClock
        fileprivate var edits: [DocumentKey: (before: Document?, after: Document)] = [:]
        fileprivate var order: [DocumentKey] = []
        private let milliseconds: UInt64
        private let load: (DocumentKey) throws -> Document?

        fileprivate init(milliseconds: UInt64, clock: HybridClock, load: @escaping (DocumentKey) throws -> Document?) {
            self.milliseconds = milliseconds
            self.clock = clock
            self.load = load
        }

        public mutating func document(_ key: DocumentKey) throws -> Document {
            try open(key)
            return edits[key]?.after ?? Document()
        }

        /// - Parameter again: Write the value also when it is the same. A clip that is copied
        ///   again has to win over a delete on another device that is not known here yet.
        public mutating func set(_ key: DocumentKey, _ field: UInt8, to value: Data, again: Bool = false) throws {
            try open(key)
            guard again || edits[key]?.after[field] != value else { return }
            edits[key]?.after.set(field, to: value, at: clock.tick(milliseconds: milliseconds))
        }

        public mutating func delete(_ key: DocumentKey) throws {
            try open(key)
            guard edits[key]?.after.isAlive == true else { return }
            edits[key]?.after.delete(at: clock.tick(milliseconds: milliseconds))
        }

        private mutating func open(_ key: DocumentKey) throws {
            guard edits[key] == nil else { return }
            let known = try load(key)
            edits[key] = (known, known ?? Document())
            order.append(key)
        }
    }

    // MARK: Sending

    public enum Urgency: Int, Sendable {
        case now = 1
        /// Another device that is nearby has it too and will most likely send it first.
        case later = 2
        /// The record is right, but sealed with a suite that this device would not use any more.
        case whenever = 3
    }

    public struct Outgoing: Sendable {
        public let name: String
        public let key: DocumentKey
        public let document: Document
        /// What the cloud gave out with the version that the document includes.
        public let base: Data?
        fileprivate let baseRevision: Int
    }

    /// The newest changes come first.
    public func unsentNames(_ urgency: Urgency = .later, limit: Int = .max) throws -> [String] {
        // An extension that does not have the key writes without names.
        if let sealer { try nameRows(with: sealer) }
        return try database.query(
            "SELECT name FROM sync_documents WHERE unsent BETWEEN 1 AND ? AND name IS NOT NULL ORDER BY sequence DESC LIMIT ?",
            urgency.rawValue, limit
        ) { $0.string(0) }
    }

    /// The document of a record, or nil when there is nothing to send.
    public func outgoing(_ name: String) throws -> Outgoing? {
        guard let entry = try stored(named: name), entry.unsent > 0 else { return nil }
        return Outgoing(name: name, key: entry.key, document: entry.document, base: entry.base, baseRevision: entry.baseRevision)
    }

    /// The cloud saved it. The answer counts only when no fetch changed the base meanwhile:
    /// change tags have no order, so nothing else tells an old answer from a new one.
    public func confirm(_ sent: Outgoing, base: Data) throws {
        try database.transaction {
            guard let entry = try stored(sent.key), entry.baseRevision == sent.baseRevision else { return }
            let same = entry.document == sent.document
            try database.run(
                """
                UPDATE sync_documents SET base = ?, base_revision = base_revision + 1, unsent = ?, copied = ?
                WHERE kind = ? AND id = ?
                """,
                base, same ? 0 : entry.unsent, same ? false : entry.copied, Int(sent.key.kind.rawValue), sent.key.id)
        }
    }

    /// The cloud has a newer version that is damaged. What is here takes its place.
    public func replace(_ sent: Outgoing, base: Data) throws {
        try database.run(
            "UPDATE sync_documents SET base = ?, base_revision = base_revision + 1 WHERE kind = ? AND id = ? AND base_revision = ?",
            base, Int(sent.key.kind.rawValue), sent.key.id, sent.baseRevision)
    }

    // MARK: Receiving

    public struct Incoming: Sendable {
        public let name: String
        public let key: DocumentKey
        public let document: Document
        public let base: Data?
        /// Whether the record should be sealed again when there is time.
        let isOutdated: Bool

        public init(name: String, key: DocumentKey, document: Document, base: Data?) {
            self.init(name: name, key: key, document: document, base: base, isOutdated: false)
        }

        init(name: String, key: DocumentKey, document: Document, base: Data?, isOutdated: Bool) {
            self.name = name
            self.key = key
            self.document = document
            self.base = base
            self.isOutdated = isOutdated
        }
    }

    /// Takes in versions from the cloud. `state` is stored with them, so that a crash leaves
    /// both or none.
    @discardableResult
    public func merge(_ incoming: [Incoming], state: (key: String, value: Data)? = nil, now: Date = Date()) throws -> [Change] {
        let nowMilliseconds = Self.milliseconds(now)
        return try commit(origin: .sync) { changes in
            for item in incoming {
                guard HybridClock.isWithinDrift(item.document.newest, now: nowMilliseconds),
                    Clip.Content.hasValidLayout(item.key, item.document) else { continue }
                let entry = try stored(item.key)
                let merged = (try known(item.key, entry) ?? Document()).joined(with: item.document)
                clock.observe(item.document.newest, now: nowMilliseconds)
                try write(
                    item.key, merged, isNews: merged != entry?.document, unsent: merged != item.document ? .now : item.isOutdated ? .whenever : nil,
                    copied: merged != item.document && entry?.copied == true, name: item.name, base: .some(item.base))
                try clearBlob(item.key, of: entry?.document, replacedIn: merged)
                try clearBlob(item.key, of: item.document, replacedIn: merged, always: true)
                if merged != entry?.document {
                    changes.append(Change(key: item.key, before: entry?.document, after: merged, origin: .sync))
                }
            }
            if let state { try setState(state.key, state.value) }
        }
    }

    /// A newer client may support this layout. A conflict must leave the server copy intact.
    struct UnsupportedLayout: Error {}

    /// The cloud refused a save because it had a newer version.
    @discardableResult
    public func resolve(_ sent: Outgoing, with incoming: Incoming, now: Date = Date()) throws -> [Change] {
        guard let entry = try stored(sent.key), entry.baseRevision == sent.baseRevision else { return [] }
        guard Clip.Content.hasValidLayout(incoming.key, incoming.document) else { throw UnsupportedLayout() }
        return try merge([incoming], now: now)
    }

    /// Takes in documents that another device handed over directly.
    @discardableResult
    public func receive(_ documents: [(DocumentKey, Document)], now: Date = Date()) throws -> [Change] {
        try receive(documents, upTo: nil, now: now).changes
    }

    /// - Parameter upTo: How far the changes of that device are here with these documents. It is stored
    ///   with them, so that a crash leaves both or none.
    /// - Returns: Also the numbers of changes the other device has in the same version and the indices of rejected documents.
    func receive(
        _ documents: [(DocumentKey, Document)], upTo: (device: String, place: Place)?, now: Date = Date()
    ) throws -> (changes: [Change], heard: [Int], rejected: Set<Int>) {
        let nowMilliseconds = Self.milliseconds(now)
        let horizon = Self.horizon(now)
        var heard: [Int] = []
        var rejected: Set<Int> = []
        let changes = try commit(origin: .sync) { changes in
            for (index, (key, document)) in documents.enumerated() {
                guard HybridClock.isWithinDrift(document.newest, now: nowMilliseconds), Clip.Content.hasValidLayout(key, document) else {
                    rejected.insert(index)
                    continue
                }
                let entry = try stored(key)
                let known = try known(key, entry) ?? Document()
                let merged = known.joined(with: document)
                clock.observe(document.newest, now: nowMilliseconds)
                guard merged != known else { continue }
                if entry == nil, merged.fields.isEmpty, merged.floor.milliseconds <= horizon {
                    // An old delete of something that is not here has no record any more.
                    try bury(key, floor: merged.floor)
                } else {
                    let copied = merged.isAlive && (entry?.copied == true || merged.field(Document.content) != entry?.document.field(Document.content))
                    try write(key, merged, unsent: entry?.unsent == Urgency.now.rawValue ? .now : .later, copied: copied)
                    try clearBlob(key, of: entry?.document, replacedIn: merged)
                    changes.append(Change(key: key, before: entry?.document, after: merged, origin: .sync))
                }
                if merged == document { heard.append(try lastSequence()) }
            }
            if let upTo, rejected.isEmpty { try setState(Self.seenKey(upTo.device), upTo.place.encoded) }
        }
        return (changes, heard, rejected)
    }

    /// Records that no longer exist. Only old tombstones are ever removed, so the clip was
    /// deleted while this device was away. A clip that was copied since, or that is not old, was
    /// not meant: it stays and is sent again.
    @discardableResult
    public func gone(_ names: [String], state: (key: String, value: Data)? = nil, now: Date = Date()) throws -> [Change] {
        let horizon = Self.horizon(now)
        return try commit(origin: .sync) { changes in
            for name in names {
                try database.run("DELETE FROM sync_parked WHERE name = ?", name)
                guard let entry = try stored(named: name) else { continue }
                let isRecent = entry.document.field(Document.content).map { $0.stamp.milliseconds > horizon } ?? false
                if entry.copied || (entry.base == nil && entry.unsent > 0) || isRecent {
                    try write(entry.key, entry.document, isNews: false, unsent: .now, copied: entry.copied, base: .some(nil))
                } else {
                    // The delete came after the content that is here. When exactly is not known any more.
                    try bury(entry.key, floor: entry.document.field(Document.content)?.stamp ?? entry.document.floor)
                    changes.append(Change(key: entry.key, before: entry.document, after: Document(), origin: .sync))
                }
            }
            if let state { try setState(state.key, state.value) }
        }
    }

    /// Keeps of a document only when it was deleted. A device that was away for long cannot bring it
    /// back with that.
    private func bury(_ key: DocumentKey, floor: Stamp) throws {
        try database.run("DELETE FROM sync_documents WHERE kind = ? AND id = ?", Int(key.kind.rawValue), key.id)
        if key.kind == .clip {
            try database.run(
                "UPDATE sync_blobs SET action = 2, round = round + 1 WHERE id = ? AND (action = ? OR (action = ? AND done > 0))",
                key.id, Self.sent, Self.missing)
            try database.run("DELETE FROM sync_blobs WHERE id = ? AND action = ? AND done = 0", key.id, Self.missing)
        }
        let (time, device) = Self.columns(of: floor)
        try database.run(
            "INSERT OR REPLACE INTO sync_graves(kind, id, time, device, sequence) VALUES(?, ?, ?, ?, ?)",
            Int(key.kind.rawValue), key.id, time, device, nextSequence())
    }

    /// Record names that this replica believes exist in the cloud, including parked records.
    func syncedRecordNames() throws -> Set<String> {
        let synced = try database.query("SELECT name FROM sync_documents WHERE base IS NOT NULL AND name IS NOT NULL") { $0.string(0) }
        let parked = try database.query("SELECT name FROM sync_parked") { $0.string(0) }
        return Set(synced + parked)
    }

    /// Records of deleted documents that every device has had time to see.
    /// Excludes any record with a newer unreadable or future-dated server version parked in `sync_parked`.
    public func expiredTombstones(before date: Date, limit: Int) throws -> [String] {
        let horizon = Self.milliseconds(date)
        let expired = try database.query(
            """
            SELECT name, body FROM sync_documents
            WHERE alive = 0 AND unsent = 0 AND base IS NOT NULL AND name IS NOT NULL
              AND name NOT IN (SELECT name FROM sync_parked)
            """
        ) { row -> String? in
            let document = try decode(row.data(1))
            return !document.isAlive && document.newest.milliseconds < horizon ? row.string(0) : nil
        }
        return Array(expired.lazy.compactMap { $0 }.prefix(limit))
    }

    private static func horizon(_ now: Date) -> UInt64 { milliseconds(now.addingTimeInterval(-tombstoneLifetime)) }

    private static func milliseconds(_ date: Date) -> UInt64 {
        UInt64(min(max(0, date.timeIntervalSince1970 * 1000), 0xFFFF_FFFF_FFFF))
    }

    // MARK: Blobs

    /// The large data of one copy of a clip. A clip that is copied again has new data, so clearing
    /// away the old cannot hit the new.
    public struct Blob: Hashable, Sendable {
        public let id: String
        public let stamp: Stamp

        init(id: String, stamp: Stamp) {
            self.id = id
            self.stamp = stamp
        }

        /// Nil when the clip is deleted or all of it is in the document.
        init?(of key: DocumentKey, _ document: Document) {
            guard key.kind == .clip, let stamp = document.field(Document.content)?.stamp,
                Clip(id: key.id, document)?.content.blob != nil
            else { return nil }
            self.init(id: key.id, stamp: stamp)
        }
    }

    public struct BlobTask: Hashable, Sendable {
        public enum Action: Int, Sendable { case upload = 1, delete = 2 }

        public let blob: Blob
        public let action: Action
        /// How many parts the data has in iCloud.
        public let parts: Int
        /// How many parts of an upload iCloud has, counted from the first.
        public let done: Int
        /// Bytes of the data.
        public let size: Int
        /// Grows when the upload begins anew, so that a part that was on its way before is not counted.
        let round: Int

        init(blob: Blob, action: Action, parts: Int = 1, done: Int = 0, size: Int = 0, round: Int = 0) {
            (self.blob, self.action, self.parts, self.done, self.size, self.round) = (blob, action, parts, done, size, round)
        }
    }

    /// A row of `sync_blobs` that is no task: all parts of a copy that belongs to the clip were sent or confirmed
    /// in iCloud. The device keeps it until the copy loses, and then deletes the parts.
    private static let sent = 3
    /// A row of `sync_blobs` deferred because neither this device nor iCloud has the remaining parts yet.
    /// Promoted back to `.upload` once the original becomes available locally.
    private static let missing = 4

    /// The data that belongs to the clip now.
    public func blob(of id: String) throws -> Blob? {
        let key = DocumentKey(.clip, id)
        return try document(key).flatMap { Blob(of: key, $0) }
    }

    /// How large the data is, or nil when it does not belong to the clip any more.
    func size(of blob: Blob) throws -> Int? {
        try layout(of: blob)?.size
    }

    /// Size and parts of the data, or nil when it does not belong to the clip any more.
    func layout(of blob: Blob) throws -> Clip.Blob? {
        let key = DocumentKey(.clip, blob.id)
        guard let document = try document(key), Blob(of: key, document) == blob else { return nil }
        return Self.layout(key, document)
    }

    private static func layout(_ key: DocumentKey, _ document: Document) -> Clip.Blob? {
        Clip(id: key.id, document)?.content.blob
    }

    /// What is still to do for large data, the newest first.
    public func blobTasks(limit: Int = .max) throws -> [BlobTask] {
        try database.query(
            "SELECT id, time, device, action, parts, done, size, round FROM sync_blobs WHERE action IN (1, 2) ORDER BY time DESC LIMIT ?", limit
        ) { row in
            BlobTask(
                blob: Blob(id: row.string(0), stamp: Self.stamp(row.int(1), row.int(2))), action: BlobTask.Action(rawValue: row.int(3)) ?? .upload,
                parts: row.int(4), done: row.int(5), size: row.int(6), round: row.int(7))
        }
    }

    /// Copies whose originals iCloud does not have yet, including those deferred while waiting for a local file.
    public func unsentBlobs() throws -> [Blob] {
        try database.query("SELECT id, time, device FROM sync_blobs WHERE action IN (1, ?)", Self.missing) { row in
            Blob(id: row.string(0), stamp: Self.stamp(row.int(1), row.int(2)))
        }
    }

    /// Bytes of originals that iCloud does not have yet, as far as this device has to send them.
    public func blobBytesLeft() throws -> Int {
        try blobProgress(upTo: .max).moving
    }

    /// One snapshot of the upload queue. The network limit applies to the whole original, even after a partial upload.
    func blobProgress(upTo limit: Int) throws -> (count: Int, moving: Int, waiting: Int) {
        try database.first(
            """
            SELECT COUNT(*), TOTAL(bytes) FILTER (WHERE size <= ?), TOTAL(bytes) FILTER (WHERE size > ?)
            FROM (SELECT size, size - size * done / MAX(parts, 1) AS bytes FROM sync_blobs WHERE action = 1)
            """, limit, limit
        ) { ($0.int(0), Int($0.double(1)), Int($0.double(2))) } ?? (0, 0, 0)
    }

    /// Whether `blobTasks` holds every original that iCloud lacks and that this device has to send: no document waits to
    /// be sent, and the originals were looked for in iCloud since the key or its suite changed. Until then a copy that
    /// came from another device may be the only one.
    public func knowsUnsentBlobs() throws -> Bool {
        try unsentNames(.later, limit: 1).isEmpty && state("cloud.checked-blobs") != nil
    }

    /// iCloud has the parts of an upload up to `count`. Counts only when the task is still the same and nothing
    /// else was counted meanwhile.
    ///
    /// - Returns: The task as it is now, or nil when the answer does not count.
    func saved(_ task: BlobTask, through count: Int) throws -> BlobTask? {
        try Task.checkCancellation()
        let (time, device) = Self.columns(of: task.blob.stamp)
        let changed = try database.run(
            "UPDATE sync_blobs SET done = ? WHERE id = ? AND time = ? AND device = ? AND action = 1 AND done = ? AND round = ?",
            count, task.blob.id, time, device, task.done, task.round)
        guard changed > 0 else { return nil }
        return BlobTask(blob: task.blob, action: task.action, parts: task.parts, done: count, size: task.size, round: task.round)
    }

    /// Count a page only if the delete was neither restarted nor advanced while it was in flight.
    func deletedSuffix(of task: BlobTask, remaining: Int) throws {
        try Task.checkCancellation()
        let (time, device) = Self.columns(of: task.blob.stamp)
        try database.run(
            "UPDATE sync_blobs SET parts = ? WHERE id = ? AND time = ? AND device = ? AND action = 2 AND parts = ? AND round = ?",
            remaining, task.blob.id, time, device, task.parts, task.round)
    }

    /// The clip may have changed while its data was under way. Then the data goes again.
    public func finish(_ task: BlobTask) throws {
        try Task.checkCancellation()
        try database.transaction {
            let (time, device) = Self.columns(of: task.blob.stamp)
            let row = "id = ? AND time = ? AND device = ?"
            switch task.action {
            case .delete:
                try database.run("DELETE FROM sync_blobs WHERE \(row) AND action = 2 AND parts = ? AND round = ?",
                                 task.blob.id, time, device, task.parts, task.round)
            case .upload:
                if try blob(of: task.blob.id) == task.blob {
                    try database.run("UPDATE sync_blobs SET action = ? WHERE \(row) AND action = 1 AND round = ?", Self.sent, task.blob.id, time, device, task.round)
                } else {
                    try database.run("DELETE FROM sync_blobs WHERE \(row) AND action = 1", task.blob.id, time, device)
                    try queue(task.blob, .delete, parts: task.parts, size: task.size)
                }
            }
        }
    }

    /// Defers an upload when neither this device nor iCloud has the remaining parts yet. Unlike `finish`, this
    /// does not mark the copy as sent and can be resumed once the original becomes available locally.
    func deferMissing(_ task: BlobTask) throws {
        try Task.checkCancellation()
        guard task.action == .upload else { return }
        try database.transaction {
            let (time, device) = Self.columns(of: task.blob.stamp)
            let row = "id = ? AND time = ? AND device = ?"
            if try blob(of: task.blob.id) == task.blob {
                try database.run(
                    "UPDATE sync_blobs SET action = ? WHERE \(row) AND action = 1 AND round = ?",
                    Self.missing, task.blob.id, time, device, task.round)
            } else {
                try database.run("DELETE FROM sync_blobs WHERE \(row) AND action = 1", task.blob.id, time, device)
                try queue(task.blob, .delete, parts: task.parts, size: task.size)
            }
        }
    }

    /// Moves a previously deferred missing-source upload for the current clip back to the upload queue.
    @discardableResult
    func promoteMissingBlob(_ id: String) throws -> Bool {
        guard let current = try blob(of: id) else { return false }
        let (time, device) = Self.columns(of: current.stamp)
        let changed = try database.run(
            "UPDATE sync_blobs SET action = 1, round = round + 1 WHERE id = ? AND time = ? AND device = ? AND action = ?",
            current.id, time, device, Self.missing)
        return changed > 0
    }

    /// Clip ids whose uploads are waiting for their original to appear locally.
    func missingBlobIDs() throws -> [String] {
        try database.query("SELECT DISTINCT id FROM sync_blobs WHERE action = ?", Self.missing) { $0.string(0) }
    }

    private func queue(_ blob: Blob, _ action: BlobTask.Action, _ layout: Clip.Blob?) throws {
        try queue(blob, action, parts: layout?.parts ?? 0, size: layout?.size ?? 0)
    }

    /// Begins a task anew. One that was on its way under the same name does not count any more.
    private func queue(_ blob: Blob, _ action: BlobTask.Action, parts: Int, size: Int, done: Int = 0) throws {
        let (time, device) = Self.columns(of: blob.stamp)
        try database.run(
            """
            INSERT INTO sync_blobs(id, time, device, action, parts, done, size) VALUES(?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id, time, device) DO UPDATE SET
                action = excluded.action, parts = excluded.parts, done = excluded.done, size = excluded.size, round = round + 1
            """, blob.id, time, device, action.rawValue, parts, done, size)
    }

    private static func columns(of stamp: Stamp) -> (Int, Int) { (Int(stamp.time), Int(Int64(bitPattern: stamp.device))) }

    private static func stamp(_ time: Int, _ device: Int) -> Stamp { Stamp(time: UInt64(time), device: UInt64(bitPattern: Int64(device))) }

    /// Clears away the data of a version that lost: the device that made it does that, the one that sent it,
    /// and the one whose version takes the place of another on the server.
    private func clearBlob(_ key: DocumentKey, of old: Document?, replacedIn merged: Document, always: Bool = false) throws {
        guard key.kind == .clip, let stamp = old?.field(Document.content)?.stamp, stamp != merged.field(Document.content)?.stamp,
            let old, let blob = Blob(of: key, old)
        else { return }
        if try always || stamp.device == device || hasSent(blob) {
            try queue(blob, .delete, Self.layout(key, old))
        } else {
            let (time, device) = Self.columns(of: blob.stamp)
            try database.run("DELETE FROM sync_blobs WHERE id = ? AND time = ? AND device = ? AND action = ? AND done = 0", blob.id, time, device, Self.missing)
        }
    }

    private func hasSent(_ blob: Blob) throws -> Bool {
        let (time, device) = Self.columns(of: blob.stamp)
        return try database.first(
            "SELECT 1 FROM sync_blobs WHERE id = ? AND time = ? AND device = ? AND (action = ? OR (action = ? AND done > 0))",
            blob.id, time, device, Self.sent, Self.missing) { _ in true } ?? false
    }

    /// Check cancellation on the actor that commits the cursor and completion flag together.
    func setBlobCheck(after id: String?, complete: Bool) throws {
        try database.transaction {
            try Task.checkCancellation()
            try setState(CloudLink.StateKey.checkingBlobs, try id.map { try JSONEncoder().encode($0) })
            try setState(CloudLink.StateKey.checkedBlobs, complete ? Data([1]) : nil)
        }
    }

    /// Titles and tags change a clip's sequence but leave its place in the primary key unchanged.
    func blobPage(after id: String?, limit: Int) throws -> (last: String?, copies: [(blob: Blob, parts: Int)]) {
        let kind = Int(DocumentKey.Kind.clip.rawValue)
        let lower = id == nil ? ">=" : ">"
        let page = try database.query(
            "SELECT id, body FROM sync_documents WHERE kind = ? AND id \(lower) ? ORDER BY id LIMIT ?", kind, id ?? "", limit
        ) { row -> (String, (Blob, Int)?) in
            let key = DocumentKey(.clip, row.string(0))
            let document = try decode(row.data(1))
            guard let stamp = document.field(Document.content)?.stamp, let layout = Self.layout(key, document) else { return (key.id, nil) }
            return (key.id, (Blob(id: key.id, stamp: stamp), layout.parts))
        }
        var copies: [(Blob, Int)] = []
        var available = Clip.Blob.partCounts.upperBound
        var last = id
        for (next, copy) in page {
            if let copy {
                guard copy.1 <= available else { return (last, copies) }
                available -= copy.1
                copies.append(copy)
            }
            last = next
        }
        if page.count == limit, let last,
            try database.first("SELECT 1 FROM sync_documents WHERE kind = ? AND id > ?", kind, last, row: { _ in true }) != nil
        {
            return (last, copies)
        }
        return (nil, copies)
    }

    /// All large data that belongs to a clip now.
    func blobs() throws -> [(blob: Blob, layout: Clip.Blob)] {
        try documents(.clip).compactMap { key, document in
            guard let blob = Blob(of: key, document), let layout = Self.layout(key, document) else { return nil }
            return (blob, layout)
        }
    }

    /// Whether a clip with large data came from a device that has not sent it to the cloud so far.
    func hasLateBlobs() throws -> Bool {
        try unsentNames(.later).contains { name in
            guard let entry = try stored(named: name), entry.unsent == Urgency.later.rawValue else { return false }
            return Blob(of: entry.key, entry.document) != nil
        }
    }

    /// Sends data that the cloud turned out not to have, from the first part that it lacks, if this device has it.
    /// An upload that is under way goes on from where it is, or from there when that is earlier.
    func sendAgain(_ missing: [(blob: Blob, from: Int)]) throws {
        try database.transaction {
            for (blob, from) in missing {
                guard let layout = try layout(of: blob) else { continue }
                let (time, device) = Self.columns(of: blob.stamp)
                let done = try database.first(
                    "SELECT done FROM sync_blobs WHERE id = ? AND time = ? AND device = ? AND action = 1", blob.id, time, device) { $0.int(0) }
                if let done {
                    guard done > from else { continue }
                    try database.run(
                        "UPDATE sync_blobs SET done = ? WHERE id = ? AND time = ? AND device = ? AND action = 1", from, blob.id, time, device)
                } else {
                    try queue(blob, .upload, parts: layout.parts, size: layout.size, done: from)
                }
            }
        }
    }

    /// The cloud has no data any more. Devices that have the original of a clip send it again, from the first
    /// part. The parts of every other copy that this device had to do with are deleted: one of them may still be
    /// on its way, and may arrive in the empty cloud.
    private func queueAllBlobs() throws {
        let current = try blobs()
        let wanted = Set(current.map(\.blob))
        let rows = try database.query("SELECT id, time, device, parts, size, action, done FROM sync_blobs") {
            (blob: Blob(id: $0.string(0), stamp: Self.stamp($0.int(1), $0.int(2))), parts: $0.int(3), size: $0.int(4), action: $0.int(5), done: $0.int(6))
        }
        for row in rows where !wanted.contains(row.blob) {
            // A legacy layout can be unreadable even though the same copy is still current.
            if row.parts > Clip.Blob.partCounts.upperBound,
                try document(DocumentKey(.clip, row.blob.id))?.field(Document.content)?.stamp == row.blob.stamp
            {
                try queue(row.blob, .upload, parts: row.parts, size: row.size)
            } else if row.action == Self.missing && row.done == 0 {
                let (time, device) = Self.columns(of: row.blob.stamp)
                try database.run("DELETE FROM sync_blobs WHERE id = ? AND time = ? AND device = ? AND action = ? AND done = 0", row.blob.id, time, device, Self.missing)
            } else {
                try queue(row.blob, .delete, parts: row.parts, size: row.size)
            }
        }
        for (blob, layout) in current { try queue(blob, .upload, layout) }
    }

    // MARK: Keys

    /// Names the records. With another key all names are new and the cloud has none of them. With another
    /// suite the names stay, and the records are sealed again when there is time.
    public func adopt(_ sealer: Sealer) throws {
        self.sealer = sealer
        let known = try state("key").flatMap { String(data: $0, encoding: .utf8) }
        let suite = Data(String(sealer.suite.rawValue).utf8)
        try database.transaction {
            if known != sealer.key.id {
                try database.run("UPDATE sync_documents SET name = NULL, base = NULL, base_revision = base_revision + 1, unsent = 1")
                try database.run("DELETE FROM sync_parked")
                try database.run("DELETE FROM sync_state WHERE key LIKE 'cloud.%'")
                try queueAllBlobs()
                try setState("key", Data(sealer.key.id.utf8))
            } else if try state("suite") != suite {
                try database.run("UPDATE sync_documents SET unsent = ? WHERE unsent = 0 AND base IS NOT NULL", Urgency.whenever.rawValue)
                try setState(CloudLink.StateKey.checkingBlobs, nil)
                try setState(CloudLink.StateKey.checkedBlobs, nil)
            }
            try setState("suite", suite)
            try nameRows(with: sealer)
        }
    }

    private func nameRows(with sealer: Sealer) throws {
        let unnamed = try database.query("SELECT kind, id FROM sync_documents WHERE name IS NULL") {
            DocumentKey(try kind($0.int(0)), $0.string(1))
        }
        guard !unnamed.isEmpty else { return }
        try database.transaction {
            for key in unnamed {
                try database.run(
                    "UPDATE sync_documents SET name = ? WHERE kind = ? AND id = ?", sealer.name(of: key), Int(key.kind.rawValue), key.id)
            }
        }
    }

    /// Keeps a record that cannot be read yet, for when its key or a newer Deck is here.
    /// Bumps `base_revision` on any matching local row so a stale in-flight conflict `resolve` cannot overwrite it.
    public func park(_ name: String, body: Data, base: Data) throws {
        try database.transaction {
            try database.run(
                "INSERT INTO sync_parked(name, body, base) VALUES(?, ?, ?) ON CONFLICT(name) DO UPDATE SET body = excluded.body, base = excluded.base",
                name, body, base)
            try database.run("UPDATE sync_documents SET base_revision = base_revision + 1 WHERE name = ?", name)
        }
    }

    public func parked() throws -> [(name: String, body: Data, base: Data)] {
        try database.query("SELECT name, body, base FROM sync_parked") { ($0.string(0), $0.data(1), $0.data(2)) }
    }

    public func unpark(_ name: String) throws {
        try database.run("DELETE FROM sync_parked WHERE name = ?", name)
    }

    /// Removes a parked record only if it still holds the exact `body` that was opened, preserving newer parked versions.
    func unpark(_ name: String, ifBodyEquals body: Data) throws {
        try database.run("DELETE FROM sync_parked WHERE name = ? AND body = ?", name, body)
    }

    /// Forgets what is known of the cloud, after its zone was deleted or the account changed.
    /// The documents stay and count as unsent.
    public func forgetCloud() throws {
        try database.transaction {
            try database.run("UPDATE sync_documents SET base = NULL, base_revision = base_revision + 1, unsent = 1")
            try database.run("DELETE FROM sync_parked")
            try database.run("DELETE FROM sync_state WHERE key LIKE 'cloud.%'")
            try queueAllBlobs()
        }
    }

    // MARK: Catching up directly

    /// How far the changes of a device were read, and the state of its file in which that is true.
    struct Place: Hashable, Sendable {
        let run: UInt64
        let last: Int
        let upTo: Int
    }

    struct News: Sendable {
        var entries: [(sequence: Int, key: DocumentKey, document: Document)] = []
        /// All changes up to here are in `entries`, or have nothing to say any more.
        var end = 0
        /// For the other device, when it has everything up to `end`.
        var place: Place?
    }

    /// Changes for another device, with the floors of documents that are gone.
    ///
    /// - Parameter size: About how many bytes to read at most.
    func news(after sequence: Int, through end: Int = .max, limit: Int, size: Int) throws -> News {
        var news = News()
        var left = size
        var isWhole = true
        let last = try lastSequence()
        let rows = try rows(after: sequence, through: end, limit: limit) { row -> Int? in
            guard left > 0 else {
                isWhole = false
                return nil
            }
            let body = row.optionalData(3)
            left -= (body?.count ?? 0) + 100
            let floor = Document(floor: Self.stamp(row.int(4), row.int(5)), fields: [])
            news.entries.append((row.int(0), DocumentKey(try kind(row.int(1)), row.string(2)), try body.map(decode) ?? floor))
            return row.int(0)
        }
        news.end = isWhole && rows.count < limit ? min(end, last) : news.entries.last?.sequence ?? sequence
        news.place = try place(upTo: news.end)
        return news
    }

    /// Nil as long as nothing was ever written.
    func place(upTo end: Int) throws -> Place? {
        let last = try lastSequence()
        return try database.first("SELECT id FROM sync_runs ORDER BY start DESC LIMIT 1") { row in
            Place(run: UInt64(bitPattern: Int64(row.int(0))), last: last, upTo: end)
        }
    }

    /// The number of the last change, as `changes(after:limit:)` counts them.
    public func lastSequence() throws -> Int {
        try database.first("SELECT value FROM sync_state WHERE key = 'sequence'") { $0.int(0) } ?? 0
    }

    /// How far the changes of another device are here.
    func seen(_ device: String) throws -> Place? {
        try state(Self.seenKey(device)).flatMap(Place.init(encoded:))
    }

    private static func seenKey(_ device: String) -> String { "seen." + device }

    /// Where to go on with a device that has seen so much. From the beginning, when this file is an
    /// older copy of the one that gave out the place, or a new one.
    func resume(_ place: Place?) throws -> Int {
        guard let place, let start = try database.first("SELECT start FROM sync_runs WHERE id = ?", Int(Int64(bitPattern: place.run)), row: { $0.int(0) })
        else { return 0 }
        let next = try database.first("SELECT start FROM sync_runs WHERE start > ? ORDER BY start LIMIT 1", start) { $0.int(0) }
        return try place.last <= next ?? lastSequence() ? place.upTo : 0
    }

    /// Stands for one version of one document.
    static func digest(_ key: DocumentKey, _ document: Document) -> UInt64 {
        digest(Int(key.kind.rawValue), key.id, document.encoded())
    }

    private static func digest(_ kind: Int, _ id: String, _ body: Data) -> UInt64 {
        var hash = SHA256()
        hash.update(data: Data("\(kind) \(id) ".utf8))
        hash.update(data: body)
        return hash.finalize().prefix(8).reduce(0) { $0 << 8 | UInt64($1) }
    }

    /// The digests of all versions that are here.
    func digests() throws -> Set<UInt64> {
        var digests: Set<UInt64> = []
        _ = try database.query("SELECT kind, id, body FROM sync_documents") { row in
            digests.insert(Self.digest(row.int(0), row.string(1), try protection?.open(row.data(2)) ?? row.data(2)))
        }
        _ = try database.query("SELECT kind, id, time, device FROM sync_graves") { row in
            digests.insert(Self.digest(row.int(0), row.string(1), Document(floor: Self.stamp(row.int(2), row.int(3)), fields: []).encoded()))
        }
        return digests
    }

    // MARK: Storage

    private struct Entry {
        let key: DocumentKey
        let document: Document
        let unsent: Int
        let copied: Bool
        let base: Data?
        let baseRevision: Int
    }

    private static let columns = "kind, id, body, unsent, copied, base, base_revision"

    private func stored(_ key: DocumentKey) throws -> Entry? {
        try database.first(
            "SELECT \(Self.columns) FROM sync_documents WHERE kind = ? AND id = ?", Int(key.kind.rawValue), key.id, row: entry)
    }

    /// What is known of a document, also when its record is gone.
    private func known(_ key: DocumentKey) throws -> Document? { try known(key, stored(key)) }

    private func known(_ key: DocumentKey, _ entry: Entry?) throws -> Document? {
        try entry?.document ?? database.first("SELECT time, device FROM sync_graves WHERE kind = ? AND id = ?", Int(key.kind.rawValue), key.id) { row in
            Document(floor: Self.stamp(row.int(0), row.int(1)), fields: [])
        }
    }

    private func stored(named name: String) throws -> Entry? {
        try database.first("SELECT \(Self.columns) FROM sync_documents WHERE name = ?", name, row: entry)
    }

    private func entry(_ row: Row) throws -> Entry {
        Entry(
            key: DocumentKey(try kind(row.int(0)), row.string(1)), document: try decode(row.data(2)), unsent: row.int(3), copied: row.int(4) != 0,
            base: row.optionalData(5), baseRevision: row.int(6))
    }

    private func decode(_ body: Data) throws -> Document {
        try Document(decoding: try protection?.open(body) ?? body)
    }

    /// - Parameters:
    ///   - isNews: False when this version was here before. Nobody who reads changes hears of it again.
    ///   - base: Nil to leave what is known of the cloud as it is.
    private func write(
        _ key: DocumentKey, _ document: Document, isNews: Bool = true, unsent: Urgency?, copied: Bool, name: String? = nil, base: Data?? = nil
    ) throws {
        guard isNews else {
            try database.run(
                "UPDATE sync_documents SET name = COALESCE(?, name), unsent = ?, copied = ? WHERE kind = ? AND id = ?",
                name, unsent?.rawValue ?? 0, copied, Int(key.kind.rawValue), key.id)
            return try setBase(base, of: key)
        }
        let body = document.encoded()
        try database.run("DELETE FROM sync_graves WHERE kind = ? AND id = ?", Int(key.kind.rawValue), key.id)
        try database.run(
            """
            INSERT INTO sync_documents(kind, id, name, body, unsent, copied, alive, sequence) VALUES(?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(kind, id) DO UPDATE SET name = COALESCE(excluded.name, name), body = excluded.body,
                unsent = excluded.unsent, copied = excluded.copied, alive = excluded.alive, sequence = excluded.sequence
            """,
            Int(key.kind.rawValue), key.id, name ?? sealer?.name(of: key), try protection?.seal(body) ?? body, unsent?.rawValue ?? 0, copied,
            document.isAlive, nextSequence())
        try setBase(base, of: key)
    }

    private func setBase(_ base: Data??, of key: DocumentKey) throws {
        guard let base else { return }
        try database.run(
            "UPDATE sync_documents SET base = ?, base_revision = base_revision + 1 WHERE kind = ? AND id = ?", base, Int(key.kind.rawValue), key.id)
    }

    /// How many runs of the app are remembered. A device that was away for longer begins anew.
    private static let runLimit = 1000

    /// Never gives a number twice, also when the row that had the last one is gone. The first one of
    /// every run of the app is marked: a file that is replaced by an older copy belongs to another run
    /// from then on. See `resume`.
    private func nextSequence() throws -> Int {
        if !isMarked {
            isMarked = true
            let run = Int(Int64(bitPattern: UInt64.random(in: .min ... .max)))
            try database.run("INSERT OR REPLACE INTO sync_runs(start, id) VALUES(?, ?)", lastSequence(), run)
            try database.run("DELETE FROM sync_runs WHERE start <= (SELECT start FROM sync_runs ORDER BY start DESC LIMIT 1 OFFSET ?)", Self.runLimit)
        }
        return try database.first("UPDATE sync_state SET value = value + 1 WHERE key = 'sequence' RETURNING value") { $0.int(0) } ?? 0
    }

    private func commit(origin: Origin, _ body: (inout [Change]) throws -> Void) throws -> [Change] {
        let before = (clock, isMarked)
        var changes: [Change] = []
        do {
            try database.transaction {
                // An extension of the app may have written since, with the same device number.
                let stored = try database.first("SELECT value FROM sync_state WHERE key = 'clock'") { $0.int(0) } ?? 0
                clock.observe(Stamp(time: UInt64(stored), device: device))
                try body(&changes)
                if clock.last != UInt64(stored) {
                    try database.run(
                        "INSERT INTO sync_state(key, value) VALUES('clock', ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value", Int(clock.last))
                }
                if !changes.isEmpty { try projection?(database, changes) }
            }
        } catch {
            (clock, isMarked) = before
            throw error
        }
        if !changes.isEmpty { committed(changes) }
        return changes
    }
}
