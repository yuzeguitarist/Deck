// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import DeckSync
import Foundation

/// Keeps Deck's history and the replica the same.
///
/// The history tells through its outbox what the person did, the replica through its changes what
/// other devices did. Each side is written in one transaction, and everything can be done twice, so
/// the app may end at any point. Steps never overlap: a clip that is read for the replica and
/// deleted meanwhile is deleted there by the next step.
actor HistoryLink {
    let replica: Replica
    /// The replica file that the place in the history counts in.
    let identity: String
    /// This Mac among the devices.
    let device: String
    let store = DeckSQLManager.shared
    let source = HistoryBlobSource(store: .shared)
    var sourceIcons: [String: Data] = [:]
    private var checkedSourceIcons = false
    /// Where data comes from that clips of other devices do not have in their record.
    let remoteBlobs: (any ClipBlobSource)?
    let devicesChanged: @Sendable () -> Void
    let originalReceived: @Sendable (String) async -> Void

    private(set) var isRunning = false
    private var isWanted = false
    private(set) var isStopped = false
    /// How far the history was read for the first time.
    var readUntil: DeckSQLManager.RowCursor?
    /// Clips that wait for nothing but their data.
    var awaitedBlobs: Set<String> = []
    /// Data that has arrived for them.
    var arrivedBlobs: [String: (stamp: Stamp, data: Arrival)] = [:]
    /// Which clips get their data now, and when those whose data was not there are asked for again.
    var fetches = BlobFetches()
    /// Set when the replica has all that is in iCloud: a tag that is missing then no longer exists.
    var waitsNoLonger = false
    var deviceSources: [String: SyncSource.Device]?
    var checkedSources = false
    var blobTasks: [String: Task<Void, Never>] = [:]
    var blobRetry: Task<Void, Never>?

    /// The data of a clip that waited for it.
    enum Arrival: Sendable {
        case payload(ClipPayload)
        /// A file among the received files, for a clip that the history keeps as one.
        case file(URL)
    }

    init(
        replica: Replica, identity: String, device: String, remoteBlobs: (any ClipBlobSource)? = nil,
        devicesChanged: @escaping @Sendable () -> Void = {},
        originalReceived: @escaping @Sendable (String) async -> Void = { _ in }
    ) {
        self.replica = replica
        self.identity = identity
        self.device = device
        self.remoteBlobs = remoteBlobs
        self.devicesChanged = devicesChanged
        self.originalReceived = originalReceived
    }

    /// Whether the history has met this replica. Before that nothing is exchanged.
    func hasJoined() async throws -> Bool {
        try await store.syncPlace().replica == identity
    }

    /// Brings the history and the replica together for the first time. The replica should have what
    /// is in iCloud by then: a tag that exists on both sides becomes one, a clip that was deleted
    /// elsewhere does not come back, and a clearing of the history before now deletes what the
    /// replica has now.
    func join() async throws {
        guard try await !hasJoined() else { return }
        try await store.beginSync(with: identity, upTo: try await replica.lastSequence())
        await MainActor.run {
            var identities = DeckUserDefaults.tagIdentities
            identities.forgetAgreements()
            DeckUserDefaults.tagIdentities = identities
        }
        readUntil = nil
        checkedSourceIcons = false
    }

    func stop() {
        isStopped = true
        for task in blobTasks.values { task.cancel() }
        blobRetry?.cancel()
    }

    /// Throws when the link has been stopped. The history may have moved to another folder, and what this link
    /// has just written into the replica may be missing from the copy that a new link follows there. Nothing
    /// then records it as done, and the new link writes it again.
    func checkWritten() throws {
        guard !isStopped else { throw CancellationError() }
    }

    /// Brings both sides up to date. Returns at once when that is happening already, which then
    /// looks again at its end.
    func run() async {
        isWanted = true
        guard !isRunning else { return }
        let sync = Diagnostics.begin(.syncHistory)
        isRunning = true
        defer { isRunning = false }
        while isWanted, !isStopped {
            isWanted = false
            do {
                isWanted = try await step() || isWanted
            } catch {
                sync?.finish(error is CancellationError ? .cancelled : .failed)
                // What was not done is still in the outbox and after the place in the replica.
                await log.warn("Sync of the history stopped: \(error)")
                return
            }
        }
        sync?.finish(isStopped ? .cancelled : .success)
    }

    /// Returns whether there is more to do.
    private func step() async throws -> Bool {
        guard !store.encryptionMigrationInProgress, try await hasJoined() else { return false }
        try await reconcileTags()
        try await sendOutbox()
        let place = try await receiveChanges()
        if place.isComplete {
            if !checkedSources {
                try await restoreSources(at: place)
                checkedSources = true
            }
            if !checkedSourceIcons {
                let changed = try await restoreSourceIcons()
                checkedSourceIcons = true
                return changed
            }
            return false
        }
        let hasMore = try await readHistory()
        // Leaves the Mac to the person.
        if hasMore { try await Task.sleep(for: .milliseconds(100)) }
        return true
    }
}
