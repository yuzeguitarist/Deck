// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CryptoKit
import Foundation
import os
import Security

/// What the Keychain says to one question.
nonisolated enum KeychainAnswer<Value: Sendable>: Sendable {
    case found(Value)
    case missing
    case failed(OSStatus)
}

nonisolated enum KeychainKeyFailure: Error, Equatable {
    /// The person did not allow access.
    case refused
    /// macOS could not ask the person, or the items changed meanwhile. That may go away.
    case unavailable(OSStatus)

    /// Everything that may have followed a question counts as a refusal, so that no status can make Deck ask in a loop.
    init(_ status: OSStatus) {
        switch status {
        case errSecInteractionNotAllowed, errSecInteractionRequired: self = .unavailable(status)
        default: self = .refused
        }
    }
}

/// The items of one key. macOS asks the person before it hands out an item that a build of another team made, and does not let
/// this team remove it. A team therefore has an item of its own, which it reads without a question.
nonisolated struct KeychainKeyItems: Sendable {
    /// Tells the original from another one and from itself with another key. macOS never asks before it hands this out.
    let stamp: @Sendable () -> KeychainAnswer<Data>
    let original: @Sendable () -> KeychainAnswer<SymmetricKey>
    /// Fails when there is an original.
    let addOriginal: @Sendable (SymmetricKey) -> OSStatus
    /// The item of this team: the key that belongs with the original of that stamp, or none any more.
    let own: @Sendable () -> KeychainAnswer<(key: SymmetricKey?, stamp: Data)>
    /// The same without the key itself. macOS never asks before it hands this out.
    let ownMark: @Sendable () -> KeychainAnswer<(hasKey: Bool, stamp: Data)>
    let saveOwn: @Sendable (SymmetricKey?, Data) -> OSStatus
    /// macOS may keep it.
    let removeOriginal: @Sendable () -> Void
    /// Afterwards there is none, or it says that there is no key.
    let removeOwn: @Sendable () -> Void
}

