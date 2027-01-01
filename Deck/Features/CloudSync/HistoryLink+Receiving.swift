// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import DeckSync
import Foundation

// From the replica to the history.
extension HistoryLink {
    private static let batch = 100

    /// Writes what is new in the replica into the history, and returns how far it got.
    func receiveChanges() async throws -> DeckSQLManager.SyncPlace {
        var place = try await store.syncPlace()
        // The history may have moved to another folder since this link began.
        guard place.replica == identity else { throw DeckSQLManager.SyncError.databaseUnavailable }
        if deviceSources == nil { try await readDeviceSources() }
        let isFinal = waitsNoLonger
        waitsNoLonger = false
        // Clips whose data is still to come are not worth a look before it is here.
        let waiting = try await store.syncWaiting().filter { !awaitedBlobs.contains($0) || arrivedBlobs[$0] != nil }
        for ids in waiting.chunked(into: Self.batch) {
            var documents: [(id: String, document: Document)] = []
            for id in ids { documents.append((id, try await replica.document(DocumentKey(.clip, id)) ?? Document())) }
            try await apply(documents, from: place, to: place.sequence, withoutUnknownTags: isFinal)
        }

        while true {
            guard !isStopped else { throw CancellationError() }
            let changes = try await replica.changes(after: place.sequence, limit: Self.batch)
            guard let last = changes.last else { return place }
            if changes.contains(where: { $0.key.kind == .tag }) { try await reconcileTags() }
            if changes.contains(where: { $0.key.kind == .device }) {
                try await readDeviceSources()
                devicesChanged()
            }
            try await apply(changes.filter { $0.key.kind == .clip }.map { ($0.key.id, $0.document) }, from: place, to: last.sequence)
            place.sequence = last.sequence
        }
    }

    private func readDeviceSources() async throws {
        var sources: [String: SyncSource.Device] = [:]
        for (key, document) in try await replica.documents(.device) where key.id != device {
            guard let profile = DeviceProfile(id: key.id, document) else { continue }
            sources[key.id] = switch profile.model {
            case .mac: .mac
            case .phone: .phone
            case .tablet: .tablet
            }
        }
        if sources != deviceSources { checkedSources = false }
        deviceSources = sources
    }

    /// The device profile can arrive after its clips. Recheck on each new link and when the device list changes.
    func restoreSources(at place: DeckSQLManager.SyncPlace) async throws {
        guard let deviceSources, !deviceSources.isEmpty else { return }
        for ids in try await store.missingSyncSources().chunked(into: Self.batch) {
            try checkWritten()
            var writes: [DeckSQLManager.SyncWrite] = []
            for id in ids {
                guard let document = try await replica.document(DocumentKey(.clip, id)),
                      let clip = Clip(id: id, document), let model = deviceSources[clip.content.device],
                      let source = await clip.historySource(model) else { continue }
                writes.append(.init(uniqueId: id, action: .update(SyncRowUpdate(source: source)), waits: nil))
            }
            guard !writes.isEmpty else { continue }
            let result = try await store.applySync(writes, from: place, to: place.sequence)
            await DeckDataStore.shared.refreshSyncedSources(result.saved)
        }
    }

