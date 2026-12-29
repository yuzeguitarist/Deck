// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import CloudKit
import DeckSync
import Observation
import SystemConfiguration

/// Syncs the history and the tags with the person's other devices: through their iCloud, directly with
/// those nearby, or both.
///
/// `HistoryLink` connects the history with a replica of all documents, `CloudLink` connects the
/// replica with iCloud, and `DeviceLinks` reaches devices directly. This class opens and closes them
/// and says when to look for news.
@MainActor
@Observable
final class CloudSyncService {
    static let shared = CloudSyncService()
    /// Existing instance once created; checking does not instantiate CloudKit or DeckSync.
    private(set) static weak var existing: CloudSyncService?

    private nonisolated static let container = "iCloud.app.deckclip.Deck"
    private nonisolated static let pullInterval: TimeInterval = 60
    /// How long a device may look as if it was seen last.
    private nonisolated static let profileInterval: TimeInterval = 6 * 3600
    private nonisolated static let pruneInterval: TimeInterval = 24 * 3600

    /// Whether this build may use iCloud. Without the entitlement CloudKit ends the app.
    nonisolated static let usesICloud: Bool = {
        guard let task = SecTaskCreateFromSelf(nil) else { return false }
        let services = SecTaskCopyValueForEntitlement(task, "com.apple.developer.icloud-services" as CFString, nil) as? [String]
        return services?.contains("CloudKit") ?? false
    }()

    private(set) var isCloudOn = usesICloud && DeckUserDefaults.cloudSyncEnabled
    private(set) var isNearbyOn = DeckUserDefaults.nearbySyncEnabled
    var isOn: Bool { isCloudOn || isNearbyOn }

    /// Of iCloud.
    private(set) var status = CloudStatus.off
    private(set) var remainingOriginals = 0
    /// How the devices get the key of iCloud. Nil until iCloud was asked.
    private(set) var mode: VaultMode?
    private(set) var isChangingMode = false
    /// All devices that take part, this Mac first.
    private(set) var devices: [DeviceProfile] = []
    private(set) var thisDevice = ""
    /// The devices that are connected directly, and how.
    private(set) var nearbyDevices: [String: NearbyWay] = [:]
    private(set) var bluetooth = BluetoothState.idle
    /// Devices that were refused because they have other keys than before.
    private(set) var changedDevices: Set<String> = []
    /// What another device scans to join, while it is shown.
    private(set) var pairingCode: PairingCode?
    /// Whether a code is shown or on its way.
    private(set) var isShowingCode = false
    /// Whether this Mac currently holds a nearby pairing key.
    private(set) var isPaired = false

    /// Whether a sync transfer, key change or device pairing is under way.
    var isBusy: Bool {
        if isChangingMode || isShowingCode || pairingCode != nil { return true }
        switch status {
        case .sending: return !status.isWaitingForNetwork
        case .resealing: return true
        case .off, .starting, .upToDate, .queued, .problem: return false
        }
    }

    /// iCloud sync is off, or could not start.
    struct NoConnection: Error {}

    private struct Connection {
        let file: ReplicaFile
        let replica: Replica
        let history: HistoryLink
        let cloud: CloudLink?
        let links: DeviceLinks
        let listener: Task<Void, Never>
    }

    @ObservationIgnored private var connection: Connection?
    /// Opening and closing happen one after another.
    @ObservationIgnored private var transition: Task<Void, Never>?
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var notificationPending = false
    @ObservationIgnored private var outboxListener: Task<Void, Never>?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    @ObservationIgnored private var lastPrune = Date.distantPast
    @ObservationIgnored private var offers: Task<Void, Never>?
    @ObservationIgnored private var joining: Task<Void, Never>?

    private init() {
        Self.existing = self
    }

    // MARK: Switching

    /// Call once, after the history is open.
    func start() {
        guard isOn else {
            DeckSQLManager.shared.stopSyncRecording()
            return
        }
        begin()
    }

    func setCloudOn(_ isOn: Bool) {
        guard Self.usesICloud, isCloudOn != isOn else { return }
        let wasOn = self.isOn
        isCloudOn = isOn
        DeckUserDefaults.cloudSyncEnabled = isOn
        change(wasOn: wasOn, isAskedFor: isOn)
    }

