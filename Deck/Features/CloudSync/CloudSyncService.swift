// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import CloudKit
import DeckSync
import Observation
import SystemConfiguration

/// Syncs the history and the tags with the person's other devices through their iCloud.
///
/// `HistoryLink` connects the history with a replica of all documents, `CloudLink` connects the
/// replica with iCloud, and `DeviceLinks` reaches devices directly. This class opens and closes them
/// and says when to look for news.
@MainActor
@Observable
final class CloudSyncService {
    static let shared = CloudSyncService()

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

    /// Whether sync exists in this build.
    nonisolated static let isAvailable: Bool = {
        #if DEBUG
        if ProcessInfo.processInfo.environment["DECK_CLOUD_SYNC"] == "replica" { return true }
        #endif
        return usesICloud
    }()

    private(set) var isOn = isAvailable && DeckUserDefaults.cloudSyncEnabled
    private(set) var status = CloudStatus.off
    /// All devices that take part, this Mac first.
    private(set) var devices: [DeviceProfile] = []
    private(set) var thisDevice = ""
    /// Ids of the devices that are connected directly.
    private(set) var nearbyDevices: Set<String> = []

    private struct Connection {
        let file: ReplicaFile
        let replica: Replica
        let history: HistoryLink
        let cloud: CloudLink?
        var links: DeviceLinks?
        let listener: Task<Void, Never>
    }

    @ObservationIgnored private var connection: Connection?
    /// Opening and closing happen one after another.
    @ObservationIgnored private var transition: Task<Void, Never>?
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var outboxListener: Task<Void, Never>?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    @ObservationIgnored private var lastPrune = Date.distantPast

    private init() {}

    // MARK: Switching

    /// Call once, after the history is open.
    func start() {
        guard isOn else {
            DeckSQLManager.shared.stopSyncRecording()
            return
        }
        begin()
    }

    func setOn(_ isOn: Bool) {
        guard Self.isAvailable, self.isOn != isOn else { return }
        self.isOn = isOn
        DeckUserDefaults.cloudSyncEnabled = isOn
        if isOn { begin(isAskedFor: true) } else { end() }
    }