    /// - Parameter withoutUnknownTags: Tags that are not here were deleted long ago.
    private func apply(
        _ documents: [(id: String, document: Document)], from place: DeckSQLManager.SyncPlace, to sequence: Int,
        withoutUnknownTags: Bool = false
    ) async throws {
        let rows = try await store.historyStates(documents.map(\.id))
        let (identities, oldest) = await MainActor.run { (DeckUserDefaults.tagIdentities, Self.oldestKept()) }

        var writes: [DeckSQLManager.SyncWrite] = []
        var receivedOriginals: [String] = []
        /// When other devices copied the clips whose content is new here or was copied again.
        var copies: [String: Date] = [:]
        var sourcesChanged = false
        for (id, document) in documents {
            let clip = Clip(id: id, document)
            let tag = try await tag(of: document, identities, orNone: withoutUnknownTags)
            let stamp = document.field(Clip.Field.content)?.stamp
            let version = stamp.map { "\($0.time)-\($0.device)" }
            let delivery = arrivedBlobs.removeValue(forKey: id)
            let arrival = delivery?.stamp == stamp ? delivery?.data : nil
            let payload = arrival?.payload
            // The history shows a text at once, and gets its other representations later.
            let canFetch = remoteBlobs != nil && clip?.canTakeBlob == true
            let wantsBlob = arrival == nil && canFetch && (clip?.needsBlob == true || rows[id]?.hasArchive != true)
            var remote = RemoteClip(id, document, clip, tag: tag)
            if canFetch, clip?.needsBlob == true, stamp?.device != replica.device { remote.requiredOriginal = version }
            let step = SyncStep(for: remote, row: rows[id], oldest: oldest)
            var source: SyncSource?
            if let current = rows[id]?.source, let clip, clip.content.device != device,
               let received = await clip.historySource(deviceSources?[clip.content.device]), received != current {
                source = received
                sourcesChanged = true
            }
            func add(_ action: DeckSQLManager.SyncWrite.Action, waits: Bool) {
                writes.append(DeckSQLManager.SyncWrite(uniqueId: id, action: action, waits: waits))
                if waits, wantsBlob { awaitedBlobs.insert(id) } else { awaitedBlobs.remove(id) }
            }
            switch step {
            case .wait:
                awaitedBlobs.remove(id)
                writes.append(.init(uniqueId: id, action: .nothing, waits: true))
            case .delete: add(.delete, waits: false)
            case .giveBack: add(.giveBack, waits: false)
            case .insert, .replace:
                if let clip, let item = await clip.item(
                    payload: payload, file: arrival?.file, tagId: tag.local, device: deviceSources?[clip.content.device]
                ) {
                    if case .replace(var update, let version) = step {
                        update.source = source
                        add(.replace(item, original: version, metadata: update), waits: false)
                    } else {
                        add(.insert(item, original: arrival == nil ? nil : version), waits: wantsBlob)
                    }
                    if arrival != nil { receivedOriginals.append(id) }
                    copies[id] = clip.used
                } else {
                    add(.nothing, waits: arrival == nil && clip?.needsBlob == true)
                }
            case .nothing, .update:
                var update = if case .update(let update) = step { update } else { SyncRowUpdate() }
                update.source = source
                let isPlain = rows[id] != nil && clip?.content.kind != .image && clip?.needsBlob == false
                if isPlain, rows[id]?.hasArchive == false { update.archive = payload?.usableArchive }
                add(update.isEmpty ? .nothing : .update(update), waits: isPlain && wantsBlob)
                if arrival != nil, update.archive != nil { receivedOriginals.append(id) }
                if update.timestamp != nil || update.archive != nil { copies[id] = clip?.used }
            }
        }
        let result = try await store.applySync(writes, from: place, to: sequence)
        if !receivedOriginals.isEmpty, !result.saved.isEmpty {
            // A concurrent edit can skip one write while the batch still advances the cursor.
            if result.saved.count != writes.count {
                let saved = Set(result.saved)
                let installed = (try? await store.historyStates(receivedOriginals)) ?? [:]
                receivedOriginals = receivedOriginals.filter { id in
                    guard let row = installed[id] else { return false }
                    return saved.contains(row.id)
                }
            }
            for id in receivedOriginals { await originalReceived(id) }
        }
        let saved = await DeckDataStore.shared.showSynced(result, sourcesChanged: sourcesChanged)
        await Self.offerLast(of: saved, copies)
        fetchBlobs()
    }

    /// The last copy is what the person wants to paste next.
    @MainActor private static func offerLast(of saved: [ClipboardItem], _ copies: [String: Date]) {
        let copied = saved.compactMap { item in copies[item.uniqueId].map { (item: item, date: $0) } }
        if let last = copied.max(by: { $0.date < $1.date }) { ClipboardService.shared.receive(last.item, copied: last.date) }
    }

    private func tag(of document: Document, _ identities: TagIdentities, orNone: Bool) async throws -> RemoteClip.Tag {
        guard let value = document[Clip.Field.tag] else { return .never }
        let id = String(decoding: value, as: UTF8.self)
        if id.isEmpty { return .none }
        if let local = identities.local(for: id) { return .local(local) }
        guard let tag = try await replica.document(DocumentKey(.tag, id)) else { return orNone ? .none : .unknown }
        return tag.isAlive ? .unknown : .none
    }

    /// History that is older than this is not kept on this Mac.
    @MainActor private static func oldestKept() -> Int64? {
        let days = DeckUserDefaults.historyRetentionDays
        guard days > 0, let date = Calendar.current.date(byAdding: .day, value: -days, to: Date()) else { return nil }
        return Int64(date.timeIntervalSince1970)
    }

    // MARK: Data of clips

    func sourceChanged() {
        fetches.sourceChanged()
        blobRetry?.cancel()
        fetchBlobs()
    }