    func setNearbyOn(_ isOn: Bool) {
        guard isNearbyOn != isOn else { return }
        let wasOn = self.isOn
        isNearbyOn = isOn
        DeckUserDefaults.nearbySyncEnabled = isOn
        change(wasOn: wasOn)
    }

    private func change(wasOn: Bool, isAskedFor: Bool = false) {
        if !isOn {
            end()
        } else if !wasOn {
            begin(isAskedFor: isAskedFor)
        } else {
            // One of the two stays on, and what is known stays.
            status = isCloudOn ? .starting : .off
            schedule { await $0.close(); await $0.open(isAskedFor: isAskedFor) }
        }
    }

    private func begin(isAskedFor: Bool = false) {
        status = isCloudOn ? .starting : .off
        observe()
        // Send the first copy immediately. Coalesce only the rest of a burst.
        let (signals, signal) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        DeckSQLManager.shared.startSyncRecording { signal.yield() }
        outboxListener = Task(priority: .utility) { [weak self] in
            var earliest = ContinuousClock.now
            for await _ in signals {
                if earliest > .now { try? await Task.sleep(until: earliest) }
                guard !Task.isCancelled else { return }
                earliest = .now + .milliseconds(50)
                await self?.connection?.history.run()
            }
        }
        schedule { await $0.open(isAskedFor: isAskedFor) }
    }

    private func end() {
        observers.forEach { $0.0.removeObserver($0.1) }
        observers = []
        timer?.invalidate()
        timer = nil
        refreshTask?.cancel()
        refreshTask = nil
        notificationPending = false
        outboxListener?.cancel()
        outboxListener = nil
        DeckDataStore.shared.encryptionChanged = nil
        if Self.usesICloud { NSApp.unregisterForRemoteNotifications() }
        hideCode()
        schedule { service in
            await service.leave()
            let file = service.connection?.file ?? service.file
            await service.close()
            // Switched on again meanwhile: recording has begun anew, and the file is opened again.
            guard !service.isOn else { return }
            DeckSQLManager.shared.stopSyncRecording()
            file.remove()
            service.status = .off
            service.devices = []
            service.changedDevices = []
        }
    }

    private func schedule(_ work: @escaping @MainActor (CloudSyncService) async -> Void) {
        let previous = transition
        transition = Task {
            await previous?.value
            await work(self)
        }
    }

    /// Waits until switching is done.
    func settle() async { await transition?.value }

    // MARK: Opening and closing

    private var file: ReplicaFile { ReplicaFile(directory: DeckSQLManager.shared.getStorageDirectory()) }

    private var isProtected: Bool {
        #if DEBUG
        if MemOptIsolation.isActive { return false }
        #endif
        return DeckUserDefaults.securityModeEnabled
    }