    private func begin(isAskedFor: Bool = false) {
        status = .starting
        observe()
        // The triggers have written. A few changes usually come together.
        let (signals, signal) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        DeckSQLManager.shared.startSyncRecording { signal.yield() }
        outboxListener = Task(priority: .utility) { [weak self] in
            for await _ in signals {
                try? await Task.sleep(for: .milliseconds(50))
                self?.runHistory()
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
        outboxListener?.cancel()
        outboxListener = nil
        DeckDataStore.shared.encryptionChanged = nil
        if Self.usesICloud { NSApp.unregisterForRemoteNotifications() }
        schedule { service in
            await service.leave()
            let file = service.connection?.file ?? service.file
            await service.close()
            DeckSQLManager.shared.stopSyncRecording()
            file.remove()
            service.status = .off
            service.devices = []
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
        do {
            let (file, isProtected) = (file, isProtected)
            let number = try DeviceNumber.current()
            let device = String(number, radix: 16)
            let (commits, commit) = AsyncStream.makeStream(of: [Replica.Change].self)
            let replica = try await Self.openFile(file, device: number, isProtected: isProtected) { commit.yield($0) }
            let identity = try await ReplicaFile.identity(of: replica)

            let cloud = Self.usesICloud
                ? CloudLink(
                    replica: replica, container: CKContainer(identifier: Self.container), keys: KeychainKeyStore(group: nil),
                    original: { try await HistoryBlobSource(store: .shared).blob(for: $0) },
                    report: { status in Task { @MainActor in CloudSyncService.shared.report(status) } })
                : nil
            let history = HistoryLink(
                replica: replica, identity: identity, device: device, remoteBlobs: cloud,
                devicesChanged: { Task { @MainActor in await CloudSyncService.shared.loadDevices() } })
            let listener = Task(priority: .utility) {
                for await changes in commits {
                    guard changes.first?.origin == .person else {
                        Task(priority: .utility) { await history.run() }
                        continue
                    }
                    await CloudSyncService.shared.connection?.links?.hand(changes)
                    await cloud?.push()
                }
            }
            connection = Connection(file: file, replica: replica, history: history, cloud: cloud, links: nil, listener: listener)
            thisDevice = device
            // What was not sent before the app ended goes first, so that it is older than news.
            runHistory()
            await loadDevices()
            refresh(isAskedFor: isAskedFor)
        } catch {
            await log.error("Sync could not start: \(error)")
            status = .problem(.unavailable)
        }
    }

    @concurrent private nonisolated static func openFile(
        _ file: ReplicaFile, device: UInt64, isProtected: Bool, committed: @escaping @Sendable ([Replica.Change]) -> Void
    ) async throws -> Replica {
        try file.open(device: device, isProtected: isProtected, committed: committed)
    }

    private func close() async {
        guard let connection else { return }
        self.connection = nil
        connection.listener.cancel()
        refreshTask?.cancel()
        refreshTask = nil
        await connection.links?.stop()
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
        guard let connection, let cloud = connection.cloud else { return }
        let key = DocumentKey(.device, thisDevice)
        guard (try? await connection.replica.edit { try $0.delete(key) }) != nil else { return }
        await cloud.push(after: .zero)
        for _ in 0..<30 {
            guard let unsent = try? await connection.replica.unsentNames(.now), !unsent.isEmpty else { return }
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    private func report(_ status: CloudStatus) {
        guard isOn, connection != nil else { return }
        // The link is off for a moment when it changes its key.
        self.status = status == .off ? .starting : status
    }

    // MARK: Looking for news

    private func observe() {
        func on(_ center: NotificationCenter, _ name: Notification.Name, _ action: @escaping @MainActor (CloudSyncService) -> Void) {
            observers.append((center, center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { if let self { action(self) } }
            }))
        }
        on(NSWorkspace.shared.notificationCenter, NSWorkspace.didWakeNotification) { service in
            Task { await service.connection?.links?.restart() }
            service.refresh()
        }
        on(.default, NSApplication.didBecomeActiveNotification) { service in
            // The person may have made room in iCloud.
            Task { await service.connection?.cloud?.retry() }
            service.refresh()
        }
        on(.default, .tagsChanged) { $0.runHistory() }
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
        if Self.usesICloud { NSApp.registerForRemoteNotifications() }
    }

    /// Asks iCloud for news. Call it when they are likely or about to be seen.
    func refresh() { refresh(isAskedFor: false) }

    /// - Parameter isAskedFor: The person turned sync on just now, also after it had stopped by itself.
    private func refresh(isAskedFor: Bool) {
        guard let connection else {
            // It could not be opened before, for example while the Keychain was locked.
            if isOn { schedule { await $0.open() } }
            return
        }
        guard refreshTask == nil else { return }
        refreshTask = Task(priority: .userInitiated) {
            defer { if !Task.isCancelled { refreshTask = nil } }
            if let cloud = connection.cloud {
                await cloud.start(isAskedFor: isAskedFor)
                if [.problem(.accountChanged), .problem(.dataDeleted)].contains(await cloud.status) { return await unlink() }
                await link(to: connection.replica, with: cloud.sealer)
                guard await cloud.pull() else { return runHistory() }
            }
            guard !Task.isCancelled else { return }
            do {
                try await connection.history.join()
                await updateProfile(in: connection.replica)
            } catch {
                await log.warn("Sync could not begin: \(error)")
            }
            if connection.cloud == nil { status = .upToDate(Date()) }
            Task(priority: .utility) { await connection.history.caughtUp() }
            if let cloud = connection.cloud, lastPrune.timeIntervalSinceNow < -Self.pruneInterval {
                lastPrune = Date()
                await cloud.prune()
                await self.connection?.links?.sweep()
            }
        }
    }

    /// A notification says that something changed in iCloud.
    func remoteNotification() {
        refresh()
        if let links = connection?.links { Task { await links.poll() } }
    }

    // MARK: Other devices

    private func link(to replica: Replica, with sealer: Sealer?) async {
        guard let sealer, !Task.isCancelled, connection?.replica === replica, connection?.links?.key != sealer.key.id else { return }
        let old = connection?.links
        let links = DeviceLinks(
            sealer: sealer, database: CKContainer(identifier: Self.container).privateCloudDatabase, device: thisDevice, replica: replica,
            peersChanged: { [weak self] in self?.nearbyDevices = $0 },
            paceChanged: { [weak self] in Task { await self?.updateProfile(in: replica) } })
        connection?.links = links
        await old?.stop()
        await links.start()
    }

    /// Sync has stopped until the person turns it on again.
    private func unlink() async {
        let links = connection?.links
        connection?.links = nil
        await links?.stop()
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
    /// Shows a state in the settings without being in it.
    func show(_ status: CloudStatus, devices: [DeviceProfile], nearby: Set<String> = [], isOn: Bool = true) {
        self.isOn = isOn
        nearbyDevices = nearby
        self.status = status
        self.devices = devices
        thisDevice = devices.first?.id ?? ""
    }

    var debugReplica: Replica? { connection?.replica }
    #endif
}