    /// Fetches a few at a time beside the other steps, so that a large picture holds up nothing, and one whose parts
    /// are still on their way holds up none of the others.
    private func fetchBlobs() {
        guard remoteBlobs != nil, !isStopped else { return }
        for id in fetches.begin(among: awaitedBlobs) {
            let allowingCloud = fetches.running[id] == .all
            blobTasks[id] = Task(priority: .utility) {
                var isHere = false
                if let document = try? await replica.document(DocumentKey(.clip, id)),
                   let stamp = document.field(Clip.Field.content)?.stamp, let clip = Clip(id: id, document),
                   let arrival = try? await fetch(clip, stamp: stamp, allowingCloud: allowingCloud) {
                    isHere = await deliver(arrival, for: id, stamp: stamp)
                }
                blobTasks[id] = nil
                fetches.end(id, isHere: isHere)
                guard !Task.isCancelled else { return }
                fetchBlobs()
                retryBlobs()
            }
        }
    }

    /// The data of a clip, in a file among the received files when the history keeps the clip as one. Nil while no
    /// device gives it, and while the disk of the history has less room than the data and 1 GB.
    @concurrent private nonisolated func fetch(_ clip: Clip, stamp: Stamp, allowingCloud: Bool) async throws -> Arrival? {
        guard let remoteBlobs, let blob = clip.content.blob, clip.canTakeBlob else { return nil }
        let id = clip.id
        let storage = store.getStorageDirectory()
        let received = ReceivedFiles(storage: storage)
        let name = ReceivedFiles.fileName(blob.name ?? (clip.content.kind == .file ? clip.content.text : nil), clipID: id, type: clip.content.type)
        if clip.isKeptAsFile, let digest = blob.digest, let file = received.file(of: id, named: name, size: blob.size),
           (try? Original.file(file).digest()) == digest { return .file(file) }
        let free = try? URL(fileURLWithPath: storage).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        if let free = free?.volumeAvailableCapacityForImportantUsage, free < Int64(blob.size) + 1_000_000_000 { return nil }
        guard let original = try await remoteBlobs.blob(for: id, allowingCloud: allowingCloud) else { return nil }
        guard try await replica.blob(of: id)?.stamp == stamp else {
            if case .file(let download) = original { try? FileManager.default.removeItem(at: download) }
            return nil
        }
        switch original {
        case .data(let data) where clip.isKeptAsFile: return .file(try received.place(data, for: id, named: name))
        case .file(let download) where clip.isKeptAsFile: return .file(try received.place(download, for: id, named: name))
        case .data(let data): return ClipPayload(blob: data).map(Arrival.payload)
        case .file(let download):
            defer { try? FileManager.default.removeItem(at: download) }
            guard try Original.file(download).size() <= Clip.largestHeldBlob else { return nil }
            return ClipPayload(blob: try Data(contentsOf: download)).map(Arrival.payload)
        }
    }

    /// Gives the data to the next step. Returns false when none has taken it after a while.
    private func deliver(_ arrival: Arrival, for id: String, stamp: Stamp) async -> Bool {
        arrivedBlobs[id] = (stamp, arrival)
        Task(priority: .utility) { await run() }
        for _ in 0..<1000 where arrivedBlobs[id] != nil && !Task.isCancelled { try? await Task.sleep(for: .milliseconds(10)) }
        return arrivedBlobs.removeValue(forKey: id) == nil
    }

    private func retryBlobs() {
        blobRetry?.cancel()
        guard let next = fetches.nextTry(among: awaitedBlobs) else { return }
        blobRetry = Task(priority: .utility) {
            try? await Task.sleep(until: next)
            if !Task.isCancelled { fetchBlobs() }
        }
    }

    /// Everything that is in iCloud is here now. Looks again at clips that wait for a tag or data.
    func caughtUp() async {
        waitsNoLonger = true
        await run()
    }
}

extension ClipPayload {
    fileprivate nonisolated var usableArchive: Data? { archive.flatMap { ClipboardRepresentations.decode($0) == nil ? nil : $0 } }
}

extension HistoryLink.Arrival {
    fileprivate nonisolated var payload: ClipPayload? { if case .payload(let payload) = self { payload } else { nil } }

    fileprivate nonisolated var file: URL? { if case .file(let file) = self { file } else { nil } }
}

extension RemoteClip.Tag {
    fileprivate nonisolated var local: Int { if case .local(let id) = self { id } else { -1 } }
}

extension RemoteClip {
    fileprivate nonisolated init(_ id: String, _ document: Document, _ clip: Clip?, tag: Tag) {
        guard document.isAlive else {
            self.init(uniqueId: id, life: .deleted(document.isEmpty ? nil : Int64(document.floor.milliseconds / 1000)))
            return
        }
        self.init(
            uniqueId: id, life: .alive, used: clip.map { Int64($0.used.timeIntervalSince1970) } ?? 0,
            title: document[Clip.Field.title].map { String(decoding: $0, as: UTF8.self) }, tag: tag, recognized: clip?.recognized ?? "",
            isKnownKind: clip?.isKnownKind ?? false)
    }
}