    private func open(isAskedFor: Bool = false) async {
        guard isOn, connection == nil else { return }
        let opening = Diagnostics.begin(.syncOpen)
        do {
            if Self.usesICloud {
                if isCloudOn { NSApp.registerForRemoteNotifications() } else { NSApp.unregisterForRemoteNotifications() }
            }
            let (file, isProtected) = (file, isProtected)
            let number = try DeviceSecrets.number()
            let device = String(number, radix: 16)
            let (commits, commit) = AsyncStream.makeStream(of: [Replica.Change].self)
            let replica = try await file.open(device: number, isProtected: isProtected) { commit.yield($0) }
            let identity = try await ReplicaFile.identity(of: replica)

            let links = DeviceLinks(
                device: device, replica: replica, isNearbyOn: isNearbyOn,
                event: { [weak self] in self?.take($0) },
                paceChanged: { [weak self] in Task { await self?.updateProfile(in: replica) } })
            let cloud = isCloudOn && Self.usesICloud
                ? CloudLink(
                    replica: replica, container: CKContainer(identifier: Self.container),
                    keys: VaultKeyring(shared: KeychainKeyStore(group: nil), own: DeviceSecrets.store),
                    original: { try await HistoryBlobSource(store: .shared).blob(for: $0) }, partials: RemoteBlobSource.partials,
                    report: { status in Task { @MainActor in await CloudSyncService.shared.report(status, from: replica) } })
                : nil
            let history = HistoryLink(
                replica: replica, identity: identity, device: device, remoteBlobs: RemoteBlobSource(nearby: links.nearby, cloud: cloud),
                devicesChanged: { Task { @MainActor in await CloudSyncService.shared.loadDevices() } },
                originalReceived: { id in
                    await links.nearby?.originalStored(id)
                    await cloud?.originalAvailable(id)
                })
            let listener = Task(priority: .utility) {
                for await changes in commits {
                    // Whoever made the change, a third device may hear it only from here.
                    await links.nearby?.push(changes)
                    if changes.first?.origin == .person {
                        await cloud?.push()
                    } else {
                        Task(priority: .utility) { await history.run() }
                    }
                }
            }
            connection = Connection(file: file, replica: replica, history: history, cloud: cloud, links: links, listener: listener)
            thisDevice = device
            if links.nearby != nil {
                await updateProfile(in: replica)
                await start(links)
                await cloud?.share(with: links.nearby)
            }
            isPaired = (try? await links.pairing.isPaired) ?? false
            // What was not sent before the app ended goes first, so that it is older than news.
            runHistory()
            await loadDevices()
            refresh(isAskedFor: isAskedFor)
            opening?.finish()
        } catch {
            opening?.finish(error is KeychainKeyFailure ? .keyUnavailable : .failed)
            await log.error("Sync could not start: \(error)")
            status = .problem(.unavailable)
            guard error is KeychainKeyFailure else { return }
            Task {
                _ = await SecurityService.historyKey.loadOnceAllowed()
                schedule { await $0.open(isAskedFor: isAskedFor) }
            }
        }
    }

    /// Tried again later when the Keychain could not be read.
    private func start(_ links: DeviceLinks) async {
        do {
            try await links.start()
        } catch {
            await log.error("Sync with nearby devices could not start: \(error)")
        }
    }

    private func close() async {
        guard let connection else { return }
        self.connection = nil
        remainingOriginals = 0
        connection.listener.cancel()
        refreshTask?.cancel()
        refreshTask = nil
        notificationPending = false
        joining?.cancel()
        joining = nil
        await connection.links.stop()
        (nearbyDevices, bluetooth) = ([:], .idle)
        await connection.history.stop()
        await connection.cloud?.stop()
    }

    /// Not awaited: a first reading of the history takes minutes.
    private func runHistory() {
        guard let history = connection?.history else { return }
        Task(priority: .utility) { await history.run() }
    }

