// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CryptoKit
import Foundation
import os
import Security
import Testing

/// The key of the history, for everything that the Keychain, the person, other processes and other callers can do. The proofs
/// for every key, stamp and status are in `verification/Invariants.lean`, the model of the processes in
/// `verification/tla/KeychainKey.tla`.
@Suite("Key from the Keychain")
nonisolated struct KeychainKeySourceTests {
    // MARK: - Trying everything

    /// Runs a body again and again until every sequence of choices was taken.
    private nonisolated final class Chooser: @unchecked Sendable {
        private var path: [(chosen: Int, count: Int)] = []
        private var position = 0
        private(set) var runs = 0

        func choose(_ count: Int) -> Int {
            defer { position += 1 }
            if position == path.count { path.append((0, count)) }
            precondition(path[position].count == count, "a run did not repeat the one before it")
            return path[position].chosen
        }

        func choose<Value>(_ values: [Value]) -> Value { values[choose(values.count)] }

        static func all(_ body: (Chooser) async throws -> Void) async rethrows -> Int {
            let chooser = Chooser()
            repeat {
                chooser.position = 0
                try await body(chooser)
                chooser.runs += 1
                while let last = chooser.path.last, last.chosen + 1 == last.count { chooser.path.removeLast() }
                if let last = chooser.path.indices.last { chooser.path[last].chosen += 1 }
            } while !chooser.path.isEmpty
            return chooser.runs
        }
    }

    private static func key(_ number: UInt8) -> SymmetricKey { SymmetricKey(data: Data(repeating: number, count: 32)) }

    // MARK: - Every answer

    private nonisolated enum Step: Equatable {
        case stamp, copy, original
        case save(SymmetricKey?, Data)
        case add(SymmetricKey)
    }

    /// One answer to each question, for each of the two attempts.
    private nonisolated struct Attempt {
        var stamp: KeychainAnswer<Data>?
        var copy: KeychainAnswer<(key: SymmetricKey?, stamp: Data)>?
        var original: KeychainAnswer<SymmetricKey>?
        var add: OSStatus?
    }

    /// `attempt` of the Lean proofs, line for line.
    private static func proved(_ creating: Bool, _ new: SymmetricKey, _ a: Attempt) -> ([Step], KeychainKeySource.Reading?) {
        func failed(_ status: OSStatus) -> KeychainKeySource.Reading {
            .failure(status == -25308 || status == -25315 ? .unavailable(status) : .refused)
        }
        func fromOriginal(_ stamp: Data) -> ([Step], KeychainKeySource.Reading?) {
            switch a.original! {
            case .found(let key): ([.stamp, .copy, .original, .save(key, stamp)], .success(key))
            case .failed(let status): ([.stamp, .copy, .original], failed(status))
            case .missing: ([.stamp, .copy, .original], nil)
            }
        }
        func add(_ key: SymmetricKey) -> ([Step], KeychainKeySource.Reading?) {
            ([.stamp, .copy, .add(key)], a.add == 0 ? .success(key) : a.add == -25299 ? nil : failed(a.add!))
        }
        switch a.stamp! {
        case .failed(let status): return ([.stamp], .failure(.unavailable(status)))
        case .found(let stamp):
            switch a.copy! {
            case .found(let copy): return copy.stamp == stamp ? ([.stamp, .copy], .success(copy.key)) : fromOriginal(stamp)
            case .failed(let status): return ([.stamp, .copy], failed(status))
            case .missing: return fromOriginal(stamp)
            }
        case .missing:
            switch a.copy! {
            case .failed(let status): return ([.stamp, .copy], failed(status))
            case .found((let key?, _)): return add(key)
            case .found, .missing: return creating ? add(new) : ([.stamp, .copy], .success(nil))
            }
        }
    }

    @Test("Every sequence of answers of the Keychain gives the steps and the result that were proved")
    func everyAnswer() async {
        let refusals: [OSStatus] = [errSecUserCanceled, errSecAuthFailed, errSecNotAvailable, errSecDecode, errSecIO, 1]
        let statuses = refusals + [errSecInteractionNotAllowed, errSecInteractionRequired]
        let stamps = [Data([1]), Data([2])]
        let new = Self.key(9)

        let runs = await Chooser.all { chooser in
            let steps = OSAllocatedUnfairLock(initialState: [Step]())
            let attempts = OSAllocatedUnfairLock(uncheckedState: [Attempt]())
            @Sendable func failure<Value>() -> [KeychainAnswer<Value>] { statuses.map { .failed($0) } }
            @Sendable func update(_ change: (inout Attempt) -> Void) {
                attempts.withLockUnchecked { change(&$0[$0.count - 1]) }
            }
            let items = KeychainKeyItems(
                stamp: {
                    steps.withLock { $0.append(.stamp) }
                    let answer = chooser.choose(stamps.map { .found($0) } + [.missing] + failure())
                    attempts.withLockUnchecked { $0.append(Attempt(stamp: answer)) }
                    return answer
                },
                original: {
                    steps.withLock { $0.append(.original) }
                    let answer: KeychainAnswer<SymmetricKey> = chooser.choose([.found(Self.key(1)), .missing] + failure())
                    update { $0.original = answer }
                    return answer
                },
                addOriginal: { key in
                    steps.withLock { $0.append(.add(key)) }
                    let status = chooser.choose([errSecSuccess, errSecDuplicateItem] + statuses)
                    update { $0.add = status }
                    return status
                },
                own: {
                    steps.withLock { $0.append(.copy) }
                    let answer: KeychainAnswer<(key: SymmetricKey?, stamp: Data)> =
                        chooser.choose(stamps.flatMap { [.found((Self.key(2), $0)), .found((nil, $0))] } + [.missing] + failure())
                    update { $0.copy = answer }
                    return answer
                },
                ownMark: {
                    Issue.record("a reading looked for the mark alone")
                    return .missing
                },
                saveOwn: { key, stamp in
                    steps.withLock { $0.append(.save(key, stamp)) }
                    return errSecIO
                },
                removeOriginal: { Issue.record("a reading removed the original") },
                removeOwn: { Issue.record("a reading removed the item of the team") }
            )
            let source = KeychainKeySource(items: items, makeKey: { new })
            let creating = chooser.choose([false, true])
            let reading = await source.load(creating: creating)

            var expected: [Step] = []
            var result: KeychainKeySource.Reading?
            for attempt in attempts.withLockUnchecked({ $0 }) {
                #expect(result == nil, "it went on after a result")
                let (steps, reading) = Self.proved(creating, new, attempt)
                expected += steps
                result = reading
            }
            #expect(steps.withLock { $0 } == expected)
            #expect(reading == result ?? .failure(.unavailable(errSecDuplicateItem)))

            // The memory keeps a key and a refusal, and nothing else.
            let found = try? reading.get()
            #expect(source.key == found)
            #expect(source.isRefused == (reading == .failure(.refused)))
            if source.key != nil || source.isRefused {
                #expect(await source.load() == reading)
                #expect(steps.withLock { $0 } == expected, "the memory was not enough")
            }
        }
        #expect(runs == 2804)
    }

    @Test("Only the two statuses that say macOS could not ask are not a refusal")
    func everyStatus() {
        let edges = (0..<31).flatMap { [1 << $0, -(1 << $0), (1 << $0) - 1] as [OSStatus] } + [.min, .max]
        for status in Array(-100_000...100_000) + edges {
            let expected: KeychainKeyFailure = status == -25308 || status == -25315 ? .unavailable(status) : .refused
            if KeychainKeyFailure(status) != expected { Issue.record("\(status)") }
        }
    }

    // MARK: - Every order of events

    /// A login keychain, the person in front of it, and the encrypted history.
    private nonisolated struct World {
        nonisolated struct Item { var key: UInt8, stamp: UInt8, isOurs = true }
        var original: Item?
        var copy: Item?
        /// The key that the history is encrypted with.
        var sealed: UInt8?
        var isLost = false
        var nextKey: UInt8 = 2
        var nextStamp: UInt8 = 2
        /// What the person said last, until they want to be asked again.
        var hasRefused = false
        var allowed: Set<UInt8> = []
        /// Counts the locked screens.
        var locks = 0
        /// Deck was ended. Nothing that it does arrives any more.
        var isEnded = false
        var problems: [String] = []

        mutating func removed() {
            if let sealed, original?.key != sealed, copy?.key != sealed { isLost = true }
            if copy == nil { allowed = [] }
        }
    }

    private nonisolated enum Event: CaseIterable {
        case nothing, lock, askAgain, removeOriginal, removeCopy, otherProcessAdds, end
    }

    /// Everything that can happen between two steps of a reading happens there, at most `budget` times in one run.
    private nonisolated final class Keychain: @unchecked Sendable {
        let chooser: Chooser
        var world: World
        var budget: Int
        weak var source: KeychainKeySource?

        init(_ chooser: Chooser, _ world: World, budget: Int) {
            self.chooser = chooser
            self.world = world
            self.budget = budget
        }

        func event() {
            // The main thread gets its answer in the middle of every step. It would stop here if a step kept the memory.
            if let key = source?.key, let sealed = world.sealed, !world.isLost, key != KeychainKeySourceTests.key(sealed) {
                world.problems.append("the memory has the wrong key")
            }
            guard budget > 0, !world.isEnded else { return }
            let event = chooser.choose(Event.allCases)
            if event != .nothing { budget -= 1 }
            switch event {
            case .nothing: break
            case .lock:
                source?.forget()
                world.locks += 1
            case .askAgain:
                source?.askAgain()
                world.hasRefused = false
            case .removeOriginal:
                world.original = nil
                world.removed()
            case .removeCopy:
                world.copy = nil
                world.removed()
            case .otherProcessAdds:
                guard world.original == nil, world.sealed == nil else { return }
                world.original = World.Item(key: world.nextKey, stamp: world.nextStamp, isOurs: chooser.choose([true, false]))
                world.nextKey += 1
                world.nextStamp += 1
            case .end: world.isEnded = true
            }
        }

        var items: KeychainKeyItems {
            KeychainKeyItems(
                stamp: {
                    self.event()
                    return self.world.original.map { .found(Data([$0.stamp])) } ?? .missing
                },
                original: {
                    self.event()
                    guard let item = self.world.original else { return .missing }
                    if !item.isOurs, !self.world.isEnded {
                        if self.world.hasRefused { self.world.problems.append("asked after a refusal") }
                        if self.world.allowed.contains(item.stamp) { self.world.problems.append("asked for what was allowed") }
                        // The question is open. Everything can happen before the answer.
                        self.event()
                        switch self.chooser.choose(3) {
                        case 0: break
                        case 1: self.world.original?.isOurs = true
                        default:
                            self.world.hasRefused = true
                            return .failed(self.chooser.choose([errSecUserCanceled, errSecAuthFailed]))
                        }
                    }
                    return .found(KeychainKeySourceTests.key(item.key))
                },
                addOriginal: { key in
                    self.event()
                    guard !self.world.isEnded else { return errSecSuccess }
                    guard self.world.original == nil else { return errSecDuplicateItem }
                    self.world.original = World.Item(key: key.withUnsafeBytes { $0[0] }, stamp: self.world.nextStamp)
                    self.world.nextStamp += 1
                    return errSecSuccess
                },
                own: {
                    self.event()
                    return self.world.copy.map { .found((KeychainKeySourceTests.key($0.key), Data([$0.stamp]))) } ?? .missing
                },
                ownMark: { self.world.copy.map { .found((true, Data([$0.stamp]))) } ?? .missing },
                saveOwn: { key, stamp in
                    self.event()
                    guard !self.world.isEnded, let key else { return errSecSuccess }
                    self.world.copy = World.Item(key: key.withUnsafeBytes { $0[0] }, stamp: stamp[0])
                    self.world.allowed.insert(stamp[0])
                    return errSecSuccess
                },
                // macOS keeps what another team made, and also what a Deck in another folder made.
                removeOriginal: {
                    if !self.world.isEnded, self.world.original?.isOurs == true, self.chooser.choose([true, false]) { self.world.original = nil }
                },
                removeOwn: { if !self.world.isEnded { self.world.copy = nil } }
            )
        }

        func makeSource() -> KeychainKeySource {
            world.isEnded = false
            world.hasRefused = false
            let source = KeychainKeySource(items: items, makeKey: {
                defer { self.world.nextKey += 1 }
                return KeychainKeySourceTests.key(self.world.nextKey)
            })
            self.source = source
            return source
        }
    }

    /// Every state of the items that a person can come with: from this Deck, an older one, or both in turn.
    private static let worlds: [World] = {
        var worlds: [World] = []
        for original in [nil, World.Item(key: 1, stamp: 1), World.Item(key: 1, stamp: 1, isOurs: false)] {
            for copy in [nil, World.Item(key: 1, stamp: 1), World.Item(key: 7, stamp: 7)] {
                // An older Deck that made a new original left the copy of the one before it.
                for sealed in [nil, original?.key, original == nil ? copy?.key : nil] {
                    var world = World(original: original, copy: copy, sealed: sealed)
                    if let copy { world.allowed = [copy.stamp] }
                    worlds.append(world)
                }
            }
        }
        return worlds
    }()

    /// `readings` in a row, with an event at every place, also between the readings.
    private static func explore(_ start: World, readings: Int, budget: Int) async -> Int {
        await Chooser.all { chooser in
            let keychain = Keychain(chooser, start, budget: budget)
            var source = keychain.makeSource()
            for _ in 0..<readings {
                let locks = keychain.world.locks
                let creating = keychain.world.sealed == nil && chooser.choose([false, true])
                let reading = await source.load(creating: creating)
                let world = keychain.world

                if world.isEnded {
                    source = keychain.makeSource()
                    continue
                }
                if case .success(let key?) = reading {
                    if let sealed = world.sealed, !world.isLost, key != Self.key(sealed) {
                        keychain.world.problems.append("a reading gave the wrong key")
                    }
                    if world.locks != locks, source.key != nil { keychain.world.problems.append("kept a key from before the lock") }
                } else if case .success(nil) = reading {
                    if world.sealed != nil, !world.isLost { keychain.world.problems.append("missed the key") }
                    if creating { keychain.world.problems.append("made no key") }
                }
                if world.sealed != nil, !world.isLost, world.original?.key != world.sealed, world.copy?.key != world.sealed {
                    keychain.world.problems.append("lost the key of the history")
                }
                keychain.event()
                if keychain.world.isEnded { source = keychain.makeSource() }

                // Encryption is turned off. The history is plain before the key goes.
                if source.key != nil, keychain.budget > 0, chooser.choose([false, true]) {
                    keychain.budget -= 1
                    keychain.world.sealed = nil
                    let isGone = await source.remove()
                    if isGone != (keychain.world.original == nil) { keychain.world.problems.append("told the wrong thing about the key") }
                    if source.key != nil { keychain.world.problems.append("kept a removed key") }
                    keychain.world.removed()
                }
            }
            let problems = keychain.world.problems
            #expect(problems.isEmpty, "\(problems) from \(start)")
        }
    }

    @Test("Every order of events around a reading keeps the key, gives the right one and asks no one twice")
    func everyOrderOfEvents() async {
        let runs = await withTaskGroup { group in
            for world in Self.worlds {
                group.addTask { await Self.explore(world, readings: 2, budget: 2) }
                group.addTask { await Self.explore(world, readings: 3, budget: 2) }
            }
            return await group.reduce(0, +)
        }
        #expect(runs == 589_163)
    }

    // MARK: - Callers at the same time

    /// Answers when the test lets it.
    private nonisolated final class SlowPerson: Sendable {
        let answer = DispatchSemaphore(value: 0)
        let isAsked = DispatchSemaphore(value: 0)
        let questions = OSAllocatedUnfairLock(initialState: 0)
        let isAllowed: Bool

        init(isAllowed: Bool) { self.isAllowed = isAllowed }

        var source: KeychainKeySource {
            KeychainKeySource(items: KeychainKeyItems(
                stamp: { .found(Data([1])) },
                original: {
                    self.questions.withLock { $0 += 1 }
                    self.isAsked.signal()
                    self.answer.wait()
                    return self.isAllowed ? .found(KeychainKeySourceTests.key(1)) : .failed(errSecUserCanceled)
                },
                addOriginal: { _ in errSecDuplicateItem }, own: { .missing }, ownMark: { .missing }, saveOwn: { _, _ in errSecSuccess },
                removeOriginal: {}, removeOwn: {}
            ))
        }

        func untilAsked() async {
            await withCheckedContinuation { continuation in
                DispatchQueue.global().async {
                    self.isAsked.wait()
                    continuation.resume()
                }
            }
        }
    }

    @Test("Many callers share one question and its answer", arguments: [true, false])
    func oneQuestionForAll(isAllowed: Bool) async {
        let person = SlowPerson(isAllowed: isAllowed)
        let source = person.source
        let callers = (0..<64).map { _ in Task { await source.load() } }
        // On threads of their own: Swift has only as many as there are cores, and the answer below needs one.
        let blocking = (0..<4).map { _ in
            Task {
                await withCheckedContinuation { continuation in
                    Thread.detachNewThread { continuation.resume(returning: source.waitForKey()) }
                }
            }
        }
        await person.untilAsked()
        try? await Task.sleep(for: .milliseconds(100))

        // The question is still open. Nothing that reads the memory waits for it.
        #expect(source.key == nil)
        #expect(!source.isRefused)
        source.askAgain()

        person.answer.signal()
        let expected: KeychainKeySource.Reading = isAllowed ? .success(Self.key(1)) : .failure(.refused)
        for caller in callers + blocking { #expect(await caller.value == expected) }
        #expect(person.questions.withLock { $0 } == 1)
        #expect(source.key == (isAllowed ? Self.key(1) : nil))
        #expect(source.isRefused == !isAllowed)
    }

    @Test("A wish to be asked again asks once")
    func askAgain() async {
        let person = SlowPerson(isAllowed: false)
        let source = person.source
        for round in 1...3 {
            source.askAgain()
            person.answer.signal()
            #expect(await source.load() == .failure(.refused))
            #expect(await source.load() == .failure(.refused))
            #expect(person.questions.withLock { $0 } == round)
        }
    }

    @Test("What cannot wait goes on without the key, and has it once the person allowed it")
    func limitedWait() async {
        let person = SlowPerson(isAllowed: true)
        let source = person.source
        #expect(await source.load(within: .milliseconds(20)) == nil)
        person.answer.signal()
        #expect(await source.load() == .success(Self.key(1)))
        #expect(await source.load(within: .seconds(60)) == Self.key(1))
        #expect(person.questions.withLock { $0 } == 1)
    }

    @Test("A quick answer is there within the limit")
    func quickAnswer() async {
        let person = SlowPerson(isAllowed: true)
        person.answer.signal()
        #expect(await person.source.load(within: .seconds(60)) == Self.key(1))
    }

    @Test("Whether there is a key can be told while macOS asks for it")
    func hasKeyWhileAsked() async {
        let person = SlowPerson(isAllowed: true)
        let source = person.source
        let caller = Task { await source.load() }
        await person.untilAsked()
        #expect(await source.hasKey())
        person.answer.signal()
        #expect(await caller.value == .success(Self.key(1)))
    }

    @Test("What needs the key at all costs has it after a refusal and a later yes, without a question of its own")
    func onceAllowed() async {
        nonisolated final class Mind: Sendable {
            let state = OSAllocatedUnfairLock(initialState: (isAllowing: false, questions: 0))
        }
        let mind = Mind()
        let source = KeychainKeySource(items: KeychainKeyItems(
            stamp: { .found(Data([1])) },
            original: {
                mind.state.withLock {
                    $0.questions += 1
                    return $0.isAllowing ? .found(Self.key(1)) : .failed(errSecUserCanceled)
                }
            },
            addOriginal: { _ in errSecDuplicateItem }, own: { .missing }, ownMark: { .missing }, saveOwn: { _, _ in errSecIO },
            removeOriginal: {}, removeOwn: {}
        ))
        let arrived = OSAllocatedUnfairLock(initialState: 0)
        let waiting = (0..<50).map { _ in
            Task {
                let key = await source.loadOnceAllowed()
                arrived.withLock { $0 += 1 }
                return key
            }
        }
        #expect(await source.load() == .failure(.refused))
        try? await Task.sleep(for: .milliseconds(50))
        #expect(arrived.withLock { $0 } == 0)
        #expect(mind.state.withLock { $0.questions } == 1)

        source.askAgain()
        mind.state.withLock { $0.isAllowing = true }
        #expect(await source.load() == .success(Self.key(1)))
        for caller in waiting { #expect(await caller.value == Self.key(1)) }
        #expect(await source.loadOnceAllowed() == Self.key(1))
        #expect(mind.state.withLock { $0.questions } == 2)

        // Also when there was no key at all, and when the screen locks while it is made.
        let store = Store(.init())
        let empty = store.source
        let first = Task { await empty.loadOnceAllowed() }
        try? await Task.sleep(for: .milliseconds(20))
        guard case .success(let made?) = await empty.load(creating: true) else {
            Issue.record("no key was made")
            return
        }
        #expect(await first.value == made)
    }

    /// Fails when two calls to the Keychain overlap. Run it with the Thread Sanitizer to find races.
    @Test("Everything at once from many threads keeps one call to the Keychain at a time")
    func everythingAtOnce() async {
        nonisolated struct Items { var original: UInt8? = 1, copy: (UInt8, UInt8)?, stamp: UInt8 = 1, running = 0, overlaps = 0 }
        let items = OSAllocatedUnfairLock(initialState: Items())
        @Sendable func step<Value: Sendable>(_ body: @Sendable (inout Items) -> Value) -> Value {
            items.withLock {
                $0.running += 1
                if $0.running > 1 { $0.overlaps += 1 }
            }
            defer { items.withLock { $0.running -= 1 } }
            return items.withLock(body)
        }
        let source = KeychainKeySource(items: KeychainKeyItems(
            stamp: { step { items in items.original.map { _ in .found(Data([items.stamp])) } ?? .missing } },
            original: { step { items in items.original.map { .found(Self.key($0)) } ?? .missing } },
            addOriginal: { key in
                step { items in
                    guard items.original == nil else { return errSecDuplicateItem }
                    items.original = key.withUnsafeBytes { $0[0] }
                    items.stamp &+= 1
                    return errSecSuccess
                }
            },
            own: { step { items in items.copy.map { .found((Self.key($0.0), Data([$0.1]))) } ?? .missing } },
            ownMark: { step { items in items.copy.map { .found((true, Data([$0.1]))) } ?? .missing } },
            saveOwn: { key, stamp in
                step { $0.copy = key.map { ($0.withUnsafeBytes { $0[0] }, stamp[0]) } }
                return errSecSuccess
            },
            removeOriginal: { step { $0.original = nil } },
            removeOwn: { step { $0.copy = nil } }
        ))
        await withTaskGroup { group in
            for worker in 0..<32 {
                group.addTask {
                    for round in 0..<200 {
                        switch (worker + round) % 8 {
                        case 0: source.forget()
                        case 1: source.askAgain()
                        case 2: _ = source.key
                        case 3: _ = await source.load(within: .milliseconds(1))
                        case 4 where round % 50 == 0: _ = await source.remove()
                        case 5 where round % 40 == 0: _ = await source.replace(with: Self.key(3))
                        case 6 where round % 10 == 0: _ = await source.loadOnceAllowed()
                        case 7 where round % 10 == 0: _ = await source.isStored(Self.key(3))
                        default: _ = await source.load(creating: true)
                        }
                    }
                }
            }
        }
        #expect(items.withLock { $0.overlaps } == 0)
        #expect(items.withLock { $0.running } == 0)
        guard case .success(.some) = await source.load(creating: true) else {
            Issue.record("no key is left")
            return
        }
    }

    // MARK: - Another key, no key

    /// The items, and how far macOS lets this team go with them.
    private nonisolated final class Store: Sendable {
        nonisolated struct Items {
            var original: SymmetricKey?
            var own: (key: SymmetricKey?, stamp: Data)?
            var isOurs = true, canSave = true, canRead = true
            var questions = 0
        }
        let items: OSAllocatedUnfairLock<Items>
        init(_ items: Items) { self.items = OSAllocatedUnfairLock(uncheckedState: items) }

        var source: KeychainKeySource {
            KeychainKeySource(items: KeychainKeyItems(
                stamp: { self.items.withLock { !$0.canRead ? .failed(errSecIO) : $0.original == nil ? .missing : .found(Data([1])) } },
                original: {
                    self.items.withLock {
                        if !$0.isOurs { $0.questions += 1 }
                        return $0.original.map { .found($0) } ?? .missing
                    }
                },
                addOriginal: { key in
                    self.items.withLock {
                        guard $0.canSave else { return errSecIO }
                        guard $0.original == nil else { return errSecDuplicateItem }
                        ($0.original, $0.isOurs) = (key, true)
                        return errSecSuccess
                    }
                },
                own: { self.items.withLockUnchecked { items in items.own.map { .found($0) } ?? .missing } },
                ownMark: { self.items.withLockUnchecked { items in items.own.map { .found(($0.key != nil, $0.stamp)) } ?? .missing } },
                saveOwn: { key, stamp in
                    self.items.withLockUnchecked {
                        guard $0.canSave else { return errSecIO }
                        $0.own = (key, stamp)
                        return errSecSuccess
                    }
                },
                removeOriginal: { self.items.withLock { if $0.isOurs { $0.original = nil } } },
                removeOwn: { self.items.withLockUnchecked { $0.own = nil } }
            ))
        }

        var original: SymmetricKey? { items.withLock { $0.original } }
        var own: (key: SymmetricKey?, stamp: Data)? { items.withLockUnchecked { $0.own } }
        var questions: Int { items.withLock { $0.questions } }
    }

    @Test("The key counts as stored only if the Keychain itself still has it and hands it out")
    func isStored() async {
        let store = Store(.init(original: Self.key(1)))
        let source = store.source
        #expect(await source.isStored(Self.key(1)))
        #expect(await !source.isStored(Self.key(2)))

        store.items.withLockUnchecked { ($0.original, $0.own) = (nil, nil) }
        #expect(source.key == Self.key(1))
        #expect(await !source.isStored(Self.key(1)))
        #expect(source.key == nil, "the memory goes on with a key that is stored nowhere")

        // It asks like every reading: once, and not after a refusal.
        let person = SlowPerson(isAllowed: false)
        let refused = person.source
        person.answer.signal()
        #expect(await !refused.isStored(Self.key(1)))
        #expect(refused.isRefused)
        #expect(await !refused.isStored(Self.key(1)))
        #expect(person.questions.withLock { $0 } == 1)
    }

    @Test("Removing the key removes both items and the memory")
    func remove() async {
        let store = Store(.init(original: Self.key(1)))
        let source = store.source
        #expect(await source.load() == .success(Self.key(1)))
        #expect(await source.remove())
        #expect(source.key == nil)
        #expect(store.original == nil && store.own == nil)
        #expect(await source.load() == .success(nil))
    }

    @Test("A key that macOS keeps stays the key, and nobody is asked for it again")
    func removeKeepsForeignKey() async {
        let store = Store(.init(original: Self.key(1), isOurs: false))
        let source = store.source
        #expect(await source.load() == .success(Self.key(1)))
        #expect(await !source.remove())
        #expect(source.key == nil)
        #expect(await source.load(creating: true) == .success(Self.key(1)))
        #expect(store.questions == 1)

        store.items.withLock { $0.canRead = false }
        #expect(await !source.remove())
        #expect(store.own != nil)
    }

    @Test("Another key or none takes the place of the stored one, also when macOS keeps the original", arguments: [true, false], [Self.key(2), nil])
    func replace(isOurs: Bool, key: SymmetricKey?) async {
        let store = Store(.init(original: Self.key(1), isOurs: isOurs))
        let source = store.source
        #expect(await source.hasKey())
        #expect(await source.load() == .success(Self.key(1)))
        let questions = store.questions

        #expect(await source.replace(with: key))
        #expect(await source.load() == .success(key))
        #expect(await source.hasKey() == (key != nil))
        #expect(store.original == (isOurs ? key : Self.key(1)))
        source.forget()
        #expect(await source.load() == .success(key))
        #expect(store.questions == questions, "asked for a key that was given up")

        // The original goes, by hand. What takes its place stays.
        store.items.withLock { $0.original = nil }
        #expect(await source.hasKey() == (key != nil))
        source.forget()
        #expect(await source.load() == .success(key))
    }

    @Test("Whether there is a key follows the item of the team only for its own original")
    func hasKey() async {
        #expect(await !Store(.init()).source.hasKey())
        #expect(await Store(.init(original: Self.key(1), own: (nil, Data([9])))).source.hasKey())
        #expect(await !Store(.init(original: Self.key(1), own: (nil, Data([1])))).source.hasKey())
    }

    @Test("A key that cannot be saved is reported, and a refusal ends with a new key")
    func replaceFails() async {
        for isOurs in [true, false] {
            let store = Store(.init(original: Self.key(1), isOurs: isOurs, canSave: false))
            #expect(await !store.source.replace(with: Self.key(3)))
        }
        #expect(await !Store(.init(original: Self.key(1), canRead: false)).source.replace(with: nil))

        let person = SlowPerson(isAllowed: false)
        let refused = person.source
        person.answer.signal()
        #expect(await refused.load() == .failure(.refused))
        _ = await refused.replace(with: Self.key(2))
        #expect(!refused.isRefused)
    }
}
