// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

public import CloudKit
public import Foundation
import OSLog

/// Carries messages through a zone of the person's private iCloud database. There is no
/// server in between that belongs to anybody else.
///
/// The zone is small and read directly with its own change token, so a message does not wait
/// behind clips.
public actor CloudRelay: RelayChannel {
    private static let recordType = "Message"
    private static let lifetime: TimeInterval = 24 * 3600
    static let dateTolerance: TimeInterval = 2 * 24 * 3600

    private let database: CKDatabase
    private let sealer: Sealer
    private let device: String
    private let receive: @Sendable (RelayMessage) async -> Void
    private let logger = Logger(subsystem: "com.yuzeguitar.Deck", category: "relay")

    private nonisolated var zoneID: CKRecordZone.ID { CloudZones(sealer.key.id).relay }
    private var token: CKServerChangeToken?
    private var loop: Task<Void, Never>?
    private var pace: RelayPace = .off
    private var filter = RelayFilter()

    /// - Parameter receive: Called in order, once for each message that is for this device.
    public init(database: CKDatabase, sealer: Sealer, device: String, receive: @escaping @Sendable (RelayMessage) async -> Void) {
        self.database = database
        self.sealer = sealer
        self.device = device
        self.receive = receive
    }

    // MARK: Sending

    /// Reports of one request share a record, so the newest replaces the others.
    private func name(of message: RelayMessage) -> String {
        let slot = switch message.body {
        case .report(let report): "report." + report.request
        case .desk: "desk." + message.from
        default: "message." + message.id
        }
        return sealer.name(of: DocumentKey(.device, slot))
    }

    /// A report or a desk takes the place of the one before. Any other message is saved once: the other
    /// device dates it by its first save, and a copy that is sent again, as by Try Again, finds it there.
    static func savePolicy(of message: RelayMessage) -> CKModifyRecordsOperation.RecordSavePolicy {
        switch message.body {
        case .report, .desk: .allKeys
        default: .ifServerRecordUnchanged
        }
    }

    public func send(_ message: RelayMessage) async throws {
        let name = name(of: message)
        let record = CKRecord(recordType: Self.recordType, recordID: CKRecord.ID(recordName: name, zoneID: zoneID))
        record["body"] = try sealer.seal(JSONEncoder().encode(message), as: name, for: .relay)
        let policy = Self.savePolicy(of: message)
        do {
            try await save(record, policy)
        } catch let error as CKError where error.code == .zoneNotFound {
            _ = try await database.save(CKRecordZone(zoneID: zoneID))
            try await save(record, policy)
        } catch let error as CKError where error.code == .serverRecordChanged {
            // iCloud has the message already: an earlier copy was saved, also when that call failed.
        }
    }

    private func save(_ record: CKRecord, _ policy: CKModifyRecordsOperation.RecordSavePolicy) async throws {
        let configuration = CKOperation.Configuration()
        configuration.qualityOfService = .userInitiated
        configuration.timeoutIntervalForRequest = 15
        try await database.configuredWith(configuration: configuration) { database in
            let (results, _) = try await database.modifyRecords(saving: [record], deleting: [], savePolicy: policy)
            _ = try results[record.recordID]?.get()
        }
    }

    // MARK: Receiving

    public func setPace(_ pace: RelayPace) {
        guard pace != self.pace else { return }
        self.pace = pace
        loop?.cancel()
        guard let interval = pace.interval else { return }
        loop = Task {
            while !Task.isCancelled {
                await poll()
                try? await Task.sleep(for: interval, tolerance: interval / 4)
            }
        }
    }

    /// Also called when a notification says that something changed.
    public func poll() async {
        do {
            var more = true
            while more {
                let page = try await database.recordZoneChanges(inZoneWith: zoneID, since: token)
                let records = try CloudLink.modifiedRecords(from: page.modificationResultsByID.mapValues { $0.map(\.record) })
                token = page.changeToken
                more = page.moreComing
                for message in records.compactMap(open).sorted(by: { $0.sent < $1.sent }) where filter.isNew(message) {
                    await receive(message)
                }
            }
        } catch let error as CKError where error.code == .changeTokenExpired {
            token = nil
        } catch let error as CKError where error.code == .zoneNotFound {
            return
        } catch {
            logger.error("Relay: \(String(describing: error), privacy: .private)")
        }
    }

    private func open(_ record: CKRecord) -> RelayMessage? {
        guard let body = record["body"] as? Data,
            let plain = try? sealer.open(body, as: record.recordID.recordName, for: .relay),
            let message = try? JSONDecoder().decode(RelayMessage.self, from: plain)
        else { return nil }
        guard message.from != device, message.to == device || message.to.isEmpty else { return nil }
        guard let date = record.modificationDate else { return message }
        // The date of iCloud is not sealed. One that is far from the sealed date is not believed: the
        // ledger may have forgotten the request by then.
        guard abs(date.timeIntervalSince(message.sent)) < Self.dateTolerance else { return nil }
        return message.received(at: date)
    }

    /// Removes messages of the past days. The Mac does this now and then.
    public func sweep(now: Date = Date()) async {
        guard let page = try? await database.recordZoneChanges(inZoneWith: zoneID, since: nil) else { return }
        let old = page.modificationResultsByID.filter { _, result in
            guard let date = (try? result.get())?.record.modificationDate else { return false }
            return now.timeIntervalSince(date) > Self.lifetime
        }
        guard !old.isEmpty else { return }
        _ = try? await database.modifyRecords(saving: [], deleting: Array(old.keys))
    }
}