    /// Takes this Mac off the list of devices, if that is possible within a few seconds.
    private func leave() async {
        guard let connection else { return }
        let key = DocumentKey(.device, thisDevice)
        guard (try? await connection.replica.edit { try $0.delete(key) }) != nil else { return }
        await connection.links.nearby?.push()
        guard let cloud = connection.cloud else { return _ = try? await Task.sleep(for: .milliseconds(nearbyDevices.isEmpty ? 0 : 500)) }
        await cloud.push(after: .zero)
        for _ in 0..<30 {
            guard let unsent = try? await connection.replica.unsentNames(.now), !unsent.isEmpty else { return }
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    private func report(_ status: CloudStatus, from replica: Replica) async {
        guard let connection, connection.replica === replica, let cloud = connection.cloud else { return }
        let snapshot = await cloud.snapshot
        guard self.connection?.cloud === cloud, status == snapshot.status else { return }
        // The link is off for a moment when it changes its key.
        self.status = status == .off ? .starting : status
        remainingOriginals = snapshot.originals
        mode = snapshot.mode
        // A device that came near while iCloud was starting was left to iCloud.
        if case .problem = status { joinNearby() }
        await connection.links.setRelay(snapshot.sealer, database: CKContainer(identifier: Self.container).privateCloudDatabase)
        guard self.connection?.cloud === cloud else { return }
        await connection.links.nearby?.setCloudWorks(self.status.isWorking)
    }

    // MARK: Looking for news

    private func observe() {
        func on(_ center: NotificationCenter, _ name: Notification.Name, _ action: @escaping @MainActor (CloudSyncService) -> Void) {
            observers.append((center, center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { if let self { action(self) } }
            }))
        }
        on(NSWorkspace.shared.notificationCenter, NSWorkspace.didWakeNotification) { service in
            Task { await service.connection?.links.nearby?.reconnect() }
            service.refresh()
        }
        on(.default, NSApplication.didBecomeActiveNotification) { service in
            // The person may have made room in iCloud.
            Task { await service.connection?.cloud?.retry() }
            service.refresh()
        }
        on(.default, .tagsChanged) { $0.runHistory() }
        on(.default, .remoteClipboardDetected) { service in
            if service.isNearbyOn { service.wakeNearbyDevices() }
            if service.isCloudOn { service.refresh() }
        }
        on(.default, .historyStorageChanged) { $0.schedule { await $0.moveFile() } }
        DeckDataStore.shared.encryptionChanged = { [weak self] in
            self?.schedule { await $0.close(); await $0.open() }
            await self?.settle()
        }
        // A push may not reach an app in the background.
        let timer = Timer(timeInterval: Self.pullInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        timer.tolerance = Self.pullInterval / 4
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// Asks iCloud for news. Call it when they are likely or about to be seen.
    func refresh() { refresh(isAskedFor: false) }

    /// The person is about to look at the clips. An iPhone nearby that sleeps is woken, and brings what it has kept.
    func wakeNearbyDevices() {
        guard let nearby = connection?.links.nearby else { return }
        Task { await nearby.wakeOthers() }
    }

    /// - Parameter isAskedFor: The person turned sync on just now, also after it had stopped by itself.
    private func refresh(isAskedFor: Bool, notified: Bool = false) {
        guard let connection else {
            // It could not be opened before, for example while the Keychain was locked.
            if isOn { schedule { await $0.open() } }
            return
        }
        guard refreshTask == nil else {
            if notified { notificationPending = true }
            return
        }
        refreshTask = Task(priority: .userInitiated) {
            defer {
                if !Task.isCancelled {
                    refreshTask = nil
                    if notificationPending {
                        notificationPending = false
                        refresh(isAskedFor: false, notified: true)
                    }
                }
            }
            guard !Task.isCancelled else { return }
            await start(connection.links)
            if let cloud = connection.cloud {
                await cloud.start(isAskedFor: isAskedFor)
                let pulled = await cloud.pull(joiningCurrent: !notified)
                guard !Task.isCancelled else { return }
                guard pulled else { return runHistory() }
                await join(connection)
            } else {
                joinNearby()
            }
            guard !Task.isCancelled else { return }
            if let cloud = connection.cloud, lastPrune.timeIntervalSinceNow < -Self.pruneInterval {
                if await cloud.prune() { lastPrune = Date() }
                await connection.links.sweep()
            }
        }
    }

    /// The replica has what the other devices have, so the history can meet it.
    private func join(_ connection: Connection) async {
        guard !Task.isCancelled else { return }
        do {
            try await connection.history.join()
            await updateProfile(in: connection.replica)
        } catch {
            await log.warn("Sync could not begin: \(error)")
        }
        Task(priority: .utility) { await connection.history.caughtUp() }
    }

    /// Without iCloud the history waits for the first device that comes near, and for everything that it has.
    private func joinNearby() {
        guard joining == nil, let connection, let nearby = connection.links.nearby else { return }
        if connection.cloud != nil { guard case .problem = status else { return } }
        joining = Task {
            while !Task.isCancelled, !nearbyDevices.isEmpty {
                if await nearby.isCaughtUp {
                    await join(connection)
                    break
                }
                try? await Task.sleep(for: .milliseconds(300))
            }
            if !Task.isCancelled { joining = nil }
        }
    }

    /// A notification says that something changed in iCloud.
    func remoteNotification() {
        refresh(isAskedFor: false, notified: true)
        if let links = connection?.links { Task { await links.poll() } }
    }

    // MARK: Other devices

    private func take(_ event: NearbyLink.Event) {
        switch event {
        case .peers(let peers):
            if let history = connection?.history, peers.contains(where: { nearbyDevices[$0.key] != $0.value }) {
                Task(priority: .utility) { await history.sourceChanged() }
            }
            if peers != nearbyDevices {
                if let cloud = connection?.cloud { Task { await cloud.flushQueued() } }
                let bluetooth = peers.values.count { $0 == .bluetooth }
                Task { await log.info("Nearby devices: \(peers.count) connected, \(bluetooth) of them over Bluetooth") }
            }
            nearbyDevices = peers
            changedDevices.subtract(peers.keys)
            joinNearby()
        case .bluetooth(let state):
            if state != bluetooth {
                // In words: a published build does not keep the names of the cases.
                let words = switch state {
                case .idle: "not in use"
                case .off: "off"
                case .notAllowed: "not allowed"
                case .unsupported: "not supported"
                case .searching: "searching"
                case .connected: "connected"
                }
                Task { await log.info("Bluetooth for nearby devices: \(words)") }
            }
            bluetooth = state
        case .joined(let device):
            isPaired = true
            changedDevices.remove(device)
            hideCode()
        case .identityChanged(let device): changedDevices.insert(device)
        case .relay, .keyboard: break
        }
    }

    /// Shows a code for another device until it has joined or `hideCode` is called. A code counts for a few
    /// minutes, and then there is a new one. Without a link to nearby devices it ends at once.
    func showCode() {
        guard offers == nil else { return }
        isShowingCode = true
        offers = Task {
            // Sync may be switching on just now.
            await settle()
            guard !Task.isCancelled else { return }
            guard let nearby = connection?.links.nearby else { return hideCode() }
            while !Task.isCancelled {
                do {
                    let code = try await nearby.makeOffer()
                    guard !Task.isCancelled else { return await nearby.cancelOffer() }
                    pairingCode = code
                    try await Task.sleep(for: .seconds(max(code.expires.timeIntervalSinceNow, 1)))
                } catch is CancellationError {
                    return
                } catch {
                    await log.error("A code for another device could not be made: \(error)")
                    if !Task.isCancelled { hideCode() }
                    return
                }
            }
        }
    }

    func hideCode() {
        offers?.cancel()
        offers = nil
        isShowingCode = false
        guard pairingCode != nil else { return }
        pairingCode = nil
        if let nearby = connection?.links.nearby { Task { await nearby.cancelOffer() } }
    }

    /// Whether this Mac already has a nearby pairing key that joining another device's code would replace.
    func hasNearbyPairing() async -> Bool {
        await settle()
        if let nearby = connection?.links.nearby {
            let paired = (try? await nearby.isPaired) ?? isPaired
            isPaired = paired
            return paired
        }
        let paired = (try? NearbyLink.hasPairing(in: DeviceSecrets.store)) ?? isPaired
        isPaired = paired
        return paired
    }

    /// Joins the device that shows the code.
    func join(_ code: PairingCode) async throws {
        setNearbyOn(true)
        await settle()
        guard let nearby = connection?.links.nearby else { throw PairingError.notFound }
        _ = try await nearby.join(code)
        isPaired = true
    }

    /// Whether the other paired devices have to be added again when this one is removed.
    func isPaired(with device: String) async -> Bool {
        await settle()
        return await connection?.links.pairing.isPaired(with: device) ?? false
    }

    /// Takes a device off the list and ends the pairing with it. It keeps what it has.
    func remove(_ device: String) async throws {
        // A newly enabled transport must not read the key until removal has finished.
        let previous = transition
        let removal = Task {
            await previous?.value
            guard let connection else { throw NoConnection() }
            let pairing = connection.links.pairing
            if try await pairing.isPaired, await pairing.isPaired(with: device) { try await pairing.forgetPairing() }
            try await pairing.forget(device)
            isPaired = try await pairing.isPaired
            try await connection.replica.edit { try $0.delete(DocumentKey(.device, device)) }
            changedDevices.remove(device)
            await loadDevices()
        }
        transition = Task { _ = await removal.result }
        try await removal.value
    }

    /// Those of the devices that get the new key of the mode `pairedOnly` without a code: the ones that this Mac
    /// has met. None without nearby sync.
    func keyGuests(among devices: Set<String>) async -> Set<String> {
        await settle()
        #if DEBUG
        if isAskingForKeyGuests { try? await Task.sleep(for: .seconds(60)) }
        if let shownKeyGuests { return devices.intersection(shownKeyGuests) }
        #endif
        return await connection?.cloud?.keyGuests(among: devices) ?? []
    }

    /// - Parameter devices: Those that get the new key of the mode `pairedOnly` without a code.
    /// - Throws: Without a connection to iCloud, once switching is done. Then nothing has changed.
    func setMode(_ new: VaultMode, for devices: Set<String> = []) async throws {
        await settle()
        guard !isChangingMode else { return }
        guard let cloud = connection?.cloud else { throw NoConnection() }
        isChangingMode = true
        defer { isChangingMode = false }
        try await cloud.setMode(new, for: devices)
        mode = await cloud.mode
    }

    /// The history moved to another folder, and the replica follows.
    private func moveFile() async {
        guard let old = connection, old.file.path != file.path else { return }
        let new = file
        await old.history.stop()
        do {
            try await old.file.copy(to: new, from: old.replica)
        } catch {
            await log.warn("The sync file could not be moved and is made anew: \(error)")
        }
        await close()
        old.file.remove()
        await open()
    }

    // MARK: Devices

    private func updateProfile(in replica: Replica) async {
        guard connection?.replica === replica else { return }
        let key = DocumentKey(.device, thisDevice)
        let answersQuestions = RemoteAIService.shared.isOn
        let name = SCDynamicStoreCopyComputerName(nil, nil) as String? ?? "Mac"
        let known = (try? await replica.document(key)).flatMap { $0 }.flatMap { DeviceProfile(id: key.id, $0) }
        if let known, known.name == name, known.answersQuestions == answersQuestions, known.seen.timeIntervalSinceNow > -Self.profileInterval { return }
        let profile = DeviceProfile(id: key.id, name: name, model: .mac, answersQuestions: answersQuestions, seen: Date())
        _ = try? await replica.edit { try $0.write(profile) }
        await loadDevices()
    }

    private func loadDevices() async {
        guard let replica = connection?.replica, let documents = try? await replica.documents(.device) else { return }
        let this = thisDevice
        devices = documents.compactMap { DeviceProfile(id: $0.0.id, $0.1) }
            .sorted { ($0.id == this ? .distantFuture : $0.seen) > ($1.id == this ? .distantFuture : $1.seen) }
    }

    #if DEBUG
    /// Who `keyGuests` names while a state is shown. Set, the page opens with the choice of who gets the new key.
    @ObservationIgnored private(set) var shownKeyGuests: Set<String>?
    /// Whether `keyGuests` takes a minute to answer while a state is shown.
    @ObservationIgnored private var isAskingForKeyGuests = false

    /// Shows a state in the settings without being in it.
    func show(
        _ status: CloudStatus, devices: [DeviceProfile], nearby: [String: NearbyWay] = [:], isCloudOn: Bool = true, isNearbyOn: Bool = true,
        mode: VaultMode? = .automatic, bluetooth: BluetoothState = .connected, keyGuests: Set<String>? = nil, isAskingForKeyGuests: Bool = false,
        remainingOriginals: Int = 0
    ) {
        (self.isCloudOn, self.isNearbyOn, self.mode, self.bluetooth) = (isCloudOn, isNearbyOn, mode, bluetooth)
        (shownKeyGuests, self.isAskingForKeyGuests) = (keyGuests, isAskingForKeyGuests)
        nearbyDevices = nearby
        self.status = status
        self.remainingOriginals = remainingOriginals
        self.devices = devices
        thisDevice = devices.first?.id ?? ""
    }

    var debugReplica: Replica? { connection?.replica }
    var debugNearby: NearbyLink? { connection?.links.nearby }
    #endif
}

private extension CloudLink {
    /// Keep the number of originals and their remaining bytes from the same update.
    var snapshot: (status: CloudStatus, originals: Int, mode: VaultMode?, sealer: Sealer?) {
        (status, remainingOriginals, mode, sealer)
    }
}

extension CloudStatus {
    nonisolated var isWaitingForNetwork: Bool {
        if case .queued = self { return true }
        guard case .sending(0, bytes: 0, waiting: let waiting) = self else { return false }
        return waiting > 0
    }

    /// Whether iCloud brings documents right now.
    fileprivate nonisolated var isWorking: Bool {
        switch self {
        case .sending, .queued, .resealing, .upToDate: true
        case .off, .starting, .problem: false
        }
    }
}