/// Hands out a key of the Keychain.
///
/// A question of macOS can stay open for hours. There is one at a time, and none after a refusal until `askAgain`. Only what
/// suspends or says that it waits may bring one up.
nonisolated final class KeychainKeySource: Sendable {
    typealias Reading = Result<SymmetricKey?, KeychainKeyFailure>

    private struct Memory {
        var key: SymmetricKey?
        var isRefused = false
        /// Counts the times the key was forgotten, so that a reading begun before is not kept after.
        var generation: UInt64 = 0
        var waiting: [CheckedContinuation<SymmetricKey, Never>] = []

        var reading: Reading? {
            if let key { return .success(key) }
            return isRefused ? .failure(.refused) : nil
        }
    }

    private let items: KeychainKeyItems
    private let makeKey: @Sendable () -> SymmetricKey
    private let memory = OSAllocatedUnfairLock(initialState: Memory())
    private let queue = DispatchQueue(label: "com.yuzeguitar.Deck.keychain-key", qos: .userInitiated)

    init(items: KeychainKeyItems, makeKey: @escaping @Sendable () -> SymmetricKey = { SymmetricKey(size: .bits256) }) {
        self.items = items
        self.makeKey = makeKey
    }

    // MARK: - Memory

    var key: SymmetricKey? { memory.withLock { $0.key } }

    var isRefused: Bool { memory.withLock { $0.isRefused } }

    /// The person wants to be asked, whatever they said before.
    func askAgain() { memory.withLock { $0.isRefused = false } }

    func forget() {
        memory.withLock {
            $0.key = nil
            $0.generation &+= 1
        }
    }

    // MARK: - Keychain

    /// One call to the Keychain at a time, and none on the main thread.
    private func onQueue<Value: Sendable>(_ work: @escaping @Sendable () -> Value) async -> Value {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: work()) }
        }
    }

    /// Nil when there is no key and none is to be made.
    func load(creating: Bool = false) async -> Reading {
        if let known = memory.withLock({ $0.reading }) { return known }
        return await onQueue { self.read(creating: creating) }
    }

    /// `load` for code that cannot suspend. Never on the main thread, nor on a queue that the main thread waits for.
    func waitForKey() -> Reading {
        dispatchPrecondition(condition: .notOnQueue(.main))
        return queue.sync { read(creating: false) }
    }

    /// Nil when the key is not there in time, as while macOS asks the person. The reading goes on.
    func load(within limit: Duration) async -> SymmetricKey? {
        await withCheckedContinuation { continuation in
            let waiting = OSAllocatedUnfairLock<CheckedContinuation<SymmetricKey?, Never>?>(initialState: continuation)
            let answer: @Sendable (SymmetricKey?) -> Void = { key in
                waiting.withLock { waiting in
                    defer { waiting = nil }
                    return waiting
                }?.resume(returning: key)
            }
            Task { answer(try? await self.load().get()) }
            Task {
                try? await Task.sleep(for: limit)
                answer(nil)
            }
        }
    }

    /// The key, however long it takes until the person allows access. A refusal is not the end: they may change their mind.
    func loadOnceAllowed() async -> SymmetricKey {
        if let key = try? await load().get() { return key }
        return await withCheckedContinuation { continuation in
            let known = memory.withLock { memory in
                if memory.key == nil { memory.waiting.append(continuation) }
                return memory.key
            }
            if let known { continuation.resume(returning: known) }
        }
    }

    /// Whether the Keychain has this key and hands it out, whatever the memory says.
    func isStored(_ key: SymmetricKey) async -> Bool {
        await onQueue { !self.isRefused && (try? self.readKeychain(creating: false).get()) == key }
    }

    /// Whether there is a key, without a question and without waiting for one that is open.
    @concurrent
    func hasKey() async -> Bool {
        switch (items.stamp(), items.ownMark()) {
        case (.found(let stamp), .found(let own)): own.stamp != stamp || own.hasKey
        case (.found, _): true
        case (_, .found(let own)): own.hasKey
        default: false
        }
    }

    /// Puts another key, or none, in the place of the stored one. The item of this team decides when macOS keeps the original.
    func replace(with key: SymmetricKey?) async -> Bool {
        await onQueue {
            self.items.removeOriginal()
            let isSaved: Bool
            switch self.items.stamp() {
            case .found(let stamp): isSaved = self.items.saveOwn(key, stamp) == errSecSuccess
            case .missing:
                self.items.removeOwn()
                isSaved = key.map { self.items.addOriginal($0) == errSecSuccess } ?? true
            case .failed: isSaved = false
            }
            self.askAgain()
            self.forget()
            return isSaved
        }
    }

    /// False if macOS keeps the original. It stays the key then, as an older Deck would go on with it.
    func remove() async -> Bool {
        await onQueue {
            self.items.removeOriginal()
            let isGone = if case .missing = self.items.stamp() { true } else { false }
            if isGone { self.items.removeOwn() }
            self.forget()
            return isGone
        }
    }

    private func read(creating: Bool) -> Reading {
        // An earlier reading may have ended while this one waited for its turn.
        memory.withLock { $0.reading } ?? readKeychain(creating: creating)
    }

    /// Reads the Keychain, whatever the memory says, and remembers the answer.
    private func readKeychain(creating: Bool) -> Reading {
        let generation = memory.withLock { $0.generation }
        let reading = readItems(creating: creating)
        let allowed = memory.withLock { memory -> [CheckedContinuation<SymmetricKey, Never>] in
            switch reading {
            case .success(let key):
                if memory.generation == generation { memory.key = key }
                guard key != nil else { return [] }
                defer { memory.waiting = [] }
                return memory.waiting
            case .failure(.refused): memory.isRefused = true
            case .failure(.unavailable): break
            }
            return []
        }
        if case .success(let key?) = reading { for waiting in allowed { waiting.resume(returning: key) } }
        return reading
    }

    private func readItems(creating: Bool) -> Reading {
        // Another process can add or remove the original between two steps. Then the second attempt finds what is there now.
        for _ in 0..<2 {
            switch items.stamp() {
            // No question comes before this answer, so it is no refusal.
            case .failed(let status): return .failure(.unavailable(status))
            case .found(let stamp):
                switch items.own() {
                case .found(let own) where own.stamp == stamp: return .success(own.key)
                case .failed(let status): return .failure(KeychainKeyFailure(status))
                case .found, .missing: break
                }
                switch items.original() {
                case .found(let key):
                    // Without an item of its own the team is asked again, but the key is right.
                    _ = items.saveOwn(key, stamp)
                    return .success(key)
                case .failed(let status): return .failure(KeychainKeyFailure(status))
                case .missing: break
                }
            case .missing:
                let key: SymmetricKey
                switch items.own() {
                case .failed(let status): return .failure(KeychainKeyFailure(status))
                // The original was removed. What it sealed may still be there.
                case .found((let own?, _)): key = own
                case .found, .missing:
                    guard creating else { return .success(nil) }
                    key = makeKey()
                }
                switch items.addOriginal(key) {
                case errSecSuccess: return .success(key)
                case errSecDuplicateItem: break
                case let status: return .failure(KeychainKeyFailure(status))
                }
            }
        }
        return .failure(.unavailable(errSecDuplicateItem))
    }
}
