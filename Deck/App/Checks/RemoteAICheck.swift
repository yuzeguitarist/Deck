// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#if DEBUG
// Questions from another device, for isolated debug runs (DECK_MEMOPT_SCENARIO=remote-ai).
// The real service answers with the real AI engine, a script takes the place of the model, and the
// messages are handed over here instead of through iCloud. Every step of DeckSync/Spec/Relay.tla is
// taken, also late, twice and after a crash. Chats are saved under the home folder, so the run needs
// CFFIXED_USER_HOME set to a folder of its own; preferences are put back.

import AppKit
import DeckSync
import IOKit.pwr_mgt

@MainActor
enum RemoteAICheck {
    struct Failure: Error, CustomStringConvertible {
        var description: String
    }

    static let model = AIChatWindowCheck.StandInModel()
    private static var problems: [String] = []

    static func run() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let home = environment["CFFIXED_USER_HOME"], !home.isEmpty, environment["DECK_MEMOPT_PASTEBOARD"] != nil else {
            throw Failure(description: "set CFFIXED_USER_HOME to an empty folder and DECK_MEMOPT_PASTEBOARD to a name; chats are saved and things are copied")
        }
        let domain = Bundle.main.bundleIdentifier ?? ""
        let savedPreferences = UserDefaults.standard.persistentDomain(forName: domain)
        defer {
            UserDefaults.standard.setPersistentDomain(savedPreferences ?? [:], forName: domain)
            CFPreferencesAppSynchronize(domain as CFString)
        }
        NSApp.setActivationPolicy(.accessory)
        UserDefaults.standard.set(true, forKey: "aiAccountsMigrated")
        DeckUserDefaults.aiConnectedProviders = [AIProviderType.claude.rawValue]
        DeckUserDefaults.aiPermissionMode = .full
        DeckUserDefaults.remoteAIEnabled = false
        DeckUserDefaults.remoteAIWhenLocked = false
        // A provider can stop advertising effort levels after the phone queued a question.
        let catalog = AIModelCatalog.claudeCode.map { $0.id == "sonnet" ? AIModelInfo(id: $0.id, name: $0.name) : $0 }
        AIModelCatalogCache.store(catalog, for: .claude)
        AIAccountStore.shared.select(AIModelChoice(provider: .claude, model: "opus", effort: "high"))
        AIService.shared.setProviderForTesting(model, for: .claude)

