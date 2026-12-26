// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

public import CloudKit
public import Foundation
import Network
import OSLog

/// Keeps a replica and the person's private iCloud database the same.
///
/// `CKSyncEngine` sends, retries and reacts to pushes. Two things are done beside it because
/// they have to be fast: `push` asks it to send at once, and `pull` reads what is new without
/// waiting for a notification. Whatever comes twice is merged twice, which changes nothing.
public actor CloudLink: CKSyncEngineDelegate {
    static let recordType = "Sealed"

    enum StateKey {
        static let engine = "cloud.engine"
        static let token = "cloud.token"
        static let account = "account"
        static let pause = "pause"
        /// Set when all data that should be in iCloud was looked for once.
        static let checkedBlobs = "cloud.checked-blobs"
        static let checkingBlobs = "cloud.checking-blobs"
    }

    /// How many records the engine has in its list at a time. It writes the list to the disk
    /// after every step.
    private static let queueLength = 400

    private let replica: Replica
    private let container: CKContainer
    private let keys: VaultKeyring
    private let vault: Vault
    private let original: @Sendable (String) async throws -> Original?
    private let partials: Partials
    private let report: @Sendable (CloudStatus) -> Void
    private let logger = Logger(subsystem: "com.yuzeguitar.Deck", category: "sync")

    private var engine: CKSyncEngine?
    /// The key of this run, and when the account and the key were those that this device knows. Nothing is sent
    /// without a look at them: another account may have signed in, or the key may have been replaced.
    private var trust = KeyTrust() { didSet { tell() } }
    private var isVerified: Bool { trust.isVerified() }
    /// The zone is made once it is clear that the key counts.
    private var needsZone = false
    private var near: NearbyLink?
    /// Starting and stopping happen one after another.
    private var transition: Task<Void, Never>?
    private var flights: [String: Replica.Outgoing] = [:]
    private var refusals = Refusals()
    /// Whether originals wait because iCloud has no room.
    private var originalsHaveNoRoom = false
    /// Bytes of originals that iCloud does not have yet: those that go now, and those that wait for another network.
    private var blobBytes: (moving: Int, waiting: Int)?
    /// Uploads still queued, including originals waiting for Low Data Mode to end.
    public private(set) var remainingOriginals = 0
    /// The look at the account and the key that is under way. Who wants one meanwhile waits for it.
    private var verifying: Task<Void, Never>?
    private var pushTask: Task<Void, Never>?
    private var changedWhileChecking = false
    private var queued: (delay: UploadDelay, timer: Task<Void, Never>)?
    private var lateTask: Task<Void, Never>?
    private var retryTask: Task<Void, Never>?
    private var networkTask: Task<Void, Never>?
    private var pullTask: Task<Void, Never>?
    private let pullQueue = PullQueue()
    private var network: CloudOriginals.Network?
    private var tidyTask: Task<Void, Never>?
    private var resealTask: Task<Void, Never>?
    /// What is left of replacing the key.
    private var movingCount: Int?
    /// How the devices of the person get the key. Nil until iCloud was asked once.
    public private(set) var mode: VaultMode?
    /// The key for messages. Nil while there is no key that may be used: until this run has seen that the account
    /// and the key are those that this device knows, and from the moment that one of them may have changed.
    public var sealer: Sealer? { trust.forMessages }
    public private(set) var status: CloudStatus = .off {
        didSet {
            guard status != oldValue else { return }
            if !status.allowsKey { trust.drop() }
            tell()
            // Nearby devices of somebody else are not told anything any more.
            if status.allowsKey != oldValue.allowsKey { Task { await shareKeys() } }
        }
    }
    /// What `report` said last.
    private var told: (status: CloudStatus, key: VaultKey.ID?, originals: Int) = (.off, nil, 0)

    /// - Parameters:
    ///   - original: Gives the data of a clip that is too large for its record, or nil when it is not on this device.
    ///     It is asked again later when it throws. A file is read a part at a time.
    ///   - partials: The folder in which downloads grow: see `blob(_:progress:)`. Nil for one in the temporary folder.
    ///   - report: Hears when the status changes, and when `sealer` does.
    public init(
        replica: Replica, container: CKContainer, keys: VaultKeyring, original: @escaping @Sendable (String) async throws -> Original? = { _ in nil },
        partials: URL? = nil, report: @escaping @Sendable (CloudStatus) -> Void = { _ in }
    ) {
        self.replica = replica
        self.container = container
        self.keys = keys
        let database = container.privateCloudDatabase
        vault = Vault(keys: keys, claim: CloudKeyClaim(database: database), zones: CloudVaultZones(database: database), replica: replica)
        self.original = original
        self.partials = Partials(folder: partials ?? Partials.standard)
        self.report = report
    }

    private var database: CKDatabase { container.privateCloudDatabase }

    private lazy var originals = CloudOriginals(
        replica: replica, original: original, partials: partials,
        stores: { [database] in CloudBlobStore(database: database, zoneID: CloudZones($0).blobs) },
        sealer: { [weak self] in await self?.trust.sealer }, verified: { [weak self] in await self?.verified() ?? false },
        oldKeys: { [vault] in try await vault.oldKeys() },
        report: { [weak self] in await self?.take($0) })

    // MARK: Starting and stopping

    /// Safe to call again, for example when the app comes to the front and the key was missing.
    ///
    /// - Parameter isAskedFor: The person turned sync on just now. Only then does it go on after
    ///   another account signed in or the data in iCloud was deleted. After `claimChanged` this device writes
    ///   its own key into the record again if the mode was `pairedOnly`, and takes the record as it is if the
    ///   mode was `automatic`.
    public func start(isAskedFor: Bool = false) async {
        await inOrder { await $0.open(isAskedFor: isAskedFor) }
    }

    public func stop() async {
        await inOrder { link in
            await link.close()
            await link.shareKeys()
        }
    }

    private func inOrder(_ work: @escaping @Sendable (isolated CloudLink) async -> Void) async {
        let before = transition
        let next = Task {
            await before?.value
            await work(self)
        }
        transition = next
        await next.value
    }

    private func open(isAskedFor: Bool) async {
        guard engine == nil else { return }
        if status == .off { status = .starting }
        do {
            switch try await container.accountStatus() {
            case .available: break
            case .restricted: return status = .problem(.restricted)
            case .noAccount: return status = .problem(.noAccount)
            default: return status = .problem(.unavailable)
            }
            if !isAskedFor, let pause = try await replica.state(StateKey.pause) {
                return status = .problem(CloudStatus.Problem(rawValue: String(decoding: pause, as: UTF8.self)) ?? .unavailable)
            }
            let claim = try await vault.known()
            if !isAskedFor, let key = try await knownKey(), claim.map({ $0.key == key.id }) ?? true {
                // The key was agreed on before, so sync also starts without a connection.
                mode = claim?.mode
                return try await run(with: Sealer(key: key), isChecked: false)
            }
            // Without a known key another person may have signed in, whose devices have another one.
            let user = try await container.userRecordID().recordName
            if let known = try await knownAccount(), known != user {
                guard isAskedFor else { return try await pause(.accountChanged) }
                try await replica.forgetCloud()
                try await vault.forget()
            }
            try await replica.setState(StateKey.account, Data(user.utf8))
            let standing = try await vault.check(isAskedFor: isAskedFor)
            if isAskedFor {
                // After the person deleted the data in iCloud, a pull before the zone is there again would stop sync at
                // once. A device that still counts records as saved has not noticed that yet: its pull has to find out.
                if case .open(let key) = standing, try await replica.syncedRecordNames().isEmpty {
                    _ = try await database.save(CKRecordZone(zoneID: CloudZones(key.id).documents))
                }
                // Only now: without a connection the person's wish would be forgotten, and sync would stop again.
                try await replica.setState(StateKey.pause, nil)
            }
            try await settle(standing)
        } catch {
            fail(error)
        }
    }

    /// Goes on with the key that counts, or says why that is not possible.
    private func settle(_ standing: Vault.Standing) async throws {
        mode = try await vault.known()?.mode
        switch standing {
        case .open(let key): try await run(with: Sealer(key: key), isChecked: true)
        case .waiting: await halt(.waitingForKey)
        case .needsPairing: await halt(.needsPairing)
        case .changed: await halt(.claimChanged)
        }
    }

    /// Waits for the key. A device that has it can still be found with the one that counted before.
    private func halt(_ problem: CloudStatus.Problem) async {
        await close(.problem(problem))
        trust.drop()
        await shareKeys()
    }

    /// The app hears when the status changes, and when the key for messages does.
    private func tell() {
        let now = (status: status, key: sealer?.key.id, originals: remainingOriginals)
        guard now != told else { return }
        told = now
        report(status)
    }

    private func knownAccount() async throws -> String? {
        try await replica.state(StateKey.account).map { String(decoding: $0, as: UTF8.self) }
    }

    private func knownKey() async throws -> VaultKey? {
        guard let id = try await replica.state("key").map({ String(decoding: $0, as: UTF8.self) }) else { return nil }
        return try keys.key(id)
    }

    /// Stops until the person turns sync on again.
    private func pause(_ problem: CloudStatus.Problem) async throws {
        try await replica.setState(StateKey.pause, Data(problem.rawValue.utf8))
        try await replica.forgetCloud()
        await close(.problem(problem))
        await shareKeys()
    }

    /// Whether the account and the key are still those that this device knows. Asked after the
    /// start, because the answer needs a connection. It returns when the look that is under way has ended.
    private func verify() async {
        guard engine != nil, !isVerified else { return }
        if verifying == nil {
            verifying = Task {
                await look()
                verifying = nil
            }
        }
        await verifying?.value
    }

    /// Whether sending may go on: the account and the key were looked at a short while ago. When that is long ago, as
    /// in a task of the system hours later, it looks now and waits for the answer.
    private func verified() async -> Bool {
        await verify()
        return engine != nil && isVerified
    }

    private func look() async {
        let look = trust.look()
        do {
            let user = try await container.userRecordID().recordName
            if let known = try await knownAccount(), known != user {
                trust.doubt()
                return await inOrder { link in
                    do { try await link.pause(.accountChanged) } catch { link.fail(error) }
                }
            }
            guard let mine = trust.sealer?.key.id else { return }
            let standing = try await vault.check()
            guard engine != nil else { return }
            mode = try await vault.known()?.mode
            guard case .open(let key) = standing, key.id == mine else {
                trust.doubt()
                return await inOrder { link in
                    await link.close(.starting)
                    do { try await link.settle(standing) } catch { link.fail(error) }
                }
            }
            guard trust.found(look) else {
                // Something changed while it looked. What runs now gets a look of its own.
                Task { await verify() }
                return
            }
            makeZone()
            await shareKeys()
            push(after: .zero)
            tidy()
        } catch {
            // Asked again by the next change, by `pull` and when the network is back.
            fail(error)
        }
    }

    /// Goes on at once when the network is back. The engine does that too, but only for what it knows.
    private func watchNetwork() {
        networkTask = Task {
            for await path in NWPathMonitor() {
                guard !Task.isCancelled, engine != nil else { return }
                let next = CloudOriginals.Network(
                    online: path.status != .unsatisfied, constrained: path.isConstrained,
                    expensive: path.isExpensive || path.status == .requiresConnection)
                let previous = network
                guard next != previous else { continue }
                network = next
                await originals.setNetwork(next)
                await near?.setCloudNetwork(next)
                guard !Task.isCancelled else { return }
                flushQueued()
                if next == .offline {
                    pullTask?.cancel()
                    pullTask = nil
                    if status.allowsKey { status = .problem(.offline) }
                    await pullQueue.cancelAll()
                } else if previous == .offline {
                    retry()
                    startPull()
                } else {
                    switch status {
                    case .starting where blobBytes != nil, .sending: await countMoving()
                    default: break
                    }
                    guard !Task.isCancelled else { return }
                    moveBlobs()
                }
            }
        }
    }

    private func close(_ next: CloudStatus = .off) async {
        clearDelay()
        for task in [pushTask, lateTask, retryTask, networkTask, pullTask, tidyTask, resealTask] { task?.cancel() }
        pullTask = nil
        (pushTask, lateTask, retryTask, networkTask, tidyTask, resealTask) = (nil, nil, nil, nil, nil, nil)
        let old = engine
        engine = nil
        trust.doubt()
        network = nil
        (remainingOriginals, blobBytes) = (0, nil)
        await near?.setCloudNetwork(nil)
        await pullQueue.cancelAll()
        await originals.stop()
        (movingCount, needsZone) = (nil, false)
        flights = [:]
        (refusals, originalsHaveNoRoom) = (Refusals(), false)
        status = next
        await old?.cancelDetached()
    }

    private func run(with sealer: Sealer, isChecked: Bool) async throws {
        trust.run(with: sealer, isChecked: isChecked)
        try await replica.adopt(sealer)
        try await openParked(with: sealer)
        let saved = try await replica.state(StateKey.engine).flatMap {
            try? JSONDecoder().decode(CKSyncEngine.State.Serialization.self, from: $0)
        }
        let engine = CKSyncEngine(.init(database: database, stateSerialization: saved, delegate: self))
        self.engine = engine
        needsZone = saved == nil
        if isVerified { makeZone() }
        try await queueUnsent()
        status = .starting
        watchNetwork()
        await shareKeys()
        Task { await verify() }
        startPull()
        tidy()
    }

    private func makeZone() {
        guard needsZone, let engine else { return }
        needsZone = false
        engine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: zoneID))])
    }

    private var zoneID: CKRecordZone.ID { CloudZones(trust.sealer?.key.id ?? "").documents }
    private func recordID(_ name: String) -> CKRecord.ID { CKRecord.ID(recordName: name, zoneID: zoneID) }

    // MARK: The key

    /// Gives the keys of iCloud to the link for nearby devices, now and whenever they change. In the mode
    /// `pairedOnly` the link also brings the key to devices that it knows, and takes it from them.
    public func share(with near: NearbyLink?) async {
        if near !== self.near {
            flushQueued()
            await self.near?.setCloudNetwork(nil)
            await self.near?.setVault(NearbyVault())
        }
        self.near = near
        await near?.setCloudNetwork(network)
        await shareKeys()
    }

    private func shareKeys() async {
        guard let near else { return }
        guard status.allowsKey else {
            await near.setVault(NearbyVault())
            return
        }
        var offered = NearbyVault()
        offered.take = { [weak self] in await self?.take($0) ?? false }
        // While this device waits for the new key, others recognize it by the old one.
        offered.current = try? await knownKey()
        let former = ((try? await vault.oldKeys()) ?? []) + ((try? await vault.formerKeys()) ?? [])
        offered.former = former.filter { $0 != offered.current }
        offered.isHandedOn = mode == .pairedOnly && isRunning
        offered.grant = (try? await vault.grant()).flatMap { $0 }
        if await near.setVault(offered) { try? await vault.forgetGrant() }
    }

    private var isRunning: Bool { engine != nil }

    /// Another device has handed over its key. Returns whether it is the one that counts. The claim in iCloud
    /// may be newer than what this device knows, so it is asked.
    private func take(_ offer: VaultOffer) async -> Bool {
        do {
            if try await vault.take(offer) {
                let standing = try await vault.check()
                if case .open(let key) = standing, key.id != trust.sealer?.key.id || engine == nil {
                    trust.doubt()
                    await inOrder { link in
                        await link.close(.starting)
                        do { try await link.settle(standing) } catch { link.fail(error) }
                    }
                }
            }
            return try await vault.known()?.key == offer.key.id
        } catch {
            return false
        }
    }

    /// Changes how the devices of the person get the key. It returns when the new mode counts. With
    /// `pairedOnly` there is a new key, and everything is sealed with it in the background, which `report`
    /// tells with `resealing`. Other devices that are nearby and known get the key at once.
    ///
    /// Throws without a connection, and then nothing has changed. If the connection ends in between, the
    /// change is made as soon as there is one again: see `wishedMode`.
    ///
    /// - Parameter devices: Those that get the new key without a code, from this device or from another one
    ///   that has it. This device has to know them already, and recognizes them by their keys and not by
    ///   their ids: `keyGuests` says which they are. Everybody else has to join with a code, also who has the
    ///   old key and is not among the devices that the person sees. For `automatic` it does not count.
    public func setMode(_ new: VaultMode, for devices: Set<String> = []) async throws {
        guard new != mode else { return }
        try await vault.ask(for: new, guests: await Self.guests(of: near, among: devices))
        // The key may be a new one now.
        trust.doubt()
        guard let standing = try? await vault.check() else { return }
        await inOrder { link in
            await link.close(.starting)
            do { try await link.settle(standing) } catch { link.fail(error) }
        }
    }

    /// Those of the devices that would get the new key of `pairedOnly` without a code: the ones that the link for
    /// nearby devices knows. Without that link, none of them.
    public func keyGuests(among devices: Set<String>) async -> Set<String> { await Self.keyGuests(of: near, among: devices) }

    /// The rule of `keyGuests`, apart from iCloud.
    static func keyGuests(of near: NearbyLink?, among devices: Set<String>) async -> Set<String> {
        Set(await guests(of: near, among: devices).devices.keys)
    }

    /// Who gets the new key in `setMode`.
    private static func guests(of near: NearbyLink?, among devices: Set<String>) async -> VaultGuests {
        await near?.guests(among: devices) ?? VaultGuests()
    }

    /// The mode that the person has chosen and that does not count yet.
    public var wishedMode: VaultMode? { get async { try? await vault.wish() } }

    /// Clears away what is sealed with older keys. It goes on from where it was, whenever it ended.
    private func tidy() {
        guard tidyTask == nil, engine != nil else { return }
        tidyTask = Task {
            while !Task.isCancelled, engine != nil {
                do {
                    if try await vault.tidy() { break }
                    movingCount = 0
                    await countMoving()
                    push(after: .zero)
                } catch {
                    fail(error)
                }
                try? await Task.sleep(for: .seconds(300), tolerance: .seconds(30))
            }
            guard !Task.isCancelled else { return }
            (tidyTask, movingCount) = (nil, nil)
            showProgress()
            await shareKeys()
        }
    }

    private func countMoving() async {
        guard let engine, status.allowsKey else { return }
        guard let progress = try? await originals.progress() else {
            if self.engine === engine, status.allowsKey {
                blobBytes = nil
                status = .problem(.unavailable)
            }
            return
        }
        guard self.engine === engine, status.allowsKey else { return }
        remainingOriginals = progress.count
        blobBytes = (progress.moving, progress.waiting)
        if movingCount != nil, let left = try? await replica.unsentNames(.later).count + replica.blobTasks().count {
            guard self.engine === engine, movingCount != nil else { return }
            movingCount = left
        }
        showProgress()
        tell()
    }

    /// Seals records again that have an older suite, a few at a time and only when nothing else is to send.
    private func reseal() {
        guard resealTask == nil, engine != nil else { return }
        resealTask = Task {
            while !Task.isCancelled, let engine {
                guard let left = try? await replica.unsentNames(.whenever, limit: 50), !left.isEmpty else { break }
                if isVerified, !refusals.holdsAll(), engine.state.pendingRecordZoneChanges.isEmpty {
                    engine.state.add(pendingRecordZoneChanges: left.filter { !refusals.holdsBack($0) }.map { .saveRecord(recordID($0)) })
                    try? await engine.sendDetached()
                }
                try? await Task.sleep(for: .seconds(20), tolerance: .seconds(5))
            }
            resealTask = nil
        }
    }

    // MARK: Fast paths

    /// Call after the person changed something. Changes that follow within a moment go
    /// together.
    public func push(after delay: Duration = .milliseconds(120)) {
        guard let engine else { return }
        if delay == .zero {
            pushTask?.cancel()
            clearDelay()
        } else if pushTask != nil {
            changedWhileChecking = true
            return
        }
        if !isVerified { Task { await verify() } }
        pushTask = Task {
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            changedWhileChecking = false
            let window = delay > .zero && mayDelay ? await near?.uploadDelay() : nil
            guard !Task.isCancelled, self.engine === engine else { return }
            pushTask = nil
            if let window, mayDelay, !changedWhileChecking, window.until > .now {
                schedule(window)
                return
            }
            clearDelay()
            do {
                try await queueUnsent()
                guard self.engine === engine, network != .offline else { return }
                if isVerified, !engine.state.pendingRecordZoneChanges.isEmpty {
                    showProgress()
                    try await engine.sendDetached()
                    showProgress()
                }
                moveBlobs()
            } catch {
                fail(error)
            }
        }
    }

    private var mayDelay: Bool {
        guard network?.isMetered == true, isVerified, movingCount == nil, resealTask == nil,
            engine?.state.pendingRecordZoneChanges.isEmpty == true else { return false }
        switch status {
        case .upToDate, .queued: return true
        default: return false
        }
    }

    private func schedule(_ window: UploadDelay) {
        let until = min(queued?.delay.until ?? window.until, window.until)
        if queued?.delay.until == until {
            queued?.delay = UploadDelay(count: window.count, until: until)
        } else {
            clearDelay()
            let timer = Task { [weak self] in
                do { try await Task.sleep(until: until) } catch { return }
                await self?.flushQueued()
            }
            queued = (window, timer)
        }
        showProgress()
    }

    private func clearDelay() {
        queued?.timer.cancel()
        queued = nil
    }

    /// A peer joined, left, or changed routes. The previous receipts no longer describe the set.
    public func flushQueued() {
        changedWhileChecking = true
        if queued != nil { push(after: .zero) }
    }

    /// Tries again what iCloud refused. Call it when the person comes back: they may have made room.
    public func retry() {
        refusals.retry()
        originalsHaveNoRoom = false
        Task {
            await originals.retry()
            push(after: .zero)
            await originals.retryMissing()
        }
    }

    private func showProgress() {
        guard let engine, let network else { return }
        if network == .offline {
            if status.allowsKey { status = .problem(.offline) }
            return
        }
        let left = resealTask == nil ? engine.state.pendingRecordZoneChanges.count : 0
        status = Self.status(
            documents: left, bytes: blobBytes, resealing: movingCount, documentsHaveNoRoom: refusals.hasNoRoom,
            originalsHaveNoRoom: originalsHaveNoRoom, queued: queued?.delay.count ?? 0, previous: status)
    }

    /// What is left, in the terms of the settings. Originals that iCloud has no room for wait, and do not hold up the
    /// documents: they get a problem of their own.
    static func status(
        documents: Int, bytes: (moving: Int, waiting: Int)?, resealing: Int?, documentsHaveNoRoom: Bool,
        originalsHaveNoRoom: Bool, queued: Int = 0, previous: CloudStatus = .starting, now: Date = Date()
    ) -> CloudStatus {
        // A retry can outlive the account, and upkeep can finish before the first count.
        guard previous.allowsKey, let bytes else { return previous }
        if documentsHaveNoRoom { return .problem(.storageFull) }
        if originalsHaveNoRoom { return .problem(.waitingForRoom) }
        if let resealing, resealing > 0 { return .resealing(resealing) }
        guard documents > 0 || bytes.moving > 0 || bytes.waiting > 0 else {
            return queued > 0 ? .queued(queued) : .upToDate(now)
        }
        return .sending(documents, bytes: bytes.moving, waiting: bytes.waiting)
    }

    /// Keep the path monitor free to receive a change of cost during a fetch.
    private func startPull() {
        guard pullTask == nil, let engine else { return }
        pullTask = Task {
            guard !Task.isCancelled, self.engine === engine else { return }
            await pull(joiningCurrent: true)
            if !Task.isCancelled, self.engine === engine { pullTask = nil }
        }
    }

    /// One page of CloudKit zone changes, decoupled from `CKDatabase` for testing.
    struct ZonePage {
        let modifications: [CKRecord.ID: Result<CKRecord, any Error>]
        let deletions: [CKRecord.ID]
        let token: Data
        let moreComing: Bool

        /// A cancelled network read can finish after the path returns. Only the read can
        /// outlive the queue. Applying its records and token always stays in the queue.
        static func read(_ fetch: @escaping @Sendable () async throws -> ZonePage) async throws -> ZonePage {
            let (pages, sender) = AsyncThrowingStream.makeStream(of: ZonePage.self)
            let request = Task {
                do {
                    try Task.checkCancellation()
                    sender.yield(try await fetch())
                } catch { sender.finish(throwing: error) }
            }
            defer { request.cancel() }
            var iterator = pages.makeAsyncIterator()
            guard let page = try await iterator.next() else { throw CancellationError() }
            return page
        }
    }

    /// One fetch owns the token. All pushes during that fetch share its successor,
    /// so a notification arriving after the server took its snapshot cannot be lost.
    actor PullQueue {
        typealias Fetch = @Sendable () async -> Bool
        private typealias Waiters = [UUID: CheckedContinuation<Bool, Never>]
        private var task: Task<Void, Never>?
        private var current: Waiters = [:]
        private var pending: (fetch: Fetch, waiters: Waiters)?

        var waiterCount: Int { current.count + (pending?.waiters.count ?? 0) }

        func run(joiningCurrent: Bool = false, _ operation: @escaping Fetch) async -> Bool {
            guard !Task.isCancelled else { return false }
            let id = UUID()
            let ok: Bool = await withTaskCancellationHandler {
                await withCheckedContinuation { waiter in
                    if joiningCurrent, pending == nil, !current.isEmpty {
                        current[id] = waiter
                    } else {
                        if pending == nil { pending = (operation, [:]) }
                        pending?.waiters[id] = waiter
                        runNext()
                    }
                }
            } onCancel: {
                Task { await self.cancel(id) }
            }
            return ok && !Task.isCancelled
        }

        private func runNext() {
            guard task == nil, let next = pending else { return }
            pending = nil
            current = next.waiters
            task = Task {
                let ok = Task.isCancelled ? false : await next.fetch()
                for waiter in current.values { waiter.resume(returning: ok) }
                current = [:]
                task = nil
                runNext()
            }
        }

        private func cancel(_ id: UUID) {
            current.removeValue(forKey: id)?.resume(returning: false)
            pending?.waiters.removeValue(forKey: id)?.resume(returning: false)
            if pending?.waiters.isEmpty == true { pending = nil }
            if current.isEmpty { task?.cancel() }
        }

        func cancelAll() {
            task?.cancel()
            for waiter in current.values { waiter.resume(returning: false) }
            if let pending { for waiter in pending.waiters.values { waiter.resume(returning: false) } }
            current = [:]
            pending = nil
        }
    }

    /// Reads what is new right now. An engine that was restored from a saved state asks the
    /// server only after a push or when the app comes to the front.
    @discardableResult
    public func pull(joiningCurrent: Bool = false) async -> Bool {
        guard let engine, trust.sealer != nil else { return false }
        return await pullQueue.run(joiningCurrent: joiningCurrent) { [weak self] in
            guard let self else { return false }
            return await self.performPull(for: engine)
        }
    }

    private func performPull(for engine: CKSyncEngine) async -> Bool {
        guard !Task.isCancelled, self.engine === engine, let sealer = trust.sealer else { return false }
        let zone = zoneID
        do {
            try await Self.pullPages(
                in: zone, replica: replica, sealer: sealer, logger: logger,
                isCurrent: { self.engine === engine },
                decodeToken: { try? NSKeyedUnarchiver.unarchivedObject(ofClass: CKServerChangeToken.self, from: $0) },
                fetch: { [database] token in
                    try await ZonePage.read {
                        let page = try await database.recordZoneChanges(inZoneWith: zone, since: token)
                        let archived = try NSKeyedArchiver.archivedData(withRootObject: page.changeToken, requiringSecureCoding: true)
                        return ZonePage(
                            modifications: page.modificationResultsByID.mapValues { $0.map(\.record) },
                            deletions: page.deletions.map(\.recordID), token: archived, moreComing: page.moreComing)
                    }
                })
            guard !Task.isCancelled, self.engine === engine else { return false }
            try? await Self.openParked(with: sealer, in: replica, isCurrent: { self.engine === engine })
            guard !Task.isCancelled, self.engine === engine else { return false }
            if status == .problem(.offline) { retry() }
            // What is left is counted once at the start, also originals that wait and so send nothing that would count.
            if status == .problem(.offline) || status == .problem(.unavailable) || status == .starting || blobBytes == nil {
                await countMoving()
            }
            guard !Task.isCancelled, self.engine === engine else { return false }
            if !isVerified { Task { await verify() } }
            checkBlobs()
            Task { await originals.retryMissing() }
            sendLate()
            reseal()
            return true
        } catch {
            guard !Task.isCancelled, self.engine === engine else { return false }
            switch (error as? CKError)?.code {
            case .changeTokenExpired: try? await replica.setState(StateKey.token, nil)
            case .zoneNotFound:
                // It is not made yet. If it was there before, everything in it is gone.
                let existed = (try? await replica.state(StateKey.token)) != nil
                guard !Task.isCancelled, self.engine === engine else { return false }
                if existed { zoneDeleted(isByPerson: false) } else if status == .starting || status == .problem(.offline) { await countMoving() }
                return true
            case .userDeletedZone: zoneDeleted(isByPerson: true)
            default: fail(error)
            }
            return false
        }
    }

    /// Pulls incremental or full zone changes, retrying once immediately on `.changeTokenExpired` and
    /// reconciling missing records after a complete full fetch before committing the new token.
    static func pullPages<Token: Sendable>(
        in zoneID: CKRecordZone.ID,
        replica: Replica,
        sealer: Sealer,
        logger: Logger,
        now: Date = Date(),
        isolation: isolated (any Actor)? = #isolation,
        isCurrent: () -> Bool = { true },
        decodeToken: (Data) -> Token?,
        fetch: (_ token: Token?) async throws -> ZonePage
    ) async throws {
        var tokenData = try await replica.state(StateKey.token)
        var retriedExpired = false
        var retriedConnection = false
        while true {
            guard !Task.isCancelled, isCurrent() else { return }
            var cursor = tokenData.flatMap(decodeToken)
            let isFull = cursor == nil
            // Capture already-synced names before page 1 so records confirmed concurrently are not treated as gone.
            let expected = isFull ? try await replica.syncedRecordNames() : []
            var seen: Set<String> = []
            var lastToken: Data?
            var more = true
            do {
                while more {
                    guard !Task.isCancelled, isCurrent() else { return }
                    let page: ZonePage
                    do {
                        page = try await fetch(cursor)
                    } catch let error as CKError where error.code == .networkFailure && !retriedConnection {
                        // A socket can break without a path change. Keep the current cursor and
                        // the full-fetch reconciliation set. An offline path cancels this pull.
                        let delay = error.retryAfterSeconds ?? 1
                        guard (0...5).contains(delay) else { throw error }
                        retriedConnection = true
                        try await Task.sleep(for: .seconds(delay))
                        continue
                    }
                    guard !Task.isCancelled, isCurrent() else { return }
                    let records = try Self.modifiedRecords(from: page.modifications)
                    if isFull {
                        for record in records where record.recordID.zoneID == zoneID && record.recordType == Self.recordType {
                            seen.insert(record.recordID.recordName)
                        }
                    }
                    let pageState: (key: String, value: Data)? = isFull ? nil : (StateKey.token, page.token)
                    try await Self.absorb(
                        records, deleted: page.deletions, in: zoneID, replica: replica, sealer: sealer,
                        logger: logger, now: now, isolation: isolation, isCurrent: isCurrent, state: pageState)
                    cursor = decodeToken(page.token)
                    lastToken = page.token
                    more = page.moreComing
                }
                if isFull, let lastToken {
                    guard !Task.isCancelled, isCurrent() else { return }
                    let missing = Array(expected.subtracting(seen))
                    if missing.isEmpty {
                        try await replica.setState(StateKey.token, lastToken)
                    } else {
                        try await replica.gone(missing, state: (StateKey.token, lastToken), now: now)
                    }
                }
                return
            } catch let error as CKError where error.code == .changeTokenExpired && !isFull && !retriedExpired {
                guard !Task.isCancelled, isCurrent() else { return }
                retriedExpired = true
                tokenData = nil
                try await replica.setState(StateKey.token, nil)
            }
        }
    }

    /// Extracts modified records from a page, ignoring only `.unknownItem` and throwing any other per-record error
    /// so the change token never advances past a transient fetch failure.
    static func modifiedRecords(from results: [CKRecord.ID: Result<CKRecord, any Error>]) throws -> [CKRecord] {
        var records: [CKRecord] = []
        records.reserveCapacity(results.count)
        for result in results.values {
            do {
                records.append(try result.get())
            } catch let error as CKError where error.code == .unknownItem {
                continue
            }
        }
        return records
    }

    /// What came from a device nearby is sent from here too, when that device has not done it
    /// after a while.
    private func sendLate() {
        guard lateTask == nil else { return }
        lateTask = Task {
            try? await Task.sleep(for: .seconds(90), tolerance: .seconds(30))
            lateTask = nil
            guard !Task.isCancelled, (try? await replica.unsentNames(.later, limit: 1))?.isEmpty == false else { return }
            // That device may have no iCloud at all. Then the data of its clips is not there either.
            if (try? await replica.hasLateBlobs()) == true {
                try? await originals.invalidateCheck()
            }
            try? await queueUnsent(.later)
            push()
            checkBlobs()
        }
    }

    private func queueUnsent(_ urgency: Replica.Urgency = .now) async throws {
        defer { waitForRefused() }
        guard let engine, !refusals.holdsAll() else { return }
        let free = Self.queueLength - engine.state.pendingRecordZoneChanges.count
        guard free > 0 else { return }
        let names = try await replica.unsentNames(urgency, limit: free + refusals.count).filter { !refusals.holdsBack($0) }
        guard self.engine === engine else { return }
        clearDelay()
        engine.state.add(pendingRecordZoneChanges: names.prefix(free).map { .saveRecord(recordID($0)) })
    }

    private func waitForRefused() {
        retryTask?.cancel()
        retryTask = nil
        guard engine != nil, let next = refusals.next() else { return }
        retryTask = Task {
            try? await Task.sleep(until: next, tolerance: .seconds(1))
            if !Task.isCancelled { push() }
        }
    }

    // MARK: Receiving

    /// Only records of the zone of documents count. The other zones have their own readers.
    private func absorb(_ records: [CKRecord], deleted: [CKRecord.ID], state: (key: String, value: Data)? = nil) async throws {
        guard let engine, let sealer = trust.sealer else { return }
        try await Self.absorb(
            records, deleted: deleted, in: zoneID, replica: replica, sealer: sealer, logger: logger,
            isCurrent: { self.engine === engine }, state: state)
    }

    /// Keep a replayable copy whenever Replica.merge would skip the document.
    private static func canMerge(_ key: DocumentKey, _ document: Document, now: Date) -> Bool {
        Replica.isAcceptable(document, now: now) && Clip.Content.hasValidLayout(key, document)
    }

    private static func absorb(
        _ records: [CKRecord], deleted: [CKRecord.ID], in zoneID: CKRecordZone.ID, replica: Replica, sealer: Sealer,
        logger: Logger, now: Date = Date(), isolation: isolated (any Actor)? = #isolation, isCurrent: () -> Bool,
        state: (key: String, value: Data)? = nil
    ) async throws {
        let deleted = deleted.filter { $0.zoneID == zoneID }
        var incoming: [Replica.Incoming] = []
        incoming.reserveCapacity(records.count)
        for record in records where record.recordID.zoneID == zoneID && record.recordType == Self.recordType {
            guard let body = record["body"] as? Data else {
                logger.error("A record had no body")
                continue
            }
            let name = record.recordID.recordName
            let opened: (DocumentKey, Document)
            do {
                opened = try SealedDocument.open(body, as: name, with: sealer)
            } catch SealError.unknownKey, SealError.unknownVersion, SealError.unknownSuite, SealError.refusedSuite, WireError.unsupported {
                guard isCurrent() else { return }
                try await replica.park(name, body: body, base: record.systemFields)
                continue
            } catch {
                logger.error("A record could not be opened: \(String(describing: error), privacy: .public)")
                continue
            }
            let (key, document) = opened
            guard canMerge(key, document, now: now) else {
                logger.error("A record with a far-future timestamp or unsupported layout was parked")
                guard isCurrent() else { return }
                try await replica.park(name, body: body, base: record.systemFields)
                continue
            }
            incoming.append(.init(name: name, key: key, document: document, base: record.systemFields, isOutdated: sealer.isOutdated(body)))
        }
        guard isCurrent() else { return }
        try await replica.merge(incoming, state: deleted.isEmpty ? state : nil, now: now)
        guard isCurrent() else { return }
        if !deleted.isEmpty { try await replica.gone(deleted.map(\.recordName), state: state, now: now) }
    }

    private func openParked(with sealer: Sealer) async throws {
        try await Self.openParked(with: sealer, in: replica)
    }

    static func openParked(
        with sealer: Sealer, in replica: Replica, now: Date = Date(),
        isolation: isolated (any Actor)? = #isolation, isCurrent: () -> Bool = { true }
    ) async throws {
        let items = try await replica.parked()
        for item in items {
            guard !Task.isCancelled, isCurrent() else { return }
            guard let (key, document) = try? SealedDocument.open(item.body, as: item.name, with: sealer),
                canMerge(key, document, now: now)
            else { continue }
            guard !Task.isCancelled, isCurrent() else { return }
            try await replica.merge([.init(name: item.name, key: key, document: document, base: item.base)], now: now)
            guard !Task.isCancelled, isCurrent() else { return }
            try await replica.unpark(item.name, ifBodyEquals: item.body)
        }
    }

    // MARK: Blobs

    /// The whole data of a clip from another device, in a file of the folder `partials`, or nil while that device is
    /// still sending it. The caller moves the file away. A download that was cut goes on from the parts that the file
    /// has. While the other device has saved a part in the last ten minutes, it waits for the next one.
    ///
    /// - Parameter progress: How much of it is here, from 0 to 1.
    public func blob(_ id: String, progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> URL? {
        try await originals.blob(id, progress: progress)
    }

    /// Sends and deletes parts of originals until nothing is left that may move now, for a background task of the
    /// system. It looks at the account and the key first when the last look is old. It returns early when its task is
    /// cancelled, and the work goes on as long as the app runs.
    public func moveOriginals() async {
        guard trust.sealer != nil else { return }
        await originals.moveAll()
    }

    /// Tells iCloud sync that the original of clip `id` is now on this device so a deferred upload can resume.
    public func originalAvailable(_ id: String) async {
        await originals.originalAvailable(id)
    }

    private func moveBlobs() {
        guard trust.sealer != nil else { return }
        Task { await originals.move() }
    }

    private func checkBlobs() {
        guard trust.sealer != nil else { return }
        Task { await originals.check() }
    }

    private func take(_ event: CloudOriginals.Event) async {
        guard engine != nil, status.allowsKey, trust.sealer != nil else { return }
        switch event {
        case .progress(let hasNoRoom):
            originalsHaveNoRoom = hasNoRoom
            await countMoving()
        case .failed(let error, let hasNoRoom):
            originalsHaveNoRoom = hasNoRoom
            // Only originals that large wait. `fail` would say that iCloud took nothing at all.
            if (error as? CKError)?.code == .quotaExceeded { await countMoving() } else { fail(error) }
        case .wantsToMove:
            await countMoving()
            moveBlobs()
        }
    }

    // MARK: CKSyncEngineDelegate

    public func handleEvent(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) async {
        guard syncEngine === engine else { return }
        do {
            switch event {
            case .stateUpdate(let update):
                try await replica.setState(StateKey.engine, try JSONEncoder().encode(update.stateSerialization))
            case .accountChange(let change):
                accountChanged(change)
            case .fetchedDatabaseChanges(let changes):
                if let deletion = changes.deletions.first(where: { $0.zoneID == zoneID }) { zoneDeleted(isByPerson: deletion.reason == .purged) }
            case .fetchedRecordZoneChanges(let changes):
                try await absorb(changes.modifications.map(\.record), deleted: changes.deletions.map(\.recordID))
            case .sentRecordZoneChanges(let sent):
                try await sentRecords(sent, with: syncEngine)
            case .didSendChanges:
                try await queueUnsent()
                await countMoving()
                moveBlobs()
            case .didFetchChanges:
                try await queueUnsent()
                showProgress()
            case .sentDatabaseChanges, .willFetchChanges, .willFetchRecordZoneChanges, .didFetchRecordZoneChanges, .willSendChanges:
                break
            @unknown default:
                break
            }
        } catch {
            fail(error)
        }
    }

    /// The engine would read all zones, and with them every picture of the person.
    public func nextFetchChangesOptions(
        _ context: CKSyncEngine.FetchChangesContext, syncEngine: CKSyncEngine
    ) async -> CKSyncEngine.FetchChangesOptions {
        var options = context.options
        options.scope = .zoneIDs([zoneID])
        return options
    }

    public func nextRecordZoneChangeBatch(
        _ context: CKSyncEngine.SendChangesContext, syncEngine: CKSyncEngine
    ) async -> CKSyncEngine.RecordZoneChangeBatch? {
        guard syncEngine === engine, isVerified, !refusals.holdsAll() else { return nil }
        let limit = await originals.documentLimit
        guard syncEngine === engine, isVerified, limit > 0 else { return nil }
        let pending = syncEngine.state.pendingRecordZoneChanges.lazy.filter { context.options.scope.contains($0) }.prefix(limit)
        return await CKSyncEngine.RecordZoneChangeBatch(pendingChanges: Array(pending)) { id in
            if let record = await self.record(for: id) { return record }
            syncEngine.state.remove(pendingRecordZoneChanges: [.saveRecord(id)])
            return nil
        }
    }

    private func record(for id: CKRecord.ID) async -> CKRecord? {
        guard let sealer = trust.sealer, let outgoing = try? await replica.outgoing(id.recordName),
            let body = try? SealedDocument.seal(outgoing.key, outgoing.document, as: outgoing.name, with: sealer)
        else { return nil }
        let record = outgoing.base.flatMap(CKRecord.init(systemFields:)) ?? CKRecord(recordType: Self.recordType, recordID: id)
        record["body"] = body
        flights[id.recordName] = outgoing
        return record
    }

    private func sentRecords(_ sent: CKSyncEngine.Event.SentRecordZoneChanges, with engine: CKSyncEngine) async throws {
        for record in sent.savedRecords {
            let name = record.recordID.recordName
            refusals.accept(name)
            guard let flight = flights.removeValue(forKey: name) else { continue }
            try await replica.confirm(flight, base: record.systemFields)
        }
        var zoneIsMissing = false
        for failure in sent.failedRecordSaves {
            let name = failure.record.recordID.recordName
            let flight = flights.removeValue(forKey: name)
            switch failure.error.code {
            case .serverRecordChanged:
                if let flight, let server = failure.error.serverRecord, try await resolve(flight, with: server) { continue }
                refusals.refuse(name)
            case .unknownItem: try await replica.gone([name])
            case .userDeletedZone: return zoneDeleted(isByPerson: true)
            case .zoneNotFound: zoneIsMissing = true
            case .quotaExceeded: refusals.refuseAll(forRoom: true)
            case .networkFailure, .networkUnavailable, .zoneBusy, .serviceUnavailable, .requestRateLimited, .notAuthenticated,
                .operationCancelled:
                // The engine keeps these and sends them again itself.
                continue
            default:
                logger.error("A record was not saved: \(failure.error.code.rawValue)")
                refusals.refuse(name)
            }
        }
        if zoneIsMissing {
            // With the zone everything in it is gone.
            try await replica.forgetCloud()
            refusals.refuseAll()
            engine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: zoneID))])
        }
        try await queueUnsent()
    }

    /// Returns false when the record was written by a newer Deck or carries a far-future timestamp and has to stay as it is.
    private func resolve(_ flight: Replica.Outgoing, with server: CKRecord) async throws -> Bool {
        guard let sealer = trust.sealer else { return false }
        do {
            guard let body = server["body"] as? Data else { throw SealError.malformed }
            let (key, document) = try SealedDocument.open(body, as: flight.name, with: sealer)
            guard Replica.isAcceptable(document) else {
                logger.error("A record with a far-future timestamp was parked")
                try await replica.park(flight.name, body: body, base: server.systemFields)
                return false
            }
            try await replica.resolve(flight, with: .init(name: flight.name, key: key, document: document, base: server.systemFields))
        } catch SealError.unknownVersion, SealError.unknownSuite, WireError.unsupported, is Replica.UnsupportedLayout {
            return false
        } catch is SealError, is WireError {
            logger.error("A damaged record is replaced")
            try await replica.replace(flight, base: server.systemFields)
        }
        return true
    }

    // Both are called in an event. The engine waits for its end, so what follows happens after it.

    private func accountChanged(_ change: CKSyncEngine.Event.AccountChange) {
        switch change.changeType {
        case .signIn: break
        case .signOut:
            trust.doubt()
            Task {
                await stop()
                status = .problem(.noAccount)
            }
        case .switchAccounts: haltForGood(.accountChanged) // What is here belongs to the person who was signed in before.
        @unknown default: break
        }
    }

    /// - Parameter isByPerson: They deleted Deck's data in the settings of iCloud. What is on this
    ///   device stays and is not sent again by itself.
    private func zoneDeleted(isByPerson: Bool) {
        if isByPerson { return haltForGood(.dataDeleted) }
        trust.doubt()
        Task {
            await inOrder { link in
                await link.close()
                do { try await link.replica.forgetCloud() } catch { link.fail(error) }
            }
            await start()
        }
    }

    private func haltForGood(_ problem: CloudStatus.Problem) {
        trust.doubt()
        Task {
            await inOrder { link in
                do { try await link.pause(problem) } catch { link.fail(error) }
            }
        }
    }

    // MARK: Upkeep

    /// Removes tombstones that all devices have had time to see. Once a day is enough.
    /// Verifies the account/key and pulls fresh server state first so pruning obeys `Replica.tla`.
    @discardableResult
    public func prune(now: Date = Date()) async -> Bool {
        guard let engine, await verified(), await pull(), !Task.isCancelled, self.engine === engine, isVerified else { return false }
        let zone = zoneID
        let database = self.database
        do {
            try await Self.prune(
                replica: replica,
                inFlight: { Set(self.flights.keys) },
                isCurrent: { !Task.isCancelled && self.engine === engine && self.isVerified },
                now: now,
                delete: { names in
                    let ids = names.map { CKRecord.ID(recordName: $0, zoneID: zone) }
                    let (_, results) = try await database.modifyRecords(saving: [], deleting: ids, atomically: false)
                    return Dictionary(uniqueKeysWithValues: results.map { ($0.key.recordName, $0.value) })
                })
            return !Task.isCancelled && self.engine === engine && isVerified
        } catch {
            if !Task.isCancelled, self.engine === engine { fail(error) }
            return false
        }
    }

    static func prune(
        replica: Replica,
        inFlight: () -> Set<String>,
        isCurrent: () -> Bool = { true },
        now: Date = Date(),
        isolation: isolated (any Actor)? = #isolation,
        delete: ([String]) async throws -> [String: Result<Void, any Error>]
    ) async throws {
        let candidates = try await replica.expiredTombstones(
            before: now.addingTimeInterval(-Replica.tombstoneLifetime), limit: 200)
        guard isCurrent() else { return }
        let pending = inFlight()
        let names = candidates.filter { !pending.contains($0) }
        guard !names.isEmpty else { return }
        let results: [String: Result<Void, any Error>]
        do {
            results = try await delete(names)
        } catch let error as CKError where error.code == .zoneNotFound {
            return
        }
        var deleted: [String] = []
        var firstFailure: (any Error)?
        for name in names {
            guard let result = results[name] else {
                if firstFailure == nil { firstFailure = CKError(.internalError) }
                continue
            }
            do {
                try result.get()
                deleted.append(name)
            } catch let error as CKError where error.code == .unknownItem || error.code == .zoneNotFound {
                deleted.append(name)
            } catch {
                if firstFailure == nil { firstFailure = error }
            }
        }
        guard isCurrent() else { return }
        if !deleted.isEmpty { try await replica.gone(deleted, now: now) }
        if let firstFailure { throw firstFailure }
    }

    private func fail(_ error: any Error) {
        logger.error("Sync: \(String(describing: error), privacy: .private)")
        guard let error = error as? CKError else {
            // The data in iCloud was deleted while the claim was being replaced.
            if error as? CryptoError == .unavailable { status = .problem(.unavailable) }
            return
        }
        switch error.code {
        case .notAuthenticated:
            status = .problem(.noAccount)
            // The status takes the key away. Without the engine the next `start` begins anew. Another failure may
            // change the status before that, but only a new engine gets a key again.
            guard let engine else { return }
            Task {
                await inOrder { link in
                    guard link.engine === engine, link.trust.sealer == nil else { return }
                    await link.close(.problem(.noAccount))
                }
            }
        case .networkUnavailable, .networkFailure: status = .problem(.offline)
        case .quotaExceeded: status = .problem(.storageFull)
        case .operationCancelled, .partialFailure: break
        default: status = .problem(.unavailable)
        }
    }
}

extension CKSyncEngine {
    /// Sends in a task of its own. The engine stops the app when it is asked to send from one of its own events,
    /// and it takes every task that began in an event for that event, also long after the event ended. A detached
    /// task carries nothing of where it began.
    func sendDetached() async throws {
        let work = Task.detached { try await self.sendChanges() }
        try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
    }

    /// Cancels in a task of its own, for the same reason as `sendDetached`.
    func cancelDetached() async {
        await Task.detached { await self.cancelOperations() }.value
    }
}

extension CKRecord {
    var systemFields: Data {
        let archiver = NSKeyedArchiver(requiringSecureCoding: true)
        encodeSystemFields(with: archiver)
        return archiver.encodedData
    }

    convenience init?(systemFields: Data) {
        guard let unarchiver = try? NSKeyedUnarchiver(forReadingFrom: systemFields) else { return nil }
        unarchiver.requiresSecureCoding = true
        self.init(coder: unarchiver)
    }
}
