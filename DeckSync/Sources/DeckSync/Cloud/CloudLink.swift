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
    /// When the account and the key were those that this device knows. Nothing is sent without a look at
    /// them a short while ago: the key may have been replaced.
    private var lastCheck: ContinuousClock.Instant?
    private var isVerified: Bool { lastCheck.map { $0.duration(to: .now) < .seconds(Vault.checkInterval) } ?? false }
    /// The zone is made once it is clear that the key counts.
    private var needsZone = false
    private var near: NearbyLink?
    /// Starting and stopping happen one after another.
    private var transition: Task<Void, Never>?
    private var flights: [String: Replica.Outgoing] = [:]
    private var refusals = Refusals()
    private var blobRefusals = Refusals()
    private var wantsBlobs = false
    /// Whether parts of large originals may be sent now: not in Low Data Mode.
    private var isLargeDataAllowed = true
    /// Bytes of originals that iCloud does not have yet.
    private var blobBytes = 0
    private var isVerifying = false
    private var isCheckingBlobs = false
    private var pushTask: Task<Void, Never>?
    private var blobTask: Task<Void, Never>?
    private var lateTask: Task<Void, Never>?
    private var retryTask: Task<Void, Never>?
    private var networkTask: Task<Void, Never>?
    private var tidyTask: Task<Void, Never>?
    private var resealTask: Task<Void, Never>?
    /// What is left of replacing the key.
    private var movingCount: Int?
    /// How the devices of the person get the key. Nil until iCloud was asked once.
    public private(set) var mode: VaultMode?
    /// Nil while there is no key that may be used.
    public private(set) var sealer: Sealer?
    public private(set) var status: CloudStatus = .off {
        didSet {
            guard status != oldValue else { return }
            if !status.allowsKey { sealer = nil }
            report(status)
            // Nearby devices of somebody else are not told anything any more.
            if status.allowsKey != oldValue.allowsKey { Task { await shareKeys() } }
        }
    }

    /// - Parameters:
    ///   - original: Gives the data of a clip that is too large for its record, or nil when it is not on this device.
    ///     It is asked again later when it throws. A file is read a part at a time.
    ///   - partials: The folder in which downloads grow: see `blob(_:progress:)`. Nil for one in the temporary folder.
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
            if isAskedFor {
                try await replica.setState(StateKey.pause, nil)
            } else if let pause = try await replica.state(StateKey.pause) {
                return status = .problem(CloudStatus.Problem(rawValue: String(decoding: pause, as: UTF8.self)) ?? .unavailable)
            }
            let claim = try await vault.known()
            if !isAskedFor, let key = try await knownKey(), claim.map({ $0.key == key.id }) ?? true {
                // The key was agreed on before, so sync also starts without a connection.
                mode = claim?.mode
                return try await run(with: Sealer(key: key))
            }
            // Without a known key another person may have signed in, whose devices have another one.
            let user = try await container.userRecordID().recordName
            if let known = try await knownAccount(), known != user {
                guard isAskedFor else { return try await pause(.accountChanged) }
                try await replica.forgetCloud()
                try await vault.forget()
            }
            try await replica.setState(StateKey.account, Data(user.utf8))
            try await settle(try await vault.check(isAskedFor: isAskedFor))
        } catch {
            fail(error)
        }
    }

    /// Goes on with the key that counts, or says why that is not possible.
    private func settle(_ standing: Vault.Standing) async throws {
        mode = try await vault.known()?.mode
        switch standing {
        case .open(let key):
            lastCheck = .now
            try await run(with: Sealer(key: key))
        case .waiting: await halt(.waitingForKey)
        case .needsPairing: await halt(.needsPairing)
        case .changed: await halt(.claimChanged)
        }
    }

    /// Waits for the key. A device that has it can still be found with the one that counted before.
    private func halt(_ problem: CloudStatus.Problem) async {
        await close(.problem(problem))
        sealer = nil
        await shareKeys()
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
    /// start, because the answer needs a connection.
    private func verify() async {
        guard engine != nil, !isVerified, !isVerifying else { return }
        isVerifying = true
        defer { isVerifying = false }
        do {
            let user = try await container.userRecordID().recordName
            if let known = try await knownAccount(), known != user {
                return await inOrder { link in
                    do { try await link.pause(.accountChanged) } catch { link.fail(error) }
                }
            }
            guard let mine = sealer?.key.id else { return }
            let standing = try await vault.check()
            guard engine != nil else { return }
            mode = try await vault.known()?.mode
            guard case .open(let key) = standing, key.id == mine else {
                return await inOrder { link in
                    await link.close(.starting)
                    do { try await link.settle(standing) } catch { link.fail(error) }
                }
            }
            lastCheck = .now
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
            var wasOnline = true
            for await path in NWPathMonitor() {
                let isOnline = path.status == .satisfied
                if isOnline, !wasOnline {
                    retry()
                    await pull()
                }
                wasOnline = isOnline
            }
        }
    }

    private func close(_ next: CloudStatus = .off) async {
        for task in [pushTask, blobTask, lateTask, retryTask, networkTask, tidyTask, resealTask] { task?.cancel() }
        (pushTask, blobTask, lateTask, retryTask, networkTask, tidyTask, resealTask) = (nil, nil, nil, nil, nil, nil, nil)
        let old = engine
        engine = nil
        (lastCheck, movingCount, needsZone) = (nil, nil, false)
        flights = [:]
        (refusals, blobRefusals) = (Refusals(), Refusals())
        status = next
        await old?.cancelOperations()
    }

    private func run(with sealer: Sealer) async throws {
        self.sealer = sealer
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
        Task { await pull() }
        tidy()
    }

    private func makeZone() {
        guard needsZone, let engine else { return }
        needsZone = false
        engine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: zoneID))])
    }

    private var zoneID: CKRecordZone.ID { CloudZones(sealer?.key.id ?? "").documents }
    private func recordID(_ name: String) -> CKRecord.ID { CKRecord.ID(recordName: name, zoneID: zoneID) }

    // MARK: The key

    /// Gives the keys of iCloud to the link for nearby devices, now and whenever they change. In the mode
    /// `pairedOnly` the link also brings the key to devices that it knows, and takes it from them.
    public func share(with near: NearbyLink?) async {
        if near !== self.near { await self.near?.setVault(NearbyVault()) }
        self.near = near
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
                if case .open(let key) = standing, key.id != sealer?.key.id || engine == nil {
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
    ///   their ids. Everybody else has to join with a code, also who has the old key and is not among the
    ///   devices that the person sees. For `automatic` it does not count.
    public func setMode(_ new: VaultMode, for devices: Set<String> = []) async throws {
        guard new != mode else { return }
        try await vault.ask(for: new, guests: await near?.guests(among: devices) ?? VaultGuests())
        guard let standing = try? await vault.check() else { return lastCheck = nil }
        await inOrder { link in
            await link.close(.starting)
            do { try await link.settle(standing) } catch { link.fail(error) }
        }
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
        blobBytes = (try? await replica.blobBytesLeft()) ?? blobBytes
        if movingCount != nil, let left = try? await replica.unsentNames(.later).count + replica.blobTasks().count { movingCount = left }
        showProgress()
    }

    /// Seals records again that have an older suite, a few at a time and only when nothing else is to send.
    private func reseal() {
        guard resealTask == nil, engine != nil else { return }
        resealTask = Task {
            while !Task.isCancelled, let engine {
                guard let left = try? await replica.unsentNames(.whenever, limit: 50), !left.isEmpty else { break }
                if isVerified, !refusals.holdsAll(), engine.state.pendingRecordZoneChanges.isEmpty {
                    engine.state.add(pendingRecordZoneChanges: left.filter { !refusals.holdsBack($0) }.map { .saveRecord(recordID($0)) })
                    try? await engine.sendChanges()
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
        guard let engine, pushTask == nil else { return }
        if !isVerified { Task { await verify() } }
        pushTask = Task {
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            pushTask = nil
            do {
                try await queueUnsent()
                if isVerified, !engine.state.pendingRecordZoneChanges.isEmpty {
                    showProgress()
                    try await engine.sendChanges()
                    showProgress()
                }
                moveBlobs()
            } catch {
                fail(error)
            }
        }
    }

    /// Tries again what iCloud refused. Call it when the person comes back: they may have made room.
    public func retry() {
        (refusals, blobRefusals) = (Refusals(), Refusals())
        push(after: .zero)
    }

    private func showProgress() {
        guard let engine else { return }
        let left = resealTask == nil ? engine.state.pendingRecordZoneChanges.count : 0
        if refusals.hasNoRoom || blobRefusals.hasNoRoom {
            status = .problem(.storageFull)
        } else if let movingCount, movingCount > 0 {
            status = .resealing(movingCount)
        } else {
            status = left > 0 || blobBytes > 0 ? .sending(left, bytes: blobBytes) : .upToDate(Date())
        }
    }

    /// Reads what is new right now. An engine that was restored from a saved state asks the
    /// server only after a push or when the app comes to the front.
    @discardableResult
    public func pull() async -> Bool {
        guard engine != nil else { return false }
        do {
            var token = try await replica.state(StateKey.token).flatMap {
                try NSKeyedUnarchiver.unarchivedObject(ofClass: CKServerChangeToken.self, from: $0)
            }
            var more = true
            while more {
                let page = try await database.recordZoneChanges(inZoneWith: zoneID, since: token)
                let records = page.modificationResultsByID.values.compactMap { try? $0.get().record }
                let archived = try NSKeyedArchiver.archivedData(withRootObject: page.changeToken, requiringSecureCoding: true)
                try await absorb(records, deleted: page.deletions.map(\.recordID), state: (StateKey.token, archived))
                token = page.changeToken
                more = page.moreComing
            }
            if status == .problem(.offline) { retry() }
            if status == .problem(.offline) || status == .starting { showProgress() }
            if !isVerified { Task { await verify() } }
            checkBlobs()
            sendLate()
            reseal()
            return true
        } catch let error as CKError where error.code == .changeTokenExpired {
            try? await replica.setState(StateKey.token, nil)
            return false
        } catch let error as CKError where error.code == .zoneNotFound {
            // It is not made yet. If it was there before, everything in it is gone.
            if (try? await replica.state(StateKey.token)) != nil { zoneDeleted(isByPerson: false) } else if status == .starting { showProgress() }
            return true
        } catch let error as CKError where error.code == .userDeletedZone {
            zoneDeleted(isByPerson: true)
            return false
        } catch {
            fail(error)
            return false
        }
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
            if (try? await replica.hasLateBlobs()) == true { try? await replica.setState(StateKey.checkedBlobs, nil) }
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
        engine.state.add(pendingRecordZoneChanges: names.prefix(free).map { .saveRecord(recordID($0)) })
    }

    private func waitForRefused() {
        retryTask?.cancel()
        retryTask = nil
        guard engine != nil, let next = [refusals.next(), blobRefusals.next()].compactMap({ $0 }).min() else { return }
        retryTask = Task {
            try? await Task.sleep(until: next, tolerance: .seconds(1))
            if !Task.isCancelled { push() }
        }
    }

    // MARK: Receiving

    /// Only records of the zone of documents count. The other zones have their own readers.
    private func absorb(_ records: [CKRecord], deleted: [CKRecord.ID], state: (key: String, value: Data)? = nil) async throws {
        guard let sealer else { return }
        let deleted = deleted.filter { $0.zoneID == zoneID }
        var incoming: [Replica.Incoming] = []
        incoming.reserveCapacity(records.count)
        for record in records where record.recordID.zoneID == zoneID && record.recordType == Self.recordType {
            guard let body = record["body"] as? Data else { continue }
            let name = record.recordID.recordName
            do {
                let (key, document) = try SealedDocument.open(body, as: name, with: sealer)
                incoming.append(.init(name: name, key: key, document: document, base: record.systemFields, isOutdated: sealer.isOutdated(body)))
            } catch SealError.unknownKey, SealError.unknownVersion, SealError.unknownSuite, SealError.refusedSuite, WireError.unsupported {
                try await replica.park(name, body: body, base: record.systemFields)
            } catch {
                logger.error("A record could not be opened: \(String(describing: error), privacy: .public)")
            }
        }
        try await replica.merge(incoming, state: deleted.isEmpty ? state : nil)
        if !deleted.isEmpty { try await replica.gone(deleted.map(\.recordName), state: state) }
    }

    private func openParked(with sealer: Sealer) async throws {
        for item in try await replica.parked() {
            guard let (key, document) = try? SealedDocument.open(item.body, as: item.name, with: sealer) else { continue }
            try await replica.merge([.init(name: item.name, key: key, document: document, base: item.base)])
            try await replica.unpark(item.name)
        }
    }

    // MARK: Blobs

    private var blobs: CloudBlobs? { sealer.map { CloudBlobs(database: database, sealer: $0) } }

    /// Originals larger than this wait while the network is constrained.
    static let largeData = 100_000_000
    /// How long a reader waits for the next part of a device that is still sending, and for how long since a part
    /// came last.
    static let partPatience = Duration.seconds(30)
    static let partsArriveWithin: TimeInterval = 600

    /// The whole data of a clip from another device, in a file of the folder `partials`, or nil while that device is
    /// still sending it. The caller moves the file away. A download that was cut goes on from the parts that the file
    /// has. While parts keep coming, it waits for the next one.
    ///
    /// - Parameter progress: How much of it is here, from 0 to 1.
    public func blob(_ id: String, progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> URL? {
        guard let blob = try await replica.blob(of: id), let layout = try await replica.layout(of: blob), layout.parts > 0,
            layout.size <= CloudBlobs.sizeLimit
        else { return nil }
        let file = try partials.file(for: blob, .cloud)
        let size = Double(layout.size)
        // The key may change while it waits.
        while let blobs {
            if try await blobs.download(blob, layout, into: file, progress: { progress(Double($0) / size) }) { return file }
            let attributes = try? FileManager.default.attributesOfItem(atPath: file.path)
            let length = (attributes?[.size] as? NSNumber)?.intValue ?? 0
            guard length > 0, let changed = attributes?[.modificationDate] as? Date, changed.timeIntervalSinceNow > -Self.partsArriveWithin else {
                if length == 0 { try? FileManager.default.removeItem(at: file) }
                return nil
            }
            try await Task.sleep(for: Self.partPatience)
        }
        return nil
    }

    /// Sends and deletes parts of originals until nothing is left that may move now, for a background task of the
    /// system. It returns early when its task is cancelled, and the work goes on as long as the app runs.
    public func moveOriginals() async {
        moveBlobs()
        while blobTask != nil, !Task.isCancelled { try? await Task.sleep(for: .seconds(1)) }
    }

    /// Whether parts of originals over 100 MB may be sent. Not in Low Data Mode, so they wait for another network.
    public func setLargeDataAllowed(_ isAllowed: Bool) {
        guard isAllowed != isLargeDataAllowed else { return }
        isLargeDataAllowed = isAllowed
        if isAllowed { moveBlobs() }
    }

    /// Does what is to do for large data, a few parts at a time and always for the newest copy first, so a new
    /// picture goes before a long video. What fails is tried again later and does not hold up the rest.
    private func moveBlobs() {
        wantsBlobs = true
        guard blobTask == nil, isVerified, let blobs else { return }
        blobTask = Task {
            while wantsBlobs {
                wantsBlobs = false
                while let task = await nextBlobTask() {
                    do {
                        try await step(task, blobs)
                        guard !Task.isCancelled else { return }
                        blobRefusals.accept(task.blob.id)
                        await countMoving()
                    } catch {
                        guard !Task.isCancelled else { return }
                        fail(error)
                        Self.refuse(error, of: task, in: &blobRefusals)
                    }
                }
                guard !Task.isCancelled else { return }
            }
            blobTask = nil
            waitForRefused()
        }
    }

    /// What a failure of large data holds back. When iCloud has no room for an original, only originals at least as
    /// large wait: documents and smaller originals may still fit (B-0011).
    static func refuse(_ error: any Error, of task: Replica.BlobTask, in refusals: inout Refusals, at now: Refusals.Instant = .now) {
        if (error as? CKError)?.code == .quotaExceeded {
            refusals.refuseRoom(for: task.size, at: now)
        } else if holdsForAll(error) {
            refusals.refuseAll(at: now)
        } else {
            refusals.refuse(task.blob.id, at: now)
        }
    }

    private func nextBlobTask() async -> Replica.BlobTask? {
        guard !Task.isCancelled, !blobRefusals.holdsAll() else { return nil }
        var limit = blobRefusals.count + 16
        while let tasks = try? await replica.blobTasks(limit: limit) {
            if let task = tasks.first(where: mayMove) { return task }
            guard tasks.count == limit else { return nil }
            limit *= 4
        }
        return nil
    }

    private func mayMove(_ task: Replica.BlobTask) -> Bool {
        guard !blobRefusals.holdsBack(task.blob.id) else { return false }
        guard task.action == .upload else { return true }
        return !blobRefusals.holdsBack(size: task.size) && (isLargeDataAllowed || task.size <= Self.largeData)
    }

    /// A replica that was made anew knows the clips of this device from iCloud and not which of their
    /// originals had not been sent.
    private func checkBlobs() {
        guard let blobs, !isCheckingBlobs else { return }
        isCheckingBlobs = true
        Task {
            defer { isCheckingBlobs = false }
            do {
                guard try await replica.state(StateKey.checkedBlobs) == nil else { return }
                let missing = try await blobs.missing(replica.blobs().map { ($0.blob, $0.layout.parts) })
                guard engine != nil else { return }
                try await replica.sendAgain(missing)
                try await replica.setState(StateKey.checkedBlobs, Data([1]))
                if !missing.isEmpty { moveBlobs() }
            } catch {
                fail(error)
            }
        }
    }

    /// Parts of the data that go in one step.
    private static let partsInFlight = 2

    /// Deletes all parts of a copy, or sends the next parts of an upload and counts them.
    private func step(_ task: Replica.BlobTask, _ blobs: CloudBlobs) async throws {
        guard task.action == .upload else {
            try await blobs.delete(task.blob, parts: task.parts)
            return try await replica.finish(task)
        }
        guard task.done < task.parts, task.size <= CloudBlobs.sizeLimit, let layout = try await replica.layout(of: task.blob),
            layout.parts == task.parts, let source = try await source(of: task, layout, blobs)
        else {
            // There is nothing to send from here: the clip has changed, or the data is not on this device.
            return try await replica.finish(task)
        }
        let indices = Array(task.done..<min(task.done + Self.partsInFlight, task.parts))
        var parts: [Int: Data] = [:]
        for index in indices {
            let part: Data? = switch source {
            case .original(let reader): try reader.read(layout.range(of: index))
            case .older(let places): try await Self.part(index, of: task.blob, from: places)
            }
            // Not even iCloud has it.
            guard let part else { return try await replica.finish(task) }
            parts[index] = part
        }
        let results = await withTaskGroup(of: (Int, Result<Void, any Error>).self) { group in
            for (index, part) in parts {
                group.addTask {
                    do { return (index, .success(try await blobs.upload(part, part: index, of: task.blob, parts: task.parts))) } catch {
                        return (index, .failure(error))
                    }
                }
            }
            var results: [Int: Result<Void, any Error>] = [:]
            for await (index, result) in group { results[index] = result }
            return results
        }
        let saved = indices.prefix { (try? results[$0]?.get()) != nil }.count
        if saved > 0, let counted = try await replica.saved(task, through: task.done + saved), counted.done == counted.parts {
            try await replica.finish(counted)
        }
        if saved < indices.count, case .failure(let error) = results[indices[saved]] { throw error }
    }

    /// Where the parts of an upload come from.
    private enum Source {
        case original(OriginalReader)
        /// iCloud has the parts under another suite or key, and this device does not have the original.
        case older([CloudBlobs])
    }

    /// One part at a time, so that no whole original is in memory.
    private static func part(_ index: Int, of blob: Replica.Blob, from places: [CloudBlobs]) async throws -> Data? {
        for place in places {
            if let part = try await place.part(index, of: blob) { return part }
        }
        return nil
    }

    private func source(of task: Replica.BlobTask, _ layout: Clip.Blob, _ blobs: CloudBlobs) async throws -> Source? {
        if let original = try await original(task.blob.id), try original.size() == layout.size {
            return .original(try OriginalReader(original))
        }
        // When iCloud has every part as it should be, there is nothing to do.
        guard try await !blobs.missing([(task.blob, task.parts)]).isEmpty else { return nil }
        return .older([blobs] + (try await vault.oldKeys()).map { CloudBlobs(database: database, sealer: Sealer(key: $0)) })
    }

    /// Whether the next request would fail in the same way.
    private static func holdsForAll(_ error: any Error) -> Bool {
        switch (error as? CKError)?.code {
        case .networkUnavailable, .networkFailure, .notAuthenticated, .requestRateLimited, .serviceUnavailable,
            .zoneBusy, .accountTemporarilyUnavailable: true
        default: false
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
                showProgress()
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
        let pending = syncEngine.state.pendingRecordZoneChanges.filter { context.options.scope.contains($0) }
        return await CKSyncEngine.RecordZoneChangeBatch(pendingChanges: pending) { id in
            if let record = await self.record(for: id) { return record }
            syncEngine.state.remove(pendingRecordZoneChanges: [.saveRecord(id)])
            return nil
        }
    }

    private func record(for id: CKRecord.ID) async -> CKRecord? {
        guard let sealer, let outgoing = try? await replica.outgoing(id.recordName),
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

    /// Returns false when the record was written by a newer Deck and has to stay as it is.
    private func resolve(_ flight: Replica.Outgoing, with server: CKRecord) async throws -> Bool {
        guard let sealer else { return false }
        do {
            guard let body = server["body"] as? Data else { throw SealError.malformed }
            let (key, document) = try SealedDocument.open(body, as: flight.name, with: sealer)
            try await replica.resolve(flight, with: .init(name: flight.name, key: key, document: document, base: server.systemFields))
        } catch SealError.unknownVersion, SealError.unknownSuite, WireError.unsupported {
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
            lastCheck = nil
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
        lastCheck = nil
        Task {
            await inOrder { link in
                await link.close()
                do { try await link.replica.forgetCloud() } catch { link.fail(error) }
            }
            await start()
        }
    }

    private func haltForGood(_ problem: CloudStatus.Problem) {
        lastCheck = nil
        Task {
            await inOrder { link in
                do { try await link.pause(problem) } catch { link.fail(error) }
            }
        }
    }

    // MARK: Upkeep

    /// Removes tombstones that all devices have had time to see. Once a day is enough.
    public func prune(now: Date = Date()) async {
        guard let names = try? await replica.expiredTombstones(before: now.addingTimeInterval(-Replica.tombstoneLifetime), limit: 200),
            !names.isEmpty
        else { return }
        do {
            let (_, results) = try await database.modifyRecords(saving: [], deleting: names.map(recordID))
            let deleted = results.filter { (try? $0.value.get()) != nil }.map(\.key.recordName)
            try await replica.gone(deleted, now: now)
        } catch {
            fail(error)
        }
    }

    private func fail(_ error: any Error) {
        logger.error("Sync: \(String(describing: error), privacy: .private)")
        guard let error = error as? CKError else { return }
        switch error.code {
        case .notAuthenticated: status = .problem(.noAccount)
        case .networkUnavailable, .networkFailure: status = .problem(.offline)
        case .quotaExceeded: status = .problem(.storageFull)
        case .operationCancelled, .partialFailure: break
        default: status = .problem(.unavailable)
        }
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