        let steps: [(String, () async throws -> Void)] = [
            ("switched off", switchedOff), ("delivery", delivery), ("answer", answer), ("pace", pace), ("once", once), ("late", late), ("stop", stop),
            ("failure", failure), ("approval", approval), ("strict approval", strictApproval), ("questions at once", questionsAtOnce),
            ("away", away), ("crash", crash), ("disk", disk), ("busy chat", busyChat), ("history", history), ("long chats", longChats), ("protected history", protectedHistory),
            ("clips", clips), ("models", models), ("desk", desk), ("switching off", switchingOff), ("looking for messages", attention), ("post", post)
        ]
        for (name, step) in steps {
            let known = problems.count
            do {
                try await step()
            } catch {
                problems.append("\(error)")
            }
            for problem in problems[known...] { print("REMOTE_AI_PROBLEM \(name): \(problem)") }
            print("REMOTE_AI \(name): \(problems.count == known ? "passed" : "FAILED")")
            // A step that failed can leave an answer running with the model held, and the steps share the model.
            // The next one that holds it could wait for its own answer forever.
            guard problems.count == known else { break }
        }
        AIService.shared.resetProvidersForTesting()
        guard problems.isEmpty else { throw Failure(description: "\(problems.count) problems") }
    }

    static func expect(_ condition: Bool, _ problem: @autoclosure () -> String, line: Int = #line) {
        if !condition { problems.append("\(problem()) (line \(line))") }
    }

    static func wait(_ what: String, seconds: Double = 8, line: Int = #line, until condition: () -> Bool) async throws {
        let end = ContinuousClock.now + .seconds(seconds)
        while !condition() {
            guard ContinuousClock.now < end else { throw Failure(description: "waited in vain: \(what) (line \(line))") }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    static func waitForHold(after previous: Int, line: Int = #line) async throws -> Int {
        try await model.waitForHold(after: previous, timeout: .seconds(8), line: line)
    }

    static func pause(_ milliseconds: Int) async throws {
        try await Task.sleep(for: .milliseconds(milliseconds))
    }

    /// Adds a clip to the isolated history.
    static func addClip(_ text: String) async throws -> ClipboardItem {
        let item = ClipboardItem(
            pasteboardType: .string, data: Data(text.utf8), previewData: Data(text.utf8), timestamp: Int64(Date().timeIntervalSince1970),
            appPath: "/System/Applications/Notes.app", appName: "Notes", searchText: text, contentLength: text.utf16.count, tagId: -1)
        item.id = await DeckSQLManager.shared.insert(item: item, scheduleSemanticEmbedding: false)
        guard item.id ?? 0 > 0 else { throw Failure(description: "could not store a clip") }
        return item
    }

    static func hasClip(_ item: ClipboardItem) async -> Bool {
        await DeckDataStore.shared.fetchItem(uniqueId: item.uniqueId) != nil
    }

    static func deletion(of item: ClipboardItem) -> AIToolCall {
        AIToolCall(tool: "delete_clipboard", parameters: ["item_ids": .array([.number(Double(item.id ?? 0))])])
    }

    /// Whether this process keeps the Mac from going to sleep.
    static var keepsAwake: Bool {
        var all: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&all) == kIOReturnSuccess, let held = all?.takeRetainedValue() as? [NSNumber: [[String: Any]]] else { return false }
        return held[NSNumber(value: getpid())]?.contains { $0[kIOPMAssertionTypeKey] as? String == kIOPMAssertionTypePreventUserIdleSystemSleep } ?? false
    }

    // MARK: - The other device

    /// A phone and the way between it and a Mac whose Deck was just opened.
    @MainActor
    final class Phone {
        static let mac = "mac"
        static let name = "phone"

        let service = RemoteAIService()
        var isNearby = true
        /// How long a report takes to arrive.
        var delay = Duration.zero
        private(set) var paces: [RelayPace] = []
        private(set) var sent: [(message: RelayMessage, at: ContinuousClock.Instant)] = []
        private(set) var views: [String: RelayView] = [:]
        /// What was shown, also what came too late to count.
        private(set) var reports: [String: [RelayReport]] = [:]

        init(isOn: Bool = true, approval: Duration = .seconds(60)) {
            DeckUserDefaults.remoteAIEnabled = isOn
            service.timing.approval = approval
            service.timing.nearbyPause = .milliseconds(30)
            connect()
        }

        func connect() {
            service.connect(RemoteAIService.Connection(
                device: Self.mac,
                isNearby: { [weak self] in self?.isNearby == true && $0 == Self.name },
                setPace: { [weak self] in self?.paces.append($0) },
                send: { [weak self] in await self?.carry($0) }))
        }

        private func carry(_ message: RelayMessage) async {
            // Nothing stops a report that is under way. The last one is faster than those before.
            if delay > .zero, case .report(let report) = message.body, !report.state.isFinal { await Task { [delay] in _ = try? await Task.sleep(for: delay) }.value }
            take(message)
        }

        private func take(_ message: RelayMessage) {
            guard let data = try? JSONEncoder().encode(message), data.count <= 500_000, let copy = try? JSONDecoder().decode(RelayMessage.self, from: data) else {
                expect(false, "a message is too large or cannot be read")
                return
            }
            expect(copy.from == Self.mac, "a message is from \(copy.from)")
            sent.append((copy, .now))
            guard case .report(let report) = copy.body else { return }
            expect(copy.to == Self.name, "a report goes to \(copy.to)")
            if let before = reports[report.request]?.last {
                expect(report.revision > before.revision, "the revision went from \(before.revision) to \(report.revision)")
            }
            reports[report.request, default: []].append(report)
            views[report.request, default: RelayView()].see(report)
        }

        func report(_ request: String) -> RelayReport? { views[request]?.report }
        func state(_ request: String) -> RelayReport.State? { report(request)?.state }

        /// The texts of what the person sees, without the question itself.
        func texts(_ request: String) -> [String] { report(request)?.entries.dropFirst().map(\.text) ?? [] }

        func message(_ body: RelayMessage.Body, sent: Date = Date()) -> RelayMessage {
            RelayMessage(from: Self.name, to: Self.mac, sent: sent, body: body)
        }

        @discardableResult
        func post(_ body: RelayMessage.Body) -> String {
            let message = message(body)
            service.receive(message)
            return message.id
        }

        func ask(_ text: String, in chat: String? = nil, clips: [String] = [], model: RelayModel? = nil, _ script: AIChatWindowCheck.StandInModel.Step...) -> String {
            RemoteAICheck.model.script = script
            return post(.ask(RelayQuestion(text: text, chat: chat, clips: clips, model: model)))
        }

        func end(of request: String, line: Int = #line) async throws -> RelayReport {
            try await wait("the end of a request", line: line) { self.state(request)?.isFinal == true }
            guard let report = report(request) else { throw Failure(description: "there is no report (line \(line))") }
            return report
        }

        func question(in request: String, after last: String? = nil, line: Int = #line) async throws -> RelayApproval {
            try await wait("a question", line: line) { self.report(request)?.question.map { $0.id != last } == true }
            guard let question = report(request)?.question else { throw Failure(description: "there is no question (line \(line))") }
            return question
        }

        func permit(_ question: RelayApproval, in request: String, _ answer: RelayPermit.Answer) {
            post(.permit(RelayPermit(request: request, question: question.id, answer: answer)))
        }

        /// Reads the file that is there when Deck is opened again.
        var interrupted: [String] {
            var saved = try? RemoteRequests.load()
            return saved?.ledger.recover(now: Date()) ?? []
        }
    }
}
#endif
