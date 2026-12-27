// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CryptoKit
public import Foundation
import os

/// Connects the devices of a person directly, over the network and over Bluetooth.
///
/// Two connected devices bring their replicas together completely, also without iCloud and also with
/// what one of them heard from a third. Devices find each other by a secret that they share: the key
/// of the person's iCloud, the key of a device they were paired with, or both.
///
/// Two devices can be connected over both ways at once. Each tells the other over which one it wants
/// to hear: the network when it is there. Bluetooth then stays connected without sending anything,
/// which costs no more than waiting for the doorbell, and goes on at once when the network ends.
public actor NearbyLink: RelayChannel {
    public static let serviceType = "_deck-sync._tcp"
    /// Maximum bytes allowed in a single keyboard personalization payload sent over Nearby.
    public static let keyboardPayloadLimit = NearbyMessage.keyboardLimit

    public enum Event: Sendable {
        case relay(RelayMessage)
        /// A keyboard personalization payload from a connected device.
        case keyboard(from: String, Data)
        /// Ids of the devices that are connected now, and how.
        case peers([String: NearbyWay])
        case bluetooth(BluetoothState)
        /// The device has joined with the code that this one shows. The code is of no use any more.
        case joined(String)
        /// Somebody has the shared secret and says to be this device, with other keys than before. The
        /// connection was refused. After `forget` the device can be met anew.
        case identityChanged(String)
    }

    private struct Route {
        let connection: NearbyConnection
        let exchange: Exchange
        let key: VaultKey.ID
        let suite: Suite
        let transcript: Data
        var isResting: Bool
        var fellAsleep = false
        var asksForReceipts = false
        var reportsReceipts = false
        var receipts: [UInt64: ContinuousClock.Instant] = [:]
        var downloaded: [String: Replica.Blob] = [:]
        /// The newest secret that both devices have from this connection.
        var base: ChainSecret
        /// While fresh secrets are agreed on.
        var freshKeys: [AgreementKey] = []
    }

    private struct Other {
        let run: UInt64
        var routes: [NearbyWay: Route] = [:]
        /// The way over which this device asked to be told.
        var asked: NearbyWay?
        /// The way over which the other device wants to be told.
        var outlet: NearbyWay?
        var lastNumber: UInt64 = 0
        /// Whether everything that the other device had is here.
        var isComplete = false
        var live = LiveCopies()

        /// The route that the other device listens to, then the others.
        var inOrder: [Route] { routes.sorted { ($0.key == outlet ? 1 : 0, $0.key) > ($1.key == outlet ? 1 : 0, $1.key) }.map(\.value) }
        var best: Route? { inOrder.first }
    }

    private struct Joining {
        let code: PairingCode
        /// Says to the host that it is the same guest, when the first connection ended too early.
        let guest: Data
        let continuation: CheckedContinuation<String, any Error>
    }

    /// How many connections may wait for their first frame. Nobody has so many devices.
    private static let strangerLimit = 8
    /// How long two devices may take to join once they are connected.
    private static let joiningPatience = Duration.seconds(30)
    /// How long an app in the background keeps a connection on which nothing happens.
    static let restingPatience = Duration.seconds(3)
    /// How long a connection to an app in the background may be quiet. That app closes it first, unless the system
    /// stops the app before.
    static let sleepingPatience = Duration.seconds(5)
    /// How often a device is rung for one original that does not come.
    private static let fruitlessLimit = 6
    /// How long two devices may take to show who they are.
    private static let introductionPatience = Duration.seconds(60)
    /// Two devices agree on fresh secrets when the last ones are older.
    static let freshness: TimeInterval = 24 * 3600
    /// A device that was not seen for so long is not looked for.
    private static let memory: TimeInterval = 30 * 24 * 3600

    private let replica: Replica
    private let device: String
    private let model: DeviceProfile.Model
    private let secrets: any SecretStore
    private let original: @Sendable (String) async throws -> Original?
    private let partials: Partials
    private let receiveKeyboard: (@Sendable (String, Data) async -> Bool)?
    private let receive: @Sendable (Event) async -> Void
    private let profile: CryptoProfile
    private let isLowPower: @Sendable () -> Bool
    private let makeFinder: @Sendable (NearbyWay, NearbyLink) -> any NearbyFinder
    private let run = UInt64.random(in: .min ... .max)
    private let logger = Logger(subsystem: "com.yuzeguitar.Deck", category: "nearby")

    private var ways: Set<NearbyWay>
    private var finders: [NearbyWay: any NearbyFinder] = [:]
    private var revision = 0
    private enum Activity { case stopped, pairing, syncing }
    private var activity = Activity.stopped
    private var isRunning: Bool { activity != .stopped }
    private(set) var isResting = false
    private var drain: Task<Void, Never>?
    private var refreshes = 0
    private var vault = NearbyVault()
    /// The device that this one has joined with a code. For a while it also says which key of iCloud is the
    /// right one.
    private var host: (device: String, until: ContinuousClock.Instant)?
    private static let hostTime = Duration.seconds(600)
    private var cloudKey: VaultKey? { vault.current }
    private var pairedKey: VaultKey?
    private var identity: DeviceIdentity?
    /// Nil as long as the Keychain was not read.
    private var known: KnownDevices?
    /// Identities that were refused in this run of the app.
    private var refused: Set<IdentityFingerprint> = []
    private var cloudWorks = false
    private var cloudNetwork: CloudOriginals.Network?
    private var connections: [ObjectIdentifier: NearbyConnection] = [:]
    private var strangers = 0
    private var others: [String: Other] = [:]
    private var downloading: Set<Replica.Blob> = []
    /// How often a device was rung for an original without getting any more of it.
    private var fruitless: [Replica.Blob: Int] = [:]
    /// How often each device was told where to send.
    private var numbers: [String: UInt64] = [:]
    private var offer: PairingOffer?
    private var offerEnd: Task<Void, Never>?
    private var joining: Joining?
    /// The number of the guest whose join stored its key last.
    private var joined: Data?

    /// - Parameters:
    ///   - device: The id of this device among the documents.
    ///   - ways: What to use. Both show a question of the system when they are used for the first time,
    ///     and neither is used before `start` and before there is a key.
    ///   - secrets: For this link alone, and always the same one.
    ///   - original: Gives the data of a clip that is too large for its record, or nil when it is not here. A file is
    ///     read a slice at a time.
    ///   - partials: The folder in which downloads grow: see `blob(_:progress:)`. Nil for one in the temporary folder.
    ///   - wake: A known device rang, even if the same channel is still open.
    ///   - receiveKeyboard: Return true once the payload from this peer is durably stored. Without a handler, the event is delivered without a receipt.
    public init(
        replica: Replica, device: String, model: DeviceProfile.Model, ways: Set<NearbyWay>, secrets: any SecretStore,
        original: @escaping @Sendable (String) async throws -> Original? = { _ in nil }, partials: URL? = nil,
        wake: @escaping @Sendable () async -> Void = {},
        receiveKeyboard: (@Sendable (String, Data) async -> Bool)? = nil, receive: @escaping @Sendable (Event) async -> Void
    ) {
        self.init(
            replica: replica, device: device, model: model, ways: ways, secrets: secrets, original: original, partials: partials, profile: .standard,
            isLowPower: { ProcessInfo.processInfo.isLowPowerModeEnabled }, makeFinder: { way, link in
                switch way {
                case .network: NetworkFinder { [weak link] in await link?.serve($0, as: $1, met: $2) }
                case .bluetooth:
                    BluetoothFinder(CoreBluetoothRadio(), isHost: model == .mac, memory: .init(in: replica), wake: wake) { [weak link] in
                        await link?.serve($0, as: $1, met: $2)
                    } report: { [weak link] in await link?.report($0) }
                }
            }, receiveKeyboard: receiveKeyboard, receive: receive)
    }

    init(
        replica: Replica, device: String, model: DeviceProfile.Model, ways: Set<NearbyWay>, secrets: any SecretStore,
        original: @escaping @Sendable (String) async throws -> Original?, partials: URL? = nil, profile: CryptoProfile,
        isLowPower: @escaping @Sendable () -> Bool = { false },
        makeFinder: @escaping @Sendable (NearbyWay, NearbyLink) -> any NearbyFinder,
        receiveKeyboard: (@Sendable (String, Data) async -> Bool)? = nil, receive: @escaping @Sendable (Event) async -> Void
    ) {
        self.replica = replica
        self.device = device
        self.model = model
        self.ways = ways
        self.secrets = secrets
        self.original = original
        self.partials = Partials(folder: partials ?? Partials.standard)
        self.profile = profile
        self.isLowPower = isLowPower
        self.makeFinder = makeFinder
        self.receiveKeyboard = receiveKeyboard
        self.receive = receive
    }

    // MARK: Starting and stopping

    /// Starts a temporary link for codes alone. Existing devices can sync only after start().
    public func startForPairing() async throws {
        guard !isRunning else { return }
        try load()
        activity = .pairing
        if isResting { await setResting(false) }
        await replan()
    }

    /// Finds the other devices and stays connected to them. Call it when the app starts or comes to the
    /// front. It may be called again, also after `rest`.
    public func start() async throws {
        try load()
        activity = .syncing
        endDrain()
        if isResting { await setResting(false) }
        await replan()
    }

    /// Call it when an iPhone app goes to the background, and when the system starts it there for
    /// Bluetooth. Connections over the network end. Over Bluetooth the app stays reachable: it is woken
    /// when another device has something, takes it and goes back to sleep.
    ///
    /// Returns when everything that was under way is done, after a few seconds at most.
    public func rest() async throws {
        try load()
        activity = .syncing
        // The last connection to finish wakes us. Do not poll a quiet radio.
        if !connections.isEmpty, drain == nil {
            drain = Task { try? await Task.sleep(for: .seconds(5)) }
        }
        let deadline = drain
        await setResting(true)
        await replan()
        guard let deadline else { return }
        await withTaskCancellationHandler { await deadline.value } onCancel: { deadline.cancel() }
        guard drain == deadline else { return }
        drain = nil
        for (id, other) in others where isResting && refreshes == 0 {
            // The final read callback may arrive after iOS suspends the app.
            if let route = other.routes[.network] { await leave(route, id) }
        }
    }

    private func endDrain() {
        drain?.cancel()
        drain = nil
    }

    /// During a background wake, look for devices briefly on both ways. The peer still knows
    /// this app can be suspended. A concurrent start or stop always wins.
    public func refresh() async {
        guard isRunning, isResting, !keys.isEmpty, !Task.isCancelled else { return }
        refreshes += 1
        if refreshes == 1 { await replan() }
        for other in others.values { await other.best?.exchange.changed() }
        // A path that is still coming back can take longer than an idle channel. Give discovery
        // and the first exchange the same budget as a connection.
        let deadline = ContinuousClock.now + .seconds(8)
        try? await Task.sleep(for: Self.restingPatience)
        while isRunning, isResting, !Task.isCancelled, .now < deadline {
            if await finishedRefreshing() { break }
            try? await Task.sleep(for: .milliseconds(200))
        }
        refreshes -= 1
        if refreshes == 0, isResting { await replan() }
    }

    // Catch-up is about what came in. A connection made late in the wake can still be sending
    // or waiting to replay an offer. Allow the same quiet interval from its last activity.
    private func finishedRefreshing() async -> Bool {
        for connection in connections.values {
            guard await connection.isQuiet(for: Self.restingPatience) else { return false }
        }
        return !others.isEmpty && isCaughtUp
    }

    public func stop() async {
        activity = .stopped
        endDrain()
        withdrawOffer()
        fail(PairingError.notFound)
        await replan()
        for connection in connections.values { await connection.close() }
    }

    private func setResting(_ isResting: Bool) async {
        guard self.isResting != isResting else { return }
        self.isResting = isResting
        // Include connections still in their handshake, before they have a route.
        if isResting { for connection in connections.values { closeWhenQuiet(connection) } }
        for other in others.values {
            for route in other.routes.values {
                try? await route.connection.post(.hello(device: device, run: run, isResting: isResting))
            }
        }
    }

    private func closeWhenQuiet(_ connection: NearbyConnection) {
        Task {
            while isResting, connections[ObjectIdentifier(connection)] != nil {
                let end = await connection.lastActivity + Self.restingPatience
                guard isResting else { return }
                if end <= .now {
                    if refreshes == 0 { return await connection.close() }
                    try? await Task.sleep(for: .milliseconds(250))
                    continue
                }
                try? await Task.sleep(until: end)
            }
        }
    }

    /// The system can stop an app in the background before it has closed its connection. The connection then looks open
    /// for as long as the devices are in reach, and the next bell would only make the app close it.
    private func closeWhenAsleep(_ id: String, _ connection: NearbyConnection) {
        Task {
            while true {
                let end = await connection.lastActivity + Self.sleepingPatience
                guard let route = others[id]?.routes[connection.way], route.connection === connection, route.isResting else { return }
                if end <= .now {
                    others[id]?.routes[connection.way]?.fellAsleep = true
                    logger.notice("Nearby: let go of a device that fell asleep")
                    return await connection.close()
                }
                try? await Task.sleep(until: end)
            }
        }
    }

    /// Connections do not survive when a Mac sleeps. Call it after that.
    public func reconnect() async {
        for connection in connections.values { await connection.close() }
        for finder in finders.values { await finder.follow(FinderPlan()) }
        await replan()
    }

    // MARK: What to use

    public func setWays(_ ways: Set<NearbyWay>) async {
        guard ways != self.ways else { return }
        self.ways = ways
        for other in others.values {
            for (way, route) in other.routes where !ways.contains(way) { await route.connection.close() }
        }
        await replan()
    }

    /// The keys of the person's iCloud: see `CloudLink.share`.
    ///
    /// Returns whether it is stored who may have the key.
    @discardableResult func setVault(_ vault: NearbyVault) async -> Bool {
        let old = keys
        let previous = cloudKey?.id
        self.vault = vault
        var isStored = false
        if let grant = vault.grant, (try? load()) != nil, (try? known?.allow(grant.guests, grant.key)) != nil { isStored = true }
        let new = keys
        guard old != new || vault.isHandedOn || previous != cloudKey?.id else { return isStored }
        for key in old where !new.contains(key) { await closeRoutes(with: key.id) }
        // Those who may not have the new key are still connected with the old one.
        for (id, other) in others {
            for route in other.routes.values {
                if let key = vault.former.first(where: { $0.id == route.key }), !mayConnect(id, with: key) { await route.connection.close() }
            }
        }
        if previous != cloudKey?.id { await updateOtherWays() }
        if old != new { await replan() }
        for id in others.keys { await handOnKey(to: id) }
        return isStored
    }

    /// Brings the key of iCloud to a device that may have it, with the list of those who may, so that it gives
    /// the key to nobody else. One that has it already does nothing.
    private func handOnKey(to id: String) async {
        guard vault.isHandedOn, let key = vault.current, let known, known.mayHave(id, key.id) else { return }
        try? await others[id]?.best?.connection.post(.vaultKey(key, former: vault.former, known.guests(of: key.id)))
    }

    /// The sender has the key, and says who else may have it. That counts once and only if the key is the right
    /// one: the person may have removed a device here since.
    private func consider(_ offer: VaultOffer, _ guests: VaultGuests, from id: String) async {
        let key = offer.key.id
        guard await vault.take(offer), let known, known.guests(of: key).devices.isEmpty, let sender = known[id]?.identity else { return }
        var all = guests
        all.devices[id] = sender
        all.devices[device] = nil
        try? self.known?.allow(all, key)
    }

    /// Those of the devices that this one knows.
    func guests(among devices: Set<String>) -> VaultGuests {
        try? load()
        return known?.guests(among: devices) ?? VaultGuests()
    }

    /// Whether iCloud brings documents right now. Large ones are then left to it instead of Bluetooth.
    public func setCloudWorks(_ works: Bool) async {
        guard works != cloudWorks else { return }
        cloudWorks = works
        await updateOtherWays()
    }

    func setCloudNetwork(_ network: CloudOriginals.Network?) async {
        guard cloudNetwork != network else { return }
        cloudNetwork = network
        for id in others.keys {
            for way in NearbyWay.allCases { others[id]?.routes[way]?.receipts.removeAll() }
            await requestReceipts(from: id)
        }
        await updateOtherWays()
    }

    private var prefersDirect: Bool { cloudNetwork != nil && cloudNetwork != .standard }

    private func updateOtherWays() async {
        for other in others.values {
            for route in other.routes.values { await route.exchange.setHasOtherWay(cloudWorks && !prefersDirect && route.key == cloudKey?.id) }
        }
    }

    private var keys: [VaultKey] {
        guard activity != .pairing else { return [] }
        return ([pairedKey, vault.current].compactMap { $0 } + vault.former).reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }

    private enum SecretName { static let pairedKey = "paired-key", identity = "identity" }

    private func load() throws {
        guard known == nil else { return }
        pairedKey = try secrets.read(SecretName.pairedKey).flatMap(VaultKey.init)
        known = try KnownDevices(secrets, profile)
    }

    /// The schemes that this device may have to sign with.
    private var schemes: [any SignatureScheme] { schemes(profile.connections.all) }

    private func schemes(_ suites: [SuiteID]) -> [any SignatureScheme] {
        Dictionary(suites.compactMap { profile[$0] }.flatMap(\.signatures).map { ($0.id, $0) }) { first, _ in first }.values.sorted { $0.id < $1.id }
    }

    /// Made when it is needed for the first time. A key that a new suite needs is added, and signed by
    /// those that other devices know.
    private func ownIdentity() throws -> DeviceIdentity {
        if let identity { return identity }
        let stored = try secrets.read(SecretName.identity).map(DeviceIdentity.init)
        let current = try stored.map { try $0.succeeded(by: schemes, known: schemes(profile.known), keeping: true) } ?? DeviceIdentity(schemes)
        if stored?.card != current.card { try secrets.write(SecretName.identity, current.stored()) }
        identity = current
        return current
    }

    /// Gives this device new keys. Other devices follow, because the old ones sign them.
    public func renewIdentity() async throws {
        let new = try ownIdentity().succeeded(by: schemes, known: schemes(profile.known), keeping: false)
        try secrets.write(SecretName.identity, new.stored())
        identity = new
    }

    private func closeRoutes(with key: VaultKey.ID) async {
        guard !keys.contains(where: { $0.id == key }) else { return }
        for other in others.values {
            for route in other.routes.values where route.key == key { await route.connection.close() }
        }
    }

    /// Gives every finder what it needs to know. One that is not needed is not even made, so that the
    /// system does not ask for a permission.
    private func replan() async {
        revision += 1
        let mine = revision
        let macs = (try? await knownMacs()) ?? []
        guard mine == revision else { return }
        var plan = FinderPlan()
        if isRunning {
            let refreshing = isResting && refreshes > 0
            plan = FinderPlan(
                keys: keys, offered: refreshing ? nil : offer?.code.secret, scanned: refreshing ? nil : joining?.code.secret,
                isResting: isResting && !refreshing)
        }
        for way in NearbyWay.allCases {
            var plan = ways.contains(way) ? plan : FinderPlan()
            if plan.isEmpty, finders[way] == nil { continue }
            // A Mac saves the energy for a second connection. An iPhone needs it to be woken.
            plan.sought = macs.isEmpty && model != .mac ? nil : model == .mac ? macs.subtracting(others.keys) : macs
            let finder = finders[way] ?? makeFinder(way, self)
            finders[way] = finder
            await finder.follow(plan)
            // A stop or a return to the foreground can supersede a wake between the two finders.
            guard mine == revision else { return }
        }
        if !ways.contains(.bluetooth) { finders[.bluetooth] = nil }
    }

    /// The Macs to look for. On a Mac also the devices that it has met and that have not said yet what they are:
    /// two Macs that joined with a code have no profile of each other until they are connected. A device whose
    /// profile was deleted after the two last agreed on secrets, also one whose record is gone since, said it once and
    /// is not looked for. One that joins again with a code after the delete has not said it yet.
    private func knownMacs() async throws -> Set<String> {
        let documents = try await replica.documents(.device)
        let profiles = documents.compactMap { DeviceProfile(id: $0.0.id, $0.1) }
        let macs = profiles.filter { $0.model == .mac && $0.id != device && $0.seen.timeIntervalSinceNow > -Self.memory }.map(\.id)
        guard model == .mac, let known else { return Set(macs) }
        let alive = Set(documents.filter(\.1.isAlive).map(\.0.id))
        // In whole milliseconds, as in stamps: a delete in the millisecond of the agreement may have come after it.
        let deleted = Dictionary(
            (documents.filter { !$0.1.isAlive } + (try await replica.graves(.device))).map { ($0.0.id, Double($0.1.newest.milliseconds)) },
            uniquingKeysWith: max)
        let met = known.entries.filter { id, entry in
            let isDescribed = alive.contains(id) || deleted[id].map { $0 >= (entry.agreed.timeIntervalSince1970 * 1000).rounded(.down) } == true
            return !isDescribed && id != device && entry.agreed.timeIntervalSinceNow > -Self.memory
        }
        return Set(macs + met.keys)
    }

    func report(_ state: BluetoothState) async { await receive(.bluetooth(state)) }

    // MARK: Connections

    /// - Parameter role: Nil when the other device called.
    func serve(_ channel: any ByteChannel, as role: NearbyConnection.Role?, met: @Sendable (String) async -> Void = { _ in }) async -> String? {
        guard isRunning, role != nil || strangers < Self.strangerLimit else {
            channel.close()
            return nil
        }
        let connection = NearbyConnection(channel, profile: profile, isCaller: role != nil)
        connections[ObjectIdentifier(connection)] = connection
        if role == nil { strangers += 1 }
        var isStranger = role == nil
        defer {
            connections[ObjectIdentifier(connection)] = nil
            if connections.isEmpty { endDrain() }
        }
        func trust() {
            if isStranger { strangers -= 1 }
            isStranger = false
        }
        defer { trust() }
        if isResting { closeWhenQuiet(connection) }
        // Under a code the two run the whole agreement. A host that resumes takes 1 KB in the first frame, and
        // the guest says who it is in more.
        let isForCode = if case .caller(let key) = role { key == joining?.code.secret } else { false }
        do {
            let opened = try await connection.open(as: role ?? .host(keys + (offer.map { [$0.code.secret] } ?? []))) { [weak self] in
                isForCode ? [] : await self?.known?.secrets ?? []
            }
            if let offer, opened.key == offer.code.secret { return try await host(connection, opened, trust: trust) }
            if let joining, opened.key == joining.code.secret { return try await visit(connection, opened) }
            guard keys.contains(opened.key) else { throw ChannelError.closed }
            let (other, base) = try await recognize(connection, opened, isCaller: role != nil)
            try await connection.post(.hello(device: device, run: run, isResting: isResting))
            guard case .hello(other, let run, let isResting) = try await connection.next() else { throw ChannelError.closed }
            trust()
            // The frame has opened, so the other device has the secret.
            if let used = opened.resumed, let mark = try known?.advance(other, after: used.secret, key: opened.key.id) {
                try await connection.post(.holds(mark))
            }
            await met(other)
            let exchange = Exchange(replica, with: other, over: connection, original: original)
            await stay(other, run, Route(
                connection: connection, exchange: exchange, key: opened.key.id, suite: opened.suite, transcript: opened.session.transcript,
                isResting: isResting, base: base))
            return other
        } catch {
            await connection.close()
            return nil
        }
    }

    /// Who is at the other end, and the secret that both have for the next connection.
    private func recognize(_ connection: NearbyConnection, _ opened: NearbyHandshake.Opened, isCaller: Bool) async throws -> (String, ChainSecret) {
        if let used = opened.resumed {
            guard mayConnect(used.device, with: opened.key) else { throw HandshakeError.rejected }
            return (used.device, used.secret.next(opened.suite))
        }
        let deadline = close(connection, after: Self.introductionPatience)
        defer { deadline.cancel() }
        let other = try await introduce(connection, opened, isCaller: isCaller, purpose: .sync)
        guard mayConnect(other.device, with: opened.key) else { throw HandshakeError.rejected }
        let generation: Int
        if isCaller {
            guard case .met(let number) = try await nextOfIntroduction(connection) else { throw ChannelError.closed }
            generation = number
        } else {
            generation = other.generation
        }
        let secret = ChainSecret(root: opened.root, transcript: opened.session.transcript, suite: opened.suite, generation: generation)
        try known?.meet(other.device, other.identity, secret, key: opened.key.id, at: Date())
        if !isCaller { try await connection.post(.met(generation: generation)) }
        return (other.device, secret)
    }

    /// A key of iCloud that was replaced is enough only for a device that was known before, and that may have
    /// the new one. Somebody else may have the old key by now.
    private func mayConnect(_ id: String, with key: VaultKey) -> Bool {
        guard vault.former.contains(key), key != pairedKey else { return true }
        guard let current = vault.current else { return false }
        return known?.mayHave(id, current.id) == true
    }

    /// Uses a connection until it ends.
    private func stay(_ other: String, _ run: UInt64, _ route: Route) async {
        let (connection, exchange) = (route.connection, route.exchange)
        guard await enter(route, other, run) else { return await connection.close() }
        if route.isResting { closeWhenAsleep(other, connection) }
        await exchange.setHasOtherWay(cloudWorks && !prefersDirect && route.key == cloudKey?.id)
        await requestReceipts(from: other)
        await connection.setSource { await exchange.next() }
        await choose(other)
        await handOnKey(to: other)
        if offer?.device == other { await finishOffer(other) }
        await announce()
        let refreshing = Task { await keepFresh(other, connection) }
        defer { refreshing.cancel() }
        do {
            while true { try await handle(connection.next(), from: other, exchange, connection) }
        } catch {
            await leave(route, other)
        }
    }

    /// The way, key or guest list can change between recognition and registration.
    private func enter(_ route: Route, _ id: String, _ run: UInt64) async -> Bool {
        let way = route.connection.way
        guard isRunning, ways.contains(way), way != .network || !isResting || drain != nil || refreshes > 0,
            let key = keys.first(where: { $0.id == route.key }), mayConnect(id, with: key)
        else { return false }
        var old: [Route] = []
        if let other = others[id], other.run != run {
            // The app over there has started again. Its old connections only look as if they were open.
            old = Array(other.routes.values)
            others[id] = nil
        }
        var other = others[id] ?? Other(run: run)
        // Only one side calls, so it has given up the one before.
        if let before = other.routes[way] {
            old.append(before)
            other.live = LiveCopies()
        }
        other.routes[way] = route
        if other.asked == way {
            other.asked = nil
            other.isComplete = false
        }
        if other.outlet == way { other.outlet = nil }
        others[id] = other
        for route in old { await route.connection.close() }
        return true
    }

    private func leave(_ route: Route, _ id: String) async {
        let connection = route.connection
        await connection.close()
        await route.exchange.end()
        let way = connection.way
        guard var other = others[id], let route = other.routes[way], route.connection === connection else { return }
        other.live = LiveCopies()
        other.routes[way] = nil
        if other.asked == way { other.asked = nil }
        if other.outlet == way { other.outlet = nil }
        others[id] = other.routes.isEmpty ? nil : other
        await finders[way]?.closed(id, hasFinished: !route.fellAsleep)
        await requestReceipts(from: id)
        await choose(id)
        await announce()
    }

    /// Asks to be told over the best way there is.
    private func choose(_ id: String) async {
        guard let best = others[id]?.routes.keys.max(), others[id]?.asked != best else { return }
        others[id]?.asked = best
        others[id]?.isComplete = false
        let number = (numbers[id] ?? 0) + 1
        numbers[id] = number
        let place = try? await replica.seen(id)
        guard numbers[id] == number, let route = others[id]?.routes[best] else { return }
        try? await route.connection.post(.seen(number: number, place: place))
    }

    /// The other device says over which way it wants to be told, and from where on.
    private func tell(_ id: String, over connection: NearbyConnection, _ number: UInt64, after place: Replica.Place?) async throws {
        let way = connection.way
        guard let other = others[id], let route = other.routes[way], route.connection === connection, number > other.lastNumber else { return }
        others[id]?.lastNumber = number
        others[id]?.outlet = way
        // A device that has everything already may leave without another word.
        let before = ContinuousClock.now
        if let place, try await place == replica.place(upTo: replica.lastSequence()) { await finders[.bluetooth]?.caughtUp(id, before: before) }
        for (other, route) in other.routes where other != way { await route.exchange.halt() }
        try await route.exchange.begin(after: place)
        // It was told over a better way before. That one has ended over there.
        if let before = other.outlet, before > way { await other.routes[before]?.connection.close() }
    }

    private func handle(_ message: NearbyMessage, from id: String, _ exchange: Exchange, _ connection: NearbyConnection) async throws {
        func isCurrent() -> Bool {
            others[id]?.asked == connection.way && others[id]?.routes[connection.way]?.connection === connection
        }
        func accept(_ documents: [(DocumentKey, Document)], _ place: Replica.Place?) async throws {
            if isCurrent() { others[id]?.isComplete = false }
            let reporting = others[id]?.routes[connection.way]?.reportsReceipts == true
            let result = try await exchange.receive(documents, place: place, reporting: reporting)
            if let accepted = result.accepted, isCurrent() {
                others[id]?.isComplete = accepted.upTo == accepted.last
                if isResting, accepted.upTo == accepted.last, ways.contains(.bluetooth) {
                    try? await connection.post(.caughtUp(accepted), slot: "caughtUp")
                }
            }
            if !result.stored.isEmpty { try? await connection.post(.stored(result.stored)) }
            // What is new here may be new for a third device. The one that sent it only hears how far it is.
            if result.changed { await push([], from: id) }
        }
        switch message {
        case .hello(_, _, let isResting):
            guard let route = others[id]?.routes[connection.way], route.connection === connection else { return }
            others[id]?.routes[connection.way]?.isResting = isResting
            guard isResting, !route.isResting else { return }
            closeWhenAsleep(id, connection)
            await exchange.askForConfirmation()
        case .seen(let number, let place): try await tell(id, over: connection, number, after: place)
        case .offer(let number, let digests):
            if isCurrent() { others[id]?.isComplete = false }
            try await connection.post(.want(number: number, exchange.missing(digests)))
        case .want(let number, let bits): await exchange.want(number, bits)
        case .documents(let documents, let place): try await accept(documents, place)
        case .requestReceipts(let wanted):
            guard others[id]?.routes[connection.way]?.connection === connection else { return }
            others[id]?.routes[connection.way]?.reportsReceipts = wanted
            if !wanted { others[id]?.routes[connection.way]?.downloaded.removeAll() }
        case .stored(let versions, let place):
            if let place { try await accept([], place) }
            guard let route = others[id]?.routes[connection.way], route.connection === connection, route.asksForReceipts else { return }
            if connection.way == .network {
                others[id]?.live.received(versions)
                scheduleBackup(for: id)
            }
            if cloudNetwork?.isMetered == true {
                var receipts = route.receipts
                if receipts.count + versions.count > 2 * LiveCopies.limit { receipts.removeAll(keepingCapacity: true) }
                for version in versions where receipts[version] == nil { receipts[version] = .now }
                others[id]?.routes[connection.way]?.receipts = receipts
            }
        case .caughtUp(let place):
            let before = ContinuousClock.now
            guard try await replica.place(upTo: place.upTo) == place,
                others[id]?.routes[connection.way]?.connection === connection
            else { return }
            await finders[.bluetooth]?.caughtUp(id, before: before)
        case .relay(let number, let message):
            await receive(.relay(message.received(at: Date())))
            try await connection.post(.received(number: number))
        case .keyboard(let number, let payload):
            guard let receiveKeyboard else {
                await receive(.keyboard(from: id, payload))
                return
            }
            if model != .mac, await receiveKeyboard(id, payload) {
                try await connection.post(.received(number: number))
            }
        case .received(let number): await connection.wasReceived(number)
        case .askForBlob(let number, let blob, let range): await exchange.give(blob, number: number, range: range)
        case .blob(let number, let part): await exchange.receive(part, of: number)
        case .dropBlob(let number): await exchange.drop(number)
        case .holds(let mark): try known?.confirm(id, mark)
        case .vaultKey(let key, let former, let guests):
            let offer = VaultOffer(
                key: key, former: former, under: others[id]?.routes[connection.way]?.key, isFromCode: host.map { $0.device == id && $0.until > .now } ?? false)
            // iCloud is asked about it. The connection goes on meanwhile.
            Task { await consider(offer, guests, from: id) }
        case .refresh(let publicKeys): try await refresh(id, connection, with: publicKeys)
        case .refreshed(let ciphertexts): try await refreshed(id, connection, with: ciphertexts)
        case .askForSuccession(let fingerprint): try await connection.post(.succession(successions(from: fingerprint)))
        case .identity, .succession, .met, .join, .key, .refusal, .thanks: break
        }
    }

    // MARK: Who the other device is

    private enum Purpose {
        case sync
        /// This device shows a code and waits for a guest.
        case host
        /// This device has scanned a code.
        case guest(PairingCode)
    }

    private struct Introduction {
        let device: String
        let identity: IdentityFingerprint
        let generation: Int
    }

    /// Both sign this connection with all keys of their identity. The host begins, so that a guest who looks
    /// for the device that shows a code says nothing to anybody else.
    private func introduce(_ connection: NearbyConnection, _ opened: NearbyHandshake.Opened, isCaller: Bool, purpose: Purpose) async throws -> Introduction {
        let mine = try ownIdentity()
        func show(_ generation: Int) async throws {
            let signatures = try await Self.sign(mine, Self.statement(opened, device, mine.card), isCaller ? .caller : .host, opened.suite)
            try await connection.post(.identity(device: device, mine.card, signatures: signatures, generation: generation))
        }
        if !isCaller { try await show(0) }
        guard case .identity(let other, let card, let signatures, let theirs) = try await nextOfIntroduction(connection), other != device,
            await Self.hasSigned(card, Self.statement(opened, other, card), signatures, isCaller ? .host : .caller, opened.suite)
        else { throw HandshakeError.rejected }
        let identity = IdentityFingerprint(of: card, with: opened.suite.derivation)
        switch purpose {
        case .sync: try await checkPin(other, card, identity: identity, connection)
        case .host: break
        case .guest(let code): guard code.isFromHost(card) else { throw HandshakeError.rejected }
        }
        let generation = max(theirs, known?.nextGeneration(with: other) ?? 1)
        if isCaller { try await show(generation) }
        return Introduction(device: other, identity: identity, generation: generation)
    }

    /// The other device may ask how this one came to its keys.
    private func nextOfIntroduction(_ connection: NearbyConnection) async throws -> NearbyMessage {
        while true {
            let message = try await connection.next()
            guard case .askForSuccession(let fingerprint) = message else { return message }
            try await connection.post(.succession(successions(from: fingerprint)))
        }
    }

    private func successions(from fingerprint: IdentityFingerprint) throws -> [IdentitySuccession] {
        try ownIdentity().successions(from: fingerprint, profile.known.compactMap { profile[$0]?.derivation }) ?? []
    }

    /// A device that was met before has the same keys, or new ones that the old ones have signed.
    private func checkPin(_ other: String, _ card: IdentityCard, identity: IdentityFingerprint, _ connection: NearbyConnection) async throws {
        guard let pin = known?[other]?.identity else { return }
        guard let derivation = profile.known.lazy.compactMap({ self.profile[$0]?.derivation }).first(where: { $0.id == pin.derivation }) else {
            // Fail closed when the pinned hash algorithm is unavailable; require explicit `forget` to re-trust.
            if refused.insert(identity).inserted { await receive(.identityChanged(other)) }
            throw HandshakeError.rejected
        }
        guard IdentityFingerprint(of: card, with: derivation) != pin else { return }
        try await connection.post(.askForSuccession(pin))
        if case .succession(let successions) = try await nextOfIntroduction(connection), let first = successions.first, let last = successions.last,
            IdentityFingerprint(of: first.old, with: derivation) == pin, last.new == card,
            zip(successions, successions.dropFirst()).allSatisfy({ $0.new == $1.old }), await Self.areValid(successions, schemes(profile.known))
        { return }
        if refused.insert(IdentityFingerprint(of: card, with: derivation)).inserted { await receive(.identityChanged(other)) }
        throw HandshakeError.rejected
    }

    static func statement(_ opened: NearbyHandshake.Opened, _ device: String, _ card: IdentityCard) -> Data {
        var writer = ByteWriter()
        writer.bytes(opened.session.transcript)
        writer.string(device)
        writer.bytes(card.encoded)
        return opened.suite.derivation.hash(writer.data)
    }

    // Signing takes a while. Other work of the link goes on.

    @concurrent private static func sign(_ identity: DeviceIdentity, _ statement: Data, _ purpose: IdentityPurpose, _ suite: Suite) async throws -> [Data] {
        try identity.sign(statement, for: purpose, suite.signatures)
    }

    @concurrent private static func hasSigned(
        _ card: IdentityCard, _ statement: Data, _ signatures: [Data], _ purpose: IdentityPurpose, _ suite: Suite
    ) async -> Bool {
        card.hasSigned(statement, with: signatures, for: purpose, suite.signatures)
    }

    @concurrent private static func areValid(_ successions: [IdentitySuccession], _ schemes: [any SignatureScheme]) async -> Bool {
        successions.allSatisfy { $0.isValid(schemes) }
    }

    /// Forgets who the device is and how to connect to it quickly. It can be met anew, also with other keys,
    /// as long as it has a shared secret.
    public func forget(_ device: String) async throws {
        try load()
        try known?.forget(device)
        refused = []
        for route in others[device]?.routes.values.map({ $0 }) ?? [] { await route.connection.close() }
    }

    // MARK: Fresh secrets

    /// The caller begins once a day, so that a device that was open to somebody for a while is closed to
    /// them again. It takes some 45 KB, so Bluetooth does it only when nothing else happens.
    private func keepFresh(_ id: String, _ connection: NearbyConnection) async {
        while !Task.isCancelled, let agreed = known?[id]?.agreed, let route = others[id]?.routes[connection.way], route.connection === connection {
            let age = -agreed.timeIntervalSinceNow
            // The clock may have been ahead at the last agreement. Then its age says nothing.
            guard age > Self.freshness || age < -60 else {
                try? await Task.sleep(for: .seconds(min(Self.freshness - age + 1, 3600)), tolerance: .seconds(60))
                continue
            }
            let isBest = others[id]?.routes.keys.max() == connection.way
            let isQuiet = await connection.isQuiet()
            let isFree = connection.way == .network || (!isResting && isQuiet)
            if isBest, isFree, connection.isCaller, let keys = try? await Self.makeKeys(route.suite) {
                others[id]?.routes[connection.way]?.freshKeys = keys
                try? await connection.post(.refresh(keys.reduce(Data()) { $0 + $1.publicKey }))
            }
            try? await Task.sleep(for: .seconds(isFree ? 3600 : 60), tolerance: .seconds(10))
        }
    }

    @concurrent private static func makeKeys(_ suite: Suite) async throws -> [AgreementKey] { try suite.agreements.map { try $0.makeKey() } }

    @concurrent private static func encapsulate(_ suite: Suite, _ publicKeys: Data) async throws -> (ciphertexts: Data, secrets: [SymmetricKey]) {
        guard publicKeys.count == suite.publicKeyLength else { throw HandshakeError.malformed }
        let results = try zip(suite.agreements, publicKeys.split(into: suite.agreements.map(\.publicKeyLength))).map { try $0.encapsulate(to: $1) }
        return (results.reduce(Data()) { $0 + $1.ciphertext }, results.map(\.shared))
    }

    @concurrent private static func open(_ suite: Suite, _ ciphertexts: Data, _ keys: [AgreementKey]) async throws -> [SymmetricKey] {
        guard ciphertexts.count == suite.ciphertextLength, keys.count == suite.agreements.count else { throw HandshakeError.malformed }
        return try zip(keys, ciphertexts.split(into: suite.agreements.map(\.ciphertextLength))).map { try $0.open($1) }
    }

    private func mixed(_ route: Route, _ secrets: [SymmetricKey], _ said: Data) -> ChainSecret {
        route.base.mixed(with: secrets, transcript: route.suite.derivation.hash(route.transcript + said), route.suite)
    }

    private func refresh(_ id: String, _ connection: NearbyConnection, with publicKeys: Data) async throws {
        guard let route = others[id]?.routes[connection.way], known?[id]?.secrets.contains(route.base) == true else { return }
        let (ciphertexts, secrets) = try await Self.encapsulate(route.suite, publicKeys)
        let secret = mixed(route, secrets, publicKeys + ciphertexts)
        guard others[id]?.routes[connection.way]?.connection === connection, try known?.mix(id, secret, isConfirmed: false, at: Date()) != nil else { return }
        others[id]?.routes[connection.way]?.base = secret
        try await connection.post(.refreshed(ciphertexts))
    }

    private func refreshed(_ id: String, _ connection: NearbyConnection, with ciphertexts: Data) async throws {
        guard let route = others[id]?.routes[connection.way], !route.freshKeys.isEmpty else { return }
        others[id]?.routes[connection.way]?.freshKeys = []
        let secrets = try await Self.open(route.suite, ciphertexts, route.freshKeys)
        let secret = mixed(route, secrets, route.freshKeys.reduce(Data()) { $0 + $1.publicKey } + ciphertexts)
        // Another connection may have gone further meanwhile. Then this one is of no use any more.
        guard others[id]?.routes[connection.way]?.connection === connection, let mark = try known?.mix(id, secret, isConfirmed: true, at: Date()) else {
            throw HandshakeError.overtaken
        }
        others[id]?.routes[connection.way]?.base = secret
        try await connection.post(.holds(mark))
    }

    // MARK: What the app hears

    private var isAnnouncing = false
    private var announced: [String: NearbyWay] = [:]

    /// Tells the app who is connected. The last event is the newest state.
    private func announce() async {
        guard !isAnnouncing else { return }
        isAnnouncing = true
        defer { isAnnouncing = false }
        while true {
            let peers = peers
            guard peers != announced else { return }
            announced = peers
            logger.info("Nearby: \(peers.count) connected, \(peers.values.count { $0 == .bluetooth }) of them over Bluetooth")
            await receive(.peers(peers))
            await replan()
        }
    }

    /// Ids of the devices that are connected now, and how.
    public var peers: [String: NearbyWay] { others.compactMapValues { $0.routes.keys.max() } }

    /// Connected peers that are not known Macs, and the best route to each.
    public var keyboardPeers: [String: NearbyWay] {
        get async {
            let macs = await knownMacPeerIDs()
            return peers.filter { !macs.contains($0.key) }
        }
    }

    public func isConnected(to device: String) -> Bool { others[device] != nil }

    /// Whether this device has everything that the connected ones had a moment ago. A device that was just
    /// connected does not count as long as it has not said anything.
    public var isCaughtUp: Bool { others.values.allSatisfy(\.isComplete) }

    /// Whether the device shares the key that `forgetPairing` replaces, and so would have to join again.
    public func isPaired(with device: String) -> Bool { pairedKey != nil && known?[device]?.key == pairedKey?.id }

    func ways(to device: String) -> Set<NearbyWay> { Set(others[device]?.routes.keys.map { $0 } ?? []) }

    // MARK: Documents and data

    /// Sends what is new in the replica. Call it after every change there, whoever made it: a third
    /// device may have nobody else to hear it from.
    public func push(_ changes: [Replica.Change] = []) async { await push(changes, from: nil) }

    private func push(_ changes: [Replica.Change], from sender: String?) async {
        for (id, other) in others {
            if !changes.isEmpty, other.outlet == .network, other.routes[.bluetooth] != nil {
                others[id]?.live.watch(changes)
                scheduleBackup(for: id)
            }
            await other.best?.exchange.changed()
        }
        await ring(forChanges: true, except: sender)
    }

    private func requestReceipts(from id: String) async {
        guard let other = others[id] else { return }
        for (way, route) in other.routes {
            let wanted = cloudNetwork?.isMetered == true || (way == .network && other.routes[.bluetooth] != nil)
            guard wanted != route.asksForReceipts, others[id]?.routes[way]?.connection === route.connection else { continue }
            others[id]?.routes[way]?.asksForReceipts = wanted
            try? await route.connection.post(.requestReceipts(wanted), slot: "receipts")
        }
    }

    func uploadDelay(now: ContinuousClock.Instant = .now) async -> UploadDelay? {
        guard isRunning, !isResting, cloudNetwork?.isMetered == true, isCaughtUp, !others.isEmpty else { return nil }
        let receipts = others.mapValues { $0.best?.receipts ?? [:] }
        return try? await UploadDelay.forCopies(on: replica, local: device, receipts: receipts, now: now)
    }

    /// Called only after the app has installed a downloaded original.
    public func originalStored(_ id: String) async {
        fruitless = fruitless.filter { $0.key.id != id }
        let key = DocumentKey(.clip, id)
        for (peer, other) in others {
            for (way, route) in other.routes where route.downloaded[id] != nil {
                guard let blob = others[peer]?.routes[way]?.downloaded.removeValue(forKey: id),
                    let document = try? await replica.document(key), Replica.Blob(of: key, document) == blob,
                    others[peer]?.routes[way]?.connection === route.connection
                else { continue }
                try? await route.connection.post(.stored([Replica.digest(key, document)]))
            }
        }
    }

    private func scheduleBackup(for id: String) {
        guard let other = others[id] else { return }
        let next = other.live.next
        guard other.live.timer?.due != next else { return }
        if other.live.timer == nil {
            others[id]?.live.timer = DeliveryTimer { [weak self] in await self?.sendBackup(to: id) }
        }
        others[id]?.live.timer?.schedule(next)
    }

    /// A stalled socket can look viable for seconds. Repeat only the small copies still
    /// current, once, over the authenticated Bluetooth connection to the same device.
    private func sendBackup(to id: String) async {
        guard let other = others[id], let backup = other.routes[.bluetooth] else { return }
        other.live.timer?.schedule(nil)
        let due = others[id]?.live.takeDue() ?? []
        scheduleBackup(for: id)
        var copies: [(DocumentKey, Document)] = []
        for (key, version) in due {
            if let document = try? await replica.document(key), Replica.digest(key, document) == version {
                copies.append((key, document))
            }
        }
        guard !copies.isEmpty, others[id]?.outlet == .network, others[id]?.routes[.bluetooth]?.connection === backup.connection else { return }
        try? await backup.connection.post(.documents(copies, place: nil))
    }

    /// Wakes the devices that are asleep although nothing is new here. One of them may have something: the app
    /// on an iPhone sends nothing while it does not run. Call it when the person is about to look at the clips.
    public func wakeOthers() async {
        if isRunning { await ring(forChanges: false) }
    }

    /// Wakes devices that are asleep. The system may have stopped an app since it said to be in front, so that does not
    /// count.
    private func ring(forChanges: Bool, except sender: String? = nil) async {
        await finders[.bluetooth]?.ring(forChanges: forChanges, except: sender)
    }

    /// The whole data of a clip from a device that is connected, in a file of the folder `partials`, or nil when none
    /// of them has it. The caller moves the file away. Ask it before iCloud.
    ///
    /// Downloads resume across authenticated sources when a whole-content digest is available.
    /// Without it only the same device can continue, including over a different transport.
    ///
    /// The device that copied it may sleep, or fall asleep in the middle. It is woken, and `Event.peers` tells when to
    /// ask again: after an attempt that may use iCloud, whose times the caller chooses, and after one that has
    /// brought a part of it. Not when the data is too large for Bluetooth, and not after some rings that brought nothing.
    ///
    /// - Parameter progress: How much of it is here, from 0 to 1.
    /// - Parameter fromCloud: Fallback for originals. On ordinary networks try it before
    ///   Bluetooth above two MiB while both apps are awake.
    public func blob(
        _ id: String, progress: @escaping @Sendable (Double) -> Void = { _ in },
        fromCloud: (@Sendable () async throws -> URL?)? = nil
    ) async throws -> URL? {
        guard let blob = try await replica.blob(of: id), let layout = try await replica.layout(of: blob), layout.size > 0 else { return nil }
        guard downloading.insert(blob).inserted else { return nil }
        defer { downloading.remove(blob) }
        let size = layout.size
        if !others.isEmpty { await partials.sweep(replica) }
        // Try resting peers before awake peers on the same transport so a sleeping peer is asked before
        // an iCloud fetch lets its idle Bluetooth connection close (OriginalPaths.tla).
        var routes: [(peer: String, way: NearbyWay, resting: Bool, cost: Double)] = []
        for (peer, other) in others {
            for (way, route) in other.routes where size <= Exchange.Limits.of(way).blob {
                let cost = await route.exchange.quality.cost(bytes: size)
                routes.append((peer, way, route.isResting, cost))
            }
        }
        routes.sort { a, b in
            if a.cost.isFinite != b.cost.isFinite { return a.cost.isFinite }
            if a.way != b.way { return a.way > b.way }
            if a.resting != b.resting { return a.resting }
            return a.cost == b.cost ? a.peer < b.peer : a.cost < b.cost
        }
        let fast = routes.filter { $0.way == .network && !$0.resting && $0.cost.isFinite }
        if size >= OriginalTransfer.minimum, let digest = layout.digest, !isResting, !isLowPower(),
            fast.count >= 2, fast[1].cost <= fast[0].cost * 3,
            let a = others[fast[0].peer]?.routes[.network], let b = others[fast[1].peer]?.routes[.network],
            let file = try? partials.file(for: blob, .ranges, digest: digest)
        {
            defer { partials.keepPrefix(file, of: blob, layout: layout) }
            let transfer = OriginalTransfer(blob: blob, size: size, digest: digest, file: file, progress: progress)
            let share = fast[1].cost / (fast[0].cost + fast[1].cost)
            if (try? await transfer.receive(from: a.exchange, and: b.exchange, firstShare: share)) == true {
                guard try await replica.blob(of: id) == blob else { return nil }
                partials.complete(file, of: blob)
                remember(blob, from: fast[0].peer, over: a)
                remember(blob, from: fast[1].peer, over: b)
                return file
            }
        }
        var cloud = fromCloud
        var hasGained = false
        for (index, candidate) in routes.enumerated() {
            let (other, way, _, _) = candidate
            try Task.checkCancellation()
            // A resting phone can close an idle connection before iCloud answers (OriginalPaths.tla).
            if way == .bluetooth, size > 2 * 1024 * 1024, let fetch = cloud, !prefersDirect, !isResting, others[other]?.routes[way]?.isResting == false {
                cloud = nil
                if let file = try? await fetch() { return file }
                try Task.checkCancellation()
            }
            guard try await replica.blob(of: id) == blob else { return nil }
            // The same device may have reconnected while another source was busy.
            guard let route = others[other]?.routes[way] else { continue }
            let file: URL
            do { file = try partials.file(for: blob, .near(other), digest: layout.digest) } catch {
                if let cloud { return try await cloud() }
                throw error
            }
            defer { partials.keepPrefix(file, of: blob, layout: layout) }
            let before = (try? Original.file(file).size()) ?? 0
            // A silent network need not hold up an authenticated alternative. The last
            // path keeps its full allowance for slow disks and weak links.
            let backup = way == .network && routes.dropFirst(index + 1).contains { others[$0.peer]?.routes[$0.way] != nil }
            let patience = backup ? max(.seconds(1), (others[other]?.live.patience(bytes: 4096) ?? .milliseconds(650)) * 2) : nil
            if await route.exchange.ask(
                for: blob, size: size, digest: layout.digest, into: file, patience: patience, progress: { progress(Double($0) / Double(size)) }
            ) {
                guard try await replica.blob(of: id) == blob else { return nil }
                partials.complete(file, of: blob)
                if layout.digest != nil { remember(blob, from: other, over: route) }
                return file
            }
            if let after = try? Original.file(file).size(), after > before { hasGained = true }
            try Task.checkCancellation()
        }
        var failure: (any Error)?
        do {
            if let file = try await cloud?() { return file }
        } catch { failure = error }
        try Task.checkCancellation()
        if hasGained { fruitless[blob] = nil }
        if fromCloud != nil || hasGained, size <= Exchange.Limits.of(.bluetooth).blob, fruitless[blob, default: 0] < Self.fruitlessLimit,
            let clip = try await replica.document(DocumentKey(.clip, id)).flatMap({ Clip(id: id, $0) }),
            await finders[.bluetooth]?.ring(clip.content.device) == true
        {
            fruitless[blob, default: 0] += 1
        }
        if let failure { throw failure }
        return nil
    }

    private func remember(_ blob: Replica.Blob, from peer: String, over route: Route) {
        let way = route.connection.way
        guard let current = others[peer]?.routes[way], current.connection === route.connection, current.reportsReceipts else { return }
        if current.downloaded.count >= LiveCopies.limit { others[peer]?.routes[way]?.downloaded.removeAll() }
        others[peer]?.routes[way]?.downloaded[blob.id] = blob
    }

    // MARK: Messages

    /// Returns when the other device has the message, or one of them when it is for all. Throws when none
    /// has it, so that the caller can rely on iCloud or try again. For a message to one device all devices that are
    /// asleep are woken, since none of them says which it is. They stay for a few seconds: try again as soon as the
    /// one is connected.
    public func send(_ message: RelayMessage) async throws {
        let targets = message.to.isEmpty ? Array(others.keys) : [message.to]
        let arrived = await withTaskGroup(of: Bool.self) { group in
            for id in targets { group.addTask { await self.deliver(message, to: id) } }
            var arrived = false
            for await isThere in group { arrived = arrived || isThere }
            return arrived
        }
        guard !arrived else { return }
        if !message.to.isEmpty { await ring(forChanges: false) }
        throw ChannelError.closed
    }

    /// Sends a keyboard payload to connected nearby devices, preferring the network and
    /// falling back to Bluetooth if the network fails or stalls.
    ///
    /// - Parameters:
    ///   - payload: Encoded personalization envelope (`<= keyboardPayloadLimit`).
    ///   - device: When given, sends only to that device (skipped if it is a known Mac); otherwise sends to every connected non-Mac peer.
    ///   - slot: Coalescing slot in the outbox so rapid updates replace queued older payloads.
    /// - Returns: Whether at least one peer acknowledged receipt.
    @discardableResult
    public func sendKeyboard(_ payload: Data, to device: String? = nil, slot: String = "keyboard") async -> Bool {
        guard payload.count <= NearbyMessage.keyboardLimit else { return false }
        let macs = await knownMacPeerIDs()
        let targets: [String]
        if let device {
            if macs.contains(device) { return false }
            targets = others[device] == nil ? [] : [device]
        } else {
            targets = others.keys.filter { !macs.contains($0) }
        }
        let coalescingSlot = slot == "keyboard" ? "keyboard" : "keyboard:" + slot
        let arrived = await withTaskGroup(of: Bool.self) { group in
            for id in targets { group.addTask { await self.deliverKeyboard(payload, to: id, slot: coalescingSlot) } }
            var arrived = false
            for await isThere in group { arrived = arrived || isThere }
            return arrived
        }
        if !arrived, !Task.isCancelled, device != nil { await ring(forChanges: false) }
        return arrived
    }

    private func knownMacPeerIDs() async -> Set<String> {
        guard let documents = try? await replica.documents(.device) else { return [] }
        return Set(documents.compactMap { DeviceProfile(id: $0.0.id, $0.1) }.filter { $0.model == .mac }.map(\.id))
    }

    private func deliverKeyboard(_ payload: Data, to id: String, slot: String) async -> Bool {
        var tried: [NearbyConnection] = []
        while !Task.isCancelled, let other = others[id] {
            let ordered = other.routes.sorted { $0.key > $1.key }.map(\.value)
            guard let route = ordered.first(where: { route in !tried.contains { $0 === route.connection } }) else {
                break
            }
            tried.append(route.connection)
            let hasBackup = ordered.contains { candidate in !tried.contains { $0 === candidate.connection } }
            let patience: Duration? = hasBackup ? other.live.patience(bytes: payload.count) : nil
            do {
                try await route.connection.deliverKeyboard(payload, slot: slot, patience: patience)
                return true
            } catch NearbyConnection.DeliveryCancel.superseded, is CancellationError {
                return false
            } catch {
                if Task.isCancelled { return false }
                continue
            }
        }
        return false
    }

    private func deliver(_ message: RelayMessage, to id: String) async -> Bool {
        var tried: [NearbyConnection] = []
        // The network may end right now, and Bluetooth goes on.
        while let route = others[id]?.inOrder.first(where: { route in !tried.contains { $0 === route.connection } }) {
            tried.append(route.connection)
            if (try? await route.connection.deliver(message)) != nil { return true }
        }
        return false
    }

    // MARK: Pairing

    /// Whether `secrets` already hold the key that paired devices share.
    public static func hasPairing(in secrets: any SecretStore) throws -> Bool {
        try secrets.read(SecretName.pairedKey) != nil
    }

    /// Whether this device has the key that paired devices share. Showing a code alone does not make it so. The first
    /// guest that takes the code does, also when the key does not arrive there: see `makeOffer`.
    public var isPaired: Bool {
        get throws {
            try load()
            return pairedKey != nil
        }
    }

    /// A code for another device. It counts for one device and for this time, and only the last one
    /// counts. The link has to be running, and an app on an iPhone or iPad in front. The other device can
    /// join over the network and over Bluetooth. Later an iPhone and an iPad find each other only over the
    /// network, or hear from each other through a Mac.
    ///
    /// A device that is not paired yet makes the key when the first guest takes the code, and stores it before it is
    /// sent. It cannot tell whether the key arrived, so it is paired from then on, also when the connection ends
    /// before and the guest gives up. The steps are those of Spec/Pairing.tla.
    public func makeOffer(lasting time: Duration = .seconds(300)) async throws -> PairingCode {
        try load()
        withdrawOffer()
        let new = PairingOffer(host: try ownIdentity().card, lasting: time)
        offer = new
        offerEnd = Task {
            try? await Task.sleep(for: time)
            if !Task.isCancelled { await cancelOffer() }
        }
        await replan()
        return new.code
    }

    /// The code is not shown any more.
    public func cancelOffer() async {
        guard offer != nil else { return }
        withdrawOffer()
        await replan()
    }

    private func withdrawOffer() {
        offerEnd?.cancel()
        (offerEnd, offer) = (nil, nil)
    }

    private func finishOffer(_ device: String) async {
        withdrawOffer()
        await replan()
        await receive(.joined(device))
    }

    /// A guest has connected with the secret of the code.
    private func host(_ connection: NearbyConnection, _ opened: NearbyHandshake.Opened, trust: () -> Void) async throws -> String? {
        let deadline = close(connection, after: Self.joiningPatience)
        defer { deadline.cancel() }
        guard let shown = offer else { throw ChannelError.closed }
        let guest = try await introduce(connection, opened, isCaller: false, purpose: .host)
        guard case .join(let number) = try await connection.next() else { throw ChannelError.closed }
        trust()
        // Between this check and the mark nobody else has a turn.
        guard offer?.code == shown.code, offer?.take(number, device: guest.device) == true else {
            try await connection.post(.refusal)
            _ = try? await connection.next()
            throw ChannelError.closed
        }
        let key = try pairedKey ?? makePairedKey()
        try await connection.post(.key(key, generation: guest.generation))
        guard case .thanks = try await connection.next() else { throw ChannelError.closed }
        // The next connection goes on from this one.
        let secret = ChainSecret(root: opened.root, transcript: opened.session.transcript, suite: opened.suite, generation: guest.generation)
        // Whoever joins with a code may have everything.
        try known?.meet(guest.device, guest.identity, secret, key: key.id, vaults: Set(vault.current.map { [$0.id] } ?? []), at: Date())
        await connection.close()
        if offer?.code == shown.code { await finishOffer(guest.device) }
        return guest.device
    }

    /// Stored before it leaves this device, so that a guest never keeps a key that the host has lost.
    private func makePairedKey() throws -> VaultKey {
        let key = VaultKey()
        try secrets.write(SecretName.pairedKey, key.bytes)
        pairedKey = key
        Task { await replan() }
        return key
    }

    /// Joins the devices of the one that shows the code. The link has to be running.
    ///
    /// Cancelled, it stores nothing and the other device counts nobody as joined, unless the key is here already.
    /// Then it returns as usual.
    ///
    /// - Returns: The id of that device.
    public func join(_ code: PairingCode, within time: Duration = .seconds(60)) async throws -> String {
        fail(CancellationError())
        try Task.checkCancellation()
        let guest = VaultKey().bytes.prefix(16)
        let deadline = Task {
            try await Task.sleep(for: time)
            fail(PairingError.notFound, for: guest)
        }
        defer { deadline.cancel() }
        do {
            let host: String = try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<String, any Error>) in
                    if Task.isCancelled {
                        continuation.resume(throwing: CancellationError())
                        return
                    }
                    joining = Joining(code: code, guest: guest, continuation: continuation)
                    Task { await replan() }
                }
            } onCancel: {
                Task { await fail(CancellationError(), for: guest) }
            }
            await replan()
            return host
        } catch {
            await replan()
            throw error
        }
    }

    private func fail(_ error: any Error, for guest: Data? = nil) {
        guard let failed = joining, guest == nil || failed.guest == guest else { return }
        joining = nil
        failed.continuation.resume(throwing: error)
    }

    /// Whether the person still waits for this join. They may have given up or scanned another code, and another
    /// connection may have finished it.
    private func isWanted(_ joining: Joining) -> Bool { self.joining?.guest == joining.guest }

    /// This device has connected to the one that shows the code, or to somebody who knows it too.
    ///
    /// A join that is not wanted any more stores nothing and says nothing more. The host then meets nobody, as when
    /// the connection ends. Another connection of a join that stored its key gets the same key and only thanks.
    private func visit(_ connection: NearbyConnection, _ opened: NearbyHandshake.Opened) async throws -> String? {
        let deadline = close(connection, after: Self.joiningPatience)
        defer { deadline.cancel() }
        guard let joining else { throw ChannelError.closed }
        let host = try await introduce(connection, opened, isCaller: true, purpose: .guest(joining.code))
        // The host keeps the code for the first number that it hears.
        guard isWanted(joining) || joined == joining.guest else { throw ChannelError.closed }
        try await connection.post(.join(guest: joining.guest))
        switch try await connection.next() {
        case .key(let key, let generation):
            let secret = ChainSecret(root: opened.root, transcript: opened.session.transcript, suite: opened.suite, generation: generation)
            // Another connection of this join stored the key. The host may not have heard its thanks, and remembers
            // this connection when it hears them here.
            if joined == joining.guest, key == pairedKey {
                try meet(host, secret, key: key.id)
                try? await connection.post(.thanks)
                _ = try? await connection.next()
                return host.device
            }
            guard isWanted(joining) else { throw ChannelError.closed }
            // The join is done. Another connection of it that is on its way only thanks, or the host refuses it once
            // it has heard the thanks.
            self.joining = nil
            do {
                try secrets.write(SecretName.pairedKey, key.bytes)
                try meet(host, secret, key: key.id)
            } catch {
                joining.continuation.resume(throwing: error)
                throw error
            }
            joined = joining.guest
            let old = pairedKey
            pairedKey = key
            if let old { await closeRoutes(with: old.id) }
            self.host = (host.device, .now + Self.hostTime)
            try? await connection.post(.thanks)
            _ = try? await connection.next()
            joining.continuation.resume(returning: host.device)
            return host.device
        case .refusal:
            if isWanted(joining) { fail(PairingError.used, for: joining.guest) }
            throw ChannelError.closed
        default: throw ChannelError.closed
        }
    }

    /// Remembers the host of a join. With other keys than before it is somebody else, who may not have what the device
    /// of that name may have. Asked only now: another connection of the join may have met the same host meanwhile.
    private func meet(_ host: Introduction, _ secret: ChainSecret, key: VaultKey.ID) throws {
        let isSomebodyElse = known?[host.device].map { $0.identity != host.identity } ?? false
        try known?.meet(host.device, host.identity, secret, key: key, vaults: isSomebodyElse ? [] : nil, at: Date())
    }

    private nonisolated func close(_ connection: NearbyConnection, after time: Duration) -> Task<Void, Never> {
        Task {
            try? await Task.sleep(for: time)
            if !Task.isCancelled { await connection.close() }
        }
    }

    /// Ends being paired. Devices that have the old key cannot connect any more, and have to join again.
    public func forgetPairing() async throws {
        try load()
        withdrawOffer()
        try secrets.write(SecretName.pairedKey, nil)
        let old = pairedKey
        pairedKey = nil
        if let old {
            await closeRoutes(with: old.id)
            try known?.forgetAll(with: old.id)
        }
        await replan()
    }
}

extension BluetoothFinder.Memory {
    private static let key = "bluetooth.contacts"

    fileprivate init(in replica: Replica) {
        load = { (try? await replica.state(Self.key)).flatMap { $0 }.map { String(decoding: $0, as: UTF8.self).split(separator: " ").compactMap { UUID(uuidString: String($0)) } } ?? [] }
        save = { try? await replica.setState(Self.key, Data($0.map(\.uuidString).joined(separator: " ").utf8)) }
    }
}
