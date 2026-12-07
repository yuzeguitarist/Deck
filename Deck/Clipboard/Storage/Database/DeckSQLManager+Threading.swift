// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Foundation
@preconcurrency import SQLite
import SQLite3
import Darwin
import Accelerate
import CryptoKit
import os.lock

extension DeckSQLManager {
    /// Runs `work` synchronously on the writer queue; runs inline if already on it (avoids deadlock).
    /// - Warning: Internal use only; external callers should use `withDB` / `withDBAsync`.
    nonisolated func syncOnDBQueue<T>(_ work: () throws -> T) rethrows -> T {
        if DispatchQueue.getSpecific(key: dbQueueKey) != nil {
            return try work()
        }
        return try dbQueue.sync(execute: work)
    }

    /// Runs `work` asynchronously on the writer queue; runs inline if already on it (avoids deadlock).
    /// - Warning: Internal use only; external callers should use `withDB` / `withDBAsync`.
    nonisolated func asyncOnDBQueue<T>(_ work: @escaping () throws -> T) async throws -> T {
        if DispatchQueue.getSpecific(key: dbQueueKey) != nil {
            return try work()
        }
        let workBox = SQLWorkBox(work)
        return try await withCheckedThrowingContinuation { continuation in
            dbQueue.async {
                do {
                    continuation.resume(returning: try workBox.work())
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// Synchronous variant on the background-maintenance queue (lower QoS; for migration/backfill/vacuum).
    nonisolated func syncOnDBBackgroundQueue<T>(_ work: () throws -> T) rethrows -> T {
        if DispatchQueue.getSpecific(key: dbQueueKey) != nil {
            return try work()
        }
        return try dbBackgroundQueue.sync(flags: .enforceQoS, execute: work)
    }

    /// Async variant on the background-maintenance queue (deadlock-safe).
    private nonisolated func asyncOnDBBackgroundQueue<T>(_ work: @escaping () throws -> T) async throws -> T {
        if DispatchQueue.getSpecific(key: dbQueueKey) != nil {
            return try work()
        }
        let workBox = SQLWorkBox(work)
        return try await withCheckedThrowingContinuation { continuation in
            dbBackgroundQueue.async(qos: .utility, flags: .enforceQoS) {
                do {
                    continuation.resume(returning: try workBox.work())
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// Runs synchronously on the read-only DB queue.
    /// - Note: The read queue is independent of the writer queue; do not give it `dbQueueKey`, or code on it could mistakenly touch the writer connection.
    nonisolated func syncOnDBReadQueue<T>(_ work: () throws -> T) rethrows -> T {
        if DispatchQueue.getSpecific(key: dbReadQueueKey) != nil {
            return try work()
        }
        return try dbReadQueue.sync(execute: work)
    }

    /// Runs asynchronously on the read-only DB queue.
    nonisolated func asyncOnDBReadQueue<T>(
        vectorSearch: Bool = false,
        _ work: @escaping () throws -> T
    ) async throws -> T {
        if !vectorSearch, DispatchQueue.getSpecific(key: dbReadQueueKey) != nil {
            return try work()
        }
        let workBox = SQLWorkBox(work)
        let queue = vectorSearch ? dbQueues.vectorReader : dbReadQueue
        return try await withCheckedThrowingContinuation { continuation in
            queue.async {
                do {
                    continuation.resume(returning: try workBox.work())
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// Runs synchronously on the error-state queue (avoids NSLock complaints in async contexts)
    nonisolated func syncOnErrorStateQueue<T>(_ work: () -> T) -> T {
        if DispatchQueue.getSpecific(key: errorStateQueueKey) != nil {
            return work()
        }
        return errorStateQueue.sync(execute: work)
    }

    /// Runs a DB operation on the writer queue with error handling and a file-validity check.
    /// - Returns: The result, or nil on failure.
    /// - Warning: On failure calls `handleDBError()`, which may trigger database recovery.
    @discardableResult
    nonisolated func withDB<T>(_ work: () throws -> T) -> T? {
        // Validate the file first to avoid a try! crash
        if !isDatabaseFileValid() {
            log.warn("Database file is invalid or missing, attempting to reinitialize...")
            handleDBError(NSError(domain: "DeckSQL", code: -1, userInfo: [
                NSLocalizedDescriptionKey: "Database file is invalid or missing"
            ]))
            DispatchQueue.main.async { [weak self] in
                self?.reinitialize()
            }
            return nil
        }

        do {
            let result = try syncOnDBQueue(work)
            syncOnErrorStateQueue {
                consecutiveErrorCount = 0
            }
            return result
        } catch {
            handleDBError(error)
            return nil
        }
    }

    /// Runs a DB read synchronously on the read-only connection.
    /// - Important: Pure reads only; writes, migrations, checkpoints and FTS/vec maintenance stay on the writer.
    @discardableResult
    nonisolated func withReadDB<T>(_ work: @escaping (_ db: Connection, _ table: Table) throws -> T) -> T? {
        if !isDatabaseFileValid() {
            log.warn("Database file is invalid or missing, attempting to reinitialize...")
            handleDBError(NSError(domain: "DeckSQL", code: -1, userInfo: [
                NSLocalizedDescriptionKey: "Database file is invalid or missing"
            ]))
            DispatchQueue.main.async { [weak self] in
                self?.reinitialize()
            }
            return nil
        }

        do {
            let result: T?
            if syncOnDBReadQueue({ readerDb != nil }) {
                do {
                    result = try syncOnDBReadQueue {
                        guard self.table != nil, let db = self.readerDb else { return nil }
                        return try work(db, Table("ClipboardHistory"))
                    }
                } catch {
                    log.debug("Read-only DB operation failed; retrying on writer: \(error.localizedDescription)")
                    result = try syncOnDBQueue {
                        guard self.table != nil, let db = self.db else { return nil }
                        return try work(db, Table("ClipboardHistory"))
                    }
                }
            } else {
                result = try syncOnDBQueue {
                    guard self.table != nil, let db = self.db else { return nil }
                    return try work(db, Table("ClipboardHistory"))
                }
            }
            if result != nil {
                syncOnErrorStateQueue {
                    consecutiveErrorCount = 0
                }
            }
            return result
        } catch {
            handleDBError(error)
            return nil
        }
    }

    /// Runs a DB operation asynchronously on the writer queue with error handling and a file-validity check.
    /// - Returns: The result, or nil on failure.
    /// - Warning: On failure calls `handleDBError()`, which may trigger database recovery.
    @discardableResult
    nonisolated func withDBAsync<T>(_ work: @escaping () throws -> T) async -> T? {
        // Validate the file first to avoid a try! crash
        if !isDatabaseFileValid() {
            await log.warn("Database file is invalid or missing, attempting to reinitialize...")
            handleDBError(NSError(domain: "DeckSQL", code: -1, userInfo: [
                NSLocalizedDescriptionKey: "Database file is invalid or missing"
            ]))
            DispatchQueue.main.async { [weak self] in
                self?.reinitialize()
            }
            return nil
        }

        do {
            let result = try await asyncOnDBQueue(work)
            syncOnErrorStateQueue {
                consecutiveErrorCount = 0
            }
            return result
        } catch {
            handleDBError(error)
            return nil
        }
    }

    /// Runs a DB read asynchronously on the read-only connection.
    /// - Important: Pure reads only; falls back to the writer if the read-only connection is unavailable.
    @discardableResult
    nonisolated func withReadDBAsync<T>(_ work: @escaping (_ db: Connection, _ table: Table) throws -> T) async -> T? {
        if !isDatabaseFileValid() {
            await log.warn("Database file is invalid or missing, attempting to reinitialize...")
            handleDBError(NSError(domain: "DeckSQL", code: -1, userInfo: [
                NSLocalizedDescriptionKey: "Database file is invalid or missing"
            ]))
            DispatchQueue.main.async { [weak self] in
                self?.reinitialize()
            }
            return nil
        }

        let readerResult: T?
        do {
            readerResult = try await asyncOnDBReadQueue {
                guard let db = self.readerDb else { return nil }
                return .some(try work(db, Table("ClipboardHistory")))
            }
        } catch {
            await log.debug("Read-only DB operation failed; retrying on writer: \(error.localizedDescription)")
            readerResult = nil
        }

        do {
            let result: T?
            if let readerResult {
                result = readerResult
            } else {
                result = try await asyncOnDBQueue {
                    guard self.table != nil, let db = self.db else { return nil }
                    return try work(db, Table("ClipboardHistory"))
                }
            }
            if result != nil {
                syncOnErrorStateQueue {
                    consecutiveErrorCount = 0
                }
            }
            return result
        } catch {
            handleDBError(error)
            return nil
        }
    }

    /// Async DB operation on the background-maintenance queue, with error handling and a file-validity check.
    /// For migrations / backfills / VACUUM / bulk recomputation.
    /// Keeps these from competing with user interaction for CPU at `.userInitiated`, lowering energy use and jank.
    @discardableResult
    nonisolated func withDBAsyncBackground<T>(_ work: @escaping () throws -> T) async -> T? {
        if !isDatabaseFileValid() {
            await log.warn("Database file is invalid or missing, attempting to reinitialize...")
            handleDBError(NSError(domain: "DeckSQL", code: -1, userInfo: [
                NSLocalizedDescriptionKey: "Database file is invalid or missing"
            ]))
            DispatchQueue.main.async { [weak self] in
                self?.reinitialize()
            }
            return nil
        }

        do {
            let result = try await asyncOnDBBackgroundQueue(work)
            syncOnErrorStateQueue {
                consecutiveErrorCount = 0
            }
            return result
        } catch {
            handleDBError(error)
            return nil
        }
    }
}
