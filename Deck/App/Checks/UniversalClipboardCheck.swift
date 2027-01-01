// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#if DEBUG
// Universal Clipboard check for isolated debug runs (DECK_MEMOPT_SCENARIO=universal-clipboard).
// Puts texts on the isolated pasteboard that are marked as another device's and arrive seconds after they are
// asked for, and fails when the main thread waits for one, when Deck does not record one that arrives, when
// pasting a clip waits for one that has not arrived, when Deck asks again after an answer that was slow, when it
// asks for one that it would not record, or when a later copy that sync brought meanwhile is lost.

import AppKit

/// Gives its text late, as a device does that is slow to reach, or nothing, as one that is not reached. It is asked
/// on the thread that reads.
private nonisolated final class LateText: NSObject, NSPasteboardItemDataProvider, @unchecked Sendable {
    private let text: String?
    private let delay: TimeInterval
    private let lock = NSLock()
    private var asked = 0

    init(_ text: String?, after delay: TimeInterval) {
        self.text = text
        self.delay = delay
    }

    /// How often it was asked.
    var requests: Int { lock.withLock { asked } }

    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
        lock.withLock { asked += 1 }
        Thread.sleep(forTimeInterval: delay)
        if let text { item.setString(text, forType: type) }
    }
}

@MainActor
enum UniversalClipboardCheck {
    struct Failure: Error, CustomStringConvertible {
        var description: String
    }

    private static let service = ClipboardService.shared
    private static var pasteboard: NSPasteboard { service.pasteboard }
    private static var problems: [String] = []
    private static var providers: [LateText] = []
    /// The longest time for which the main thread did nothing.
    private static var longestPause = 0.0
    private static var lastBeat = ProcessInfo.processInfo.systemUptime

    static func run(manager: DeckSQLManager) async throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["DECK_MEMOPT_PASTEBOARD"] != nil, environment["CFFIXED_USER_HOME"] != nil else {
            throw Failure(description: "set DECK_MEMOPT_PASTEBOARD to a name and CFFIXED_USER_HOME to an empty folder; the check writes to the clipboard")
        }
        let domain = Bundle.main.bundleIdentifier ?? ""
        let savedPreferences = UserDefaults.standard.persistentDomain(forName: domain)
        defer {
            UserDefaults.standard.setPersistentDomain(savedPreferences ?? [:], forName: domain)
            CFPreferencesAppSynchronize(domain as CFString)
        }
        NSApp.setActivationPolicy(.accessory)
        DeckUserDefaults.soundEnabled = false
        DeckUserDefaults.isPaused = false
        DeckUserDefaults.universalClipboardPausedUntil = 0

        let beat = Timer(timeInterval: 0.02, repeats: true) { _ in
            MainActor.assumeIsolated {
                let now = ProcessInfo.processInfo.systemUptime
                longestPause = max(longestPause, now - lastBeat)
                lastBeat = now
            }
        }
        RunLoop.main.add(beat, forMode: .common)
        defer { beat.invalidate() }

        try await recording(manager)
        try await duringRead(manager)
        try await waiting(manager)
        try await laterCopy(manager)
        try await empty(manager)
        try await fulfilledElsewhere(manager)
        for stage in ResetStage.allCases { try await resetDuringRecheck(manager, at: stage) }
        try await mixed()
        try await pasting()
        try await asking()
        try await discarding(manager)
        try await givingUp(manager)
        try await losing()

        for problem in problems { print("UNIVERSAL_CLIPBOARD_PROBLEM \(problem)") }
        guard problems.isEmpty else { throw Failure(description: "\(problems.count) problems") }
    }

    private static func expect(_ condition: Bool, _ problem: String) {
        if !condition { problems.append(problem) }
    }

    @discardableResult private static func put(_ text: String?, after delay: TimeInterval, marker: String? = nil) -> LateText {
        let provider = LateText(text, after: delay)
        providers.append(provider)
        let item = NSPasteboardItem()
        item.setDataProvider(provider, forTypes: [.string])
        item.setData(Data([1]), forType: .universalClipboard)
        if let marker { item.setData(Data(), forType: NSPasteboard.PasteboardType(marker)) }
        pasteboard.clearContents()
        pasteboard.writeObjects([item])
        return provider
    }

    private static func isRecorded(_ text: String, _ manager: DeckSQLManager) async -> Bool {
        let items = await manager.preparePresentationItems(await manager.fetchListPage(limit: 10, cursor: nil)) ?? []
        return items.contains { $0.searchText == text }
    }

    private static func rest() {
        longestPause = 0
        lastBeat = ProcessInfo.processInfo.systemUptime
    }

    /// Text that has already arrived on this Mac still reaches history.
    private static func recording(_ manager: DeckSQLManager) async throws {
        let text = "From the other device \(UUID().uuidString)"
        service.changeCount = pasteboard.changeCount
        rest()
        let item = NSPasteboardItem()
        item.setString(text, forType: .string)
        item.setData(Data([1]), forType: .universalClipboard)
        pasteboard.clearContents()
        pasteboard.writeObjects([item])
        await service.checkForChanges()
        var isRecorded = false
        for _ in 0..<60 where !isRecorded {
            try await Task.sleep(for: .milliseconds(250))
            isRecorded = await Self.isRecorded(text, manager)
        }
        expect(isRecorded, "a text of another device was not recorded")
        expect(longestPause < 0.5, "the main thread waited \(longestPause) s for a text of another device")
    }

    /// Once the pasteboard is busy, even looking up its change count can make the main thread wait.
    private static func duringRead(_ manager: DeckSQLManager) async throws {
        let before = pasteboard.changeCount
        let text = "Local copy \(UUID().uuidString)"
        service.changeCount = before
        service.universalClipboardFetch = (before, .underWay)
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        expect(ClipboardService.shouldAvoidSynchronousUniversalClipboardRead(), "checked a busy pasteboard before the worker returned")
        await service.checkForChangesIfPasteboardChanged()
        await service.checkForChanges()
        expect(service.changeCount == before, "polled while the worker was in the pasteboard")
        service.universalClipboardFetch = (before, .givenUp)
        await service.checkForChanges()
        for _ in 0..<40 {
            if await isRecorded(text, manager) { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        expect(await isRecorded(text, manager), "a new local copy was lost during an earlier read")
    }

    /// Timing alone cannot tell whether an automatic read would make the system fetch the data.
    private static func waiting(_ manager: DeckSQLManager) async throws {
        let text = "Not here yet \(UUID().uuidString)"
        service.changeCount = pasteboard.changeCount
        let provider = put(text, after: 0.1)
        await service.checkForChanges()
        try await Task.sleep(for: .seconds(3.5))
        for _ in 0..<4 { await service.checkForChanges() }
        expect(provider.requests == 0, "automatic capture requested a promised remote text")
        expect(!(await isRecorded(text, manager)), "a remote promise reached history before it arrived")
        expect(ClipboardService.shouldAvoidSynchronousUniversalClipboardRead(), "first paste did not wait for the remote text")
        let arrived = await MemOptBenchmark.wait(4) { !ClipboardService.shouldAvoidSynchronousUniversalClipboardRead() }
        expect(arrived && provider.requests == 1, "an explicit paste did not fetch exactly once")
        try await Task.sleep(for: .milliseconds(500))
        expect(await isRecorded(text, manager), "an explicitly fetched text did not reach history")
    }

    /// The person pastes, and while the text is on its way sync brings what was copied after it.
    private static func laterCopy(_ manager: DeckSQLManager) async throws {
        let text = "On its way \(UUID().uuidString)"
        let later = "Copied later \(UUID().uuidString)"
        service.changeCount = pasteboard.changeCount
        put(text, after: 1)
        let count = pasteboard.changeCount
        await service.checkForChanges()
        let isLeft = await MemOptBenchmark.wait(6) { service.universalClipboardUnrecorded == count }
        expect(isLeft && ClipboardService.shouldAvoidSynchronousUniversalClipboardRead(), "the text is not on its way")
        service.receive(
            ClipboardItem(
                pasteboardType: .string, data: Data(later.utf8), previewData: nil, timestamp: Int64(Date().timeIntervalSince1970),
                appPath: "", appName: "", searchText: later, contentLength: later.utf16.count), copied: .now)
        expect(pasteboard.changeCount == count, "a busy pasteboard was written")
        let isPlaced = await MemOptBenchmark.wait(4) { pasteboard.changeCount != count && pasteboard.string(forType: .string) == later }
        expect(isPlaced, "a later copy that came while a text was on its way is lost")
        for _ in 0..<40 {
            if await isRecorded(text, manager) { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        expect(await isRecorded(text, manager), "the text that was on its way did not reach history")
    }

    /// A provider can immediately refuse a request. The remote marker by itself is not a clip.
    private static func empty(_ manager: DeckSQLManager) async throws {
        let before = await manager.count()
        service.changeCount = pasteboard.changeCount
        let provider = put(nil, after: 0)
        await service.checkForChanges()
        _ = ClipboardService.shouldAvoidSynchronousUniversalClipboardRead()
        try await Task.sleep(for: .seconds(3.5))
        for _ in 0..<4 {
            await service.checkForChanges()
            expect(ClipboardService.shouldAvoidSynchronousUniversalClipboardRead(), "a fast refusal counted as local data")
        }
        expect(provider.requests == 1, "a refused promise was requested \(provider.requests) times")
        expect(await manager.count() == before, "a marker with no payload made a history row")
    }

    /// Another app can fulfil a promise without replacing the clipboard.
    private static func fulfilledElsewhere(_ manager: DeckSQLManager) async throws {
        let text = "Local now \(UUID().uuidString)"
        service.changeCount = pasteboard.changeCount
        let provider = put(text, after: 0)
        let count = pasteboard.changeCount
        await service.checkForChanges()
        try await Task.sleep(for: .seconds(3.5))
        expect(provider.requests == 0, "an untouched promise was read")
        expect(pasteboard.string(forType: .string) == text && pasteboard.changeCount == count, "the test did not fulfil the same generation")
        try await Task.sleep(for: .seconds(3.5))
        expect(await isRecorded(text, manager), "locally fulfilled text was missed")
        expect(provider.requests == 1, "fulfilment was requested more than once")
    }

    private enum ResetStage: CaseIterable { case deferred, inspecting, rechecking }

    private static func resetDuringRecheck(_ manager: DeckSQLManager, at stage: ResetStage) async throws {
        let text = "Before reset \(UUID().uuidString)"
        let item = NSPasteboardItem()
        item.setString(text, forType: .string)
        item.setData(Data([1]), forType: .universalClipboard)
        pasteboard.clearContents()
        pasteboard.writeObjects([item])
        let count = pasteboard.changeCount
        service.changeCount = stage == .rechecking ? count : count - 1
        service.universalClipboardUnrecorded = stage == .rechecking ? count : nil
        if stage == .deferred {
            await service.checkForChanges()
        } else {
            // Reset before the worker's result can reach the main actor.
            _ = service.hasFetchedUniversalClipboard(changeCount: count)
        }
        DeckDataStore.shared.cancelInFlightTasksForReset()
        expect(service.universalClipboardUnrecorded == nil, "a reset kept the pending remote copy")
        if stage == .deferred {
            try await Task.sleep(for: .seconds(3))
            await service.checkForChangesIfPasteboardChanged()
        }
        let ended = await MemOptBenchmark.wait(3) { service.universalClipboardFetch?.state != .underWay }
        try await Task.sleep(for: .milliseconds(500))
        expect(ended && service.changeCount == count && service.universalClipboardUnrecorded == nil, "a reset left a remote copy pending")
        expect(!(await isRecorded(text, manager)), "a remote copy returned to history after reset")
    }

    /// A slow first representation must never let a second promise through to the main thread.
    private static func mixed() async throws {
        let first = LateText("Slow text", after: 4.2)
        let second = LateText("<b>text</b>", after: 0.1)
        providers += [first, second]
        let item = NSPasteboardItem()
        item.setDataProvider(first, forTypes: [.string])
        item.setDataProvider(second, forTypes: [.html])
        item.setData(Data([1]), forType: .universalClipboard)
        service.changeCount = pasteboard.changeCount
        pasteboard.clearContents()
        pasteboard.writeObjects([item])
        await service.checkForChanges()
        try await Task.sleep(for: .seconds(3.5))
        expect(first.requests == 0 && second.requests == 0, "one of two promises was read automatically")
        _ = ClipboardService.shouldAvoidSynchronousUniversalClipboardRead()
        try await Task.sleep(for: .seconds(5))
        expect(first.requests == 1 && second.requests == 0, "a second promise was read after a slow answer")
        expect(ClipboardService.shouldAvoidSynchronousUniversalClipboardRead(), "an unresolved representation reached the main thread")
        _ = await MemOptBenchmark.wait(3) { service.universalClipboardFetch?.state != .underWay }
        expect(second.requests == 0, "a partial result requested another promise on retry")
        let count = pasteboard.changeCount
        expect(pasteboard.data(forType: .html) != nil && pasteboard.changeCount == count, "the second format was not fulfilled in place")
        let ready = await MemOptBenchmark.wait(3) { !ClipboardService.shouldAvoidSynchronousUniversalClipboardRead() }
        expect(ready && first.requests == 1 && second.requests == 1, "a partial result stayed blocked after both formats arrived")
        DeckUserDefaults.universalClipboardPausedUntil = 0
    }

    /// The text of the other device is not here yet. A clip is pasted over it at once.
    private static func pasting() async throws {
        let clip = ClipboardItem(
            pasteboardType: .string, data: Data("A clip of this Mac".utf8), previewData: nil, timestamp: Int64(Date().timeIntervalSince1970),
            appPath: "", appName: "", searchText: "A clip of this Mac", contentLength: 18)
        put("Never asked for", after: 4)
        let start = ProcessInfo.processInfo.systemUptime
        let didPaste = service.paste(clip)
        let time = ProcessInfo.processInfo.systemUptime - start
        expect(didPaste && pasteboard.string(forType: .string) == "A clip of this Mac", "a clip was not pasted over a text of another device")
        expect(service.lastPastedChangeCount == pasteboard.changeCount, "paste receipt lost its write revision")
        let revision = pasteboard.clearContents()
        pasteboard.setString("Deck copy", forType: .string)
        pasteboard.clearContents()
        pasteboard.setString("Replacement", forType: .string)
        expect(!service.markPasteboardWrite(startedAt: revision), "a newer copy received Deck's receipt")
        expect(pasteboard.string(forType: .string) == "Replacement" && pasteboard.data(forType: service.deckPasteboardType) == nil,
               "a newer copy was modified by Deck")
        expect(time < 0.5, "pasting waited \(time) s for a text of another device")
        try await Task.sleep(for: .milliseconds(300))
    }

    /// Whoever asks whether the pasteboard can be read hears no until the text is here, and yes then.
    private static func asking() async throws {
        service.changeCount = pasteboard.changeCount
        rest()
        put("Asked for \(UUID().uuidString)", after: 1)
        expect(ClipboardService.shouldAvoidSynchronousUniversalClipboardRead(), "a text of another device that is not here may be read")
        let isHere = await MemOptBenchmark.wait(10) { !ClipboardService.shouldAvoidSynchronousUniversalClipboardRead() }
        expect(isHere, "a text of another device never counts as here")
        expect(longestPause < 0.5, "the main thread waited \(longestPause) s while it was asked about a text of another device")
    }

    /// A password of the other device. Deck would keep none of it, so it does not ask for it.
    private static func discarding(_ manager: DeckSQLManager) async throws {
        let secret = "Secret \(UUID().uuidString)"
        DeckUserDefaults.ignoreSensitiveContent = true
        service.changeCount = pasteboard.changeCount
        let provider = put(secret, after: 0.2, marker: "org.nspasteboard.ConcealedType")
        await service.checkForChanges()
        // Longer than Deck waits before it looks at a clipboard of another device at all.
        try await Task.sleep(for: .seconds(4))
        await service.checkForChanges()
        try await Task.sleep(for: .seconds(1))
        expect(provider.requests == 0, "Deck asked for a password of another device")
        expect(!(await isRecorded(secret, manager)), "a password of another device was recorded")
    }

    /// A text takes six seconds: the other device is hard to reach. Deck asks for it once, keeps it when it is here,
    /// and asks for nothing more by itself, until the person pastes and that works.
    private static func givingUp(_ manager: DeckSQLManager) async throws {
        let slow = "Slow \(UUID().uuidString)"
        service.changeCount = pasteboard.changeCount
        rest()
        let first = put(slow, after: 6)
        await service.checkForChanges()
        _ = ClipboardService.shouldAvoidSynchronousUniversalClipboardRead()
        try await Task.sleep(for: .seconds(10))
        expect(first.requests == 1, "a slow text of another device was asked for \(first.requests) times")
        expect(await isRecorded(slow, manager), "a text of another device that came late was not recorded")
        expect(!ClipboardService.shouldAvoidSynchronousUniversalClipboardRead(), "a text that came late cannot be read")
        expect(DeckUserDefaults.universalClipboardPausedUntil > Date().timeIntervalSince1970 + 3600, "a slow answer did not stop Deck asking")

        let next = "Next \(UUID().uuidString)"
        let second = put(next, after: 0.2)
        await service.checkForChanges()
        try await Task.sleep(for: .seconds(4))
        expect(second.requests == 0, "Deck asked for a text of another device although the last answer was slow")
        expect(!(await isRecorded(next, manager)), "a text that Deck did not ask for was recorded")
        expect(longestPause < 0.5, "the main thread waited \(longestPause) s for a slow text of another device")

        expect(ClipboardService.shouldAvoidSynchronousUniversalClipboardRead(), "a text that Deck did not ask for may be read")
        let isHere = await MemOptBenchmark.wait(10) { !ClipboardService.shouldAvoidSynchronousUniversalClipboardRead() }
        expect(isHere && second.requests == 1, "pasting did not ask for the text once: \(second.requests)")
        expect(DeckUserDefaults.universalClipboardPausedUntil == 0, "a quick answer did not let Deck ask again")
        var isRecorded = false
        for _ in 0..<20 where !isRecorded {
            try await Task.sleep(for: .milliseconds(250))
            isRecorded = await Self.isRecorded(next, manager)
        }
        expect(isRecorded, "a text that the person pasted from another device was not recorded")
    }

    /// The other device is not reached, and nothing comes. Deck gives that copy up: it asked once, and does not ask
    /// again when the person pastes.
    private static func losing() async throws {
        service.changeCount = pasteboard.changeCount
        rest()
        let lost = put(nil, after: 4.5)
        await service.checkForChanges()
        _ = ClipboardService.shouldAvoidSynchronousUniversalClipboardRead()
        try await Task.sleep(for: .seconds(7))
        expect(lost.requests == 1, "a text that never came was asked for \(lost.requests) times")
        expect(ClipboardService.shouldAvoidSynchronousUniversalClipboardRead(), "a text that never came may be read")
        try await Task.sleep(for: .seconds(1))
        expect(lost.requests == 1, "pasting asked again for a text that never came: \(lost.requests)")
        expect(DeckUserDefaults.universalClipboardPausedUntil > Date().timeIntervalSince1970 + 3600, "a text that never came did not stop Deck asking")
        expect(longestPause < 0.5, "the main thread waited \(longestPause) s for a text that never came")
    }
}
#endif
