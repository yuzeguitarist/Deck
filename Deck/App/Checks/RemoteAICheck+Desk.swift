// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#if DEBUG
import DeckSync
import Foundation

extension RemoteAICheck.Phone {
    var desks: [RelayDesk] { sent.compactMap { if case .desk(let desk) = $0.message.body { desk } else { nil } } }
}

extension RemoteAICheck {
    /// A chat of the Mac on the phone.
    static func history() async throws {
        let phone = Phone()
        var chat = AIConversation(provider: .claude, model: "opus")
        var call = AIToolCall(tool: "search_clipboard", parameters: ["query": .string("tea")], approved: true)
        call.result = .object(["ok": .bool(true), "count": .number(2)])
        chat.append(.user(text: "What about tea?", attachments: [.text("Green tea")]))
        chat.append(.assistant(text: "I look."))
        chat.append(.assistant(text: "", toolCalls: [call]))
        chat.append(.tool(toolCallId: call.id, text: "secret raw result"))
        chat.append(.assistant(text: "Two clips are about tea."))
        try await AIConversationStore.shared.saveConversation(chat)

        let message = phone.message(.open(chat: chat.id.uuidString))
        phone.service.receive(message)
        phone.service.receive(message)
        let report = try await phone.end(of: message.id)
        try await pause(100)
        expect(phone.reports[message.id]?.count == 1, "a chat was sent twice")
        expect(report.state == .done && report.chat == chat.id.uuidString && report.title == "What about tea?", "the chat is \(report)")
        expect(report.entries.map(\.role) == [.person, .assistant, .tool, .assistant], "the entries are \(report.entries.map(\.role))")
        expect(report.entries.map(\.text) == ["What about tea?", "I look.", AIToolPresentation(call).title, "Two clips are about tea."], "the texts are \(report.entries)")
        expect(report.entries[0].detail == "Green tea" && report.entries[2].detail == "tea" && report.entries[2].outcome == .done, "the details are \(report.entries)")
        expect(phone.interrupted.isEmpty, "reading a chat was written down as a request")
        let missing = try await phone.end(of: phone.post(.open(chat: UUID().uuidString)))
        expect(missing.state == .failed && missing.problem?.isEmpty == false, "a chat that is gone is \(missing)")
    }

    static func longChats() async throws {
        let phone = Phone()
        var chat = AIConversation(provider: .claude, model: "opus")
        for number in 0..<150 {
            chat.append(.user(text: "Question \(number)"))
            chat.append(.assistant(text: "Answer \(number)"))
        }
        try await AIConversationStore.shared.saveConversation(chat)
        let many = try await phone.end(of: phone.post(.open(chat: chat.id.uuidString)))
        expect(many.entries.count == 201 && many.entries[0].text == "…" && many.entries[1].text == "Question 50" && many.entries.last?.text == "Answer 149",
            "\(many.entries.count) entries from \(many.entries.prefix(2).map(\.text)) to \(many.entries.last?.text ?? "")")

        // What arrives is never larger than 500 KB, which `take` checks with every message.
        let piece = String(repeating: "\"Zeile\"\n中文/", count: 2_000)
        let long = phone.ask("Write a lot", .text("The beginning. "), .text(piece), .text(piece), .text(piece), .text(piece), .text(piece), .text(piece), .text(piece),
            .text(piece), .text(piece), .text(piece), .text(piece), .text(piece), .text(piece), .text(piece), .text(piece), .text(piece), .text("The end."))
        let end = try await phone.end(of: long)
        let text = end.entries.last?.text ?? ""
        expect(end.state == .done && end.entries.first?.text == "…" && text.hasSuffix("The end.") && text.utf8.count > 300_000,
            "\(end.entries.map(\.text.utf8.count)) bytes of a long answer are shown")
        let script = AIToolCall(tool: "write_clipboard", parameters: ["text": .string(String(repeating: "line\n", count: 100_000))])
        DeckUserDefaults.aiPermissionMode = .ask
        defer { DeckUserDefaults.aiPermissionMode = .full }
        let request = phone.ask("Save a lot", .text(piece + piece + piece + piece + piece + piece + piece + piece + piece), .call(script), .text("Saved."))
        let question = try await phone.question(in: request)
        expect(question.lines.last?.kind == .warning && question.lines.count > 1_000, "a long question does not say that it is cut")
        phone.permit(question, in: request, .deny)
        _ = try await phone.end(of: request)
    }

    /// The question is about clips that both devices have.
    static func clips() async throws {
        let clip = try await addClip("The wifi password is on the fridge")
        let phone = Phone()
        let request = phone.ask("Where is it?", clips: [clip.uniqueId], .text("On the fridge."))
        let end = try await phone.end(of: request)
        expect(end.state == .done && end.entries[0].detail?.contains("wifi") == true, "the question is \(String(describing: end.entries.first))")
        let question = model.received.last { $0.role == .user }
        expect(question?.serializedTextForProvider().contains("The wifi password is on the fridge") == true, "the model did not get the clip")
        expect(question?.content.attachments.first?.sourceItemId == clip.id.map(String.init), "the clip is not the one of this Mac")
        let only = phone.ask("", clips: [clip.uniqueId], .text("A clip."))
        expect(try await phone.end(of: only).state == .done, "a clip without words was not asked about")
        let asked = model.requests
        let lost = try await phone.end(of: phone.ask("And this?", clips: ["/etc/passwd"], .text("?")))
        expect(lost.state == .failed && lost.problem?.isEmpty == false && model.requests == asked, "a clip that is not here is \(lost)")
    }

    static func models() async throws {
        let command = String(repeating: "first line\n  second line\n", count: 16)
        var answer = RemoteAnswer()
        answer.use(AIToolCall(tool: "copy_to_pasteboard", parameters: ["text": .string(command)], arguments: "provider metadata"))
        expect(answer.entries.first?.detail == command, "a command lost its whitespace or included provider metadata")
        let large = AIToolCall(tool: "copy_to_pasteboard", parameters: ["text": .string(String(repeating: "内", count: 10_000))])
        answer.use(large)
        let limited = answer.entries.last?.detail ?? ""
        expect(limited.hasSuffix("…") && !limited.contains("�") && limited.utf8.count <= 20_004, "a long command split a character")
        expect(RemoteAIDesk.currentModel("no-longer-listed", for: .claude) != "no-longer-listed", "an obsolete account default came back")
        expect(RemoteAIDesk.currentModel("custom", for: .compatible) == "custom", "an unlisted deployment was changed")
        let phone = Phone()
        let selection = AIAccountStore.shared.selection
        func chat(_ report: RelayReport) async throws -> AIConversation {
            try await AIService.shared.loadConversation(id: UUID(uuidString: report.chat ?? "") ?? UUID())
        }
        let first = try await phone.end(of: phone.ask("Hello", .text("Hello.")))
        expect(try await chat(first).model == "opus", "a new chat is not with the model of the Mac")
        let haiku = RelayModel(provider: "claude", model: "haiku", name: "", providerName: "")
        let named = try await phone.end(of: phone.ask("Hello", model: haiku, .text("Hello.")))
        expect(try await chat(named).model == "haiku", "the model that was chosen on the phone was not used")
        let next = try await phone.end(of: phone.ask("Go on", in: named.chat, .text("Yes.")))
        expect(try await chat(next).model == "haiku", "the chat did not keep its model")
        // The provider must see the question's choice, including an explicit return to Auto.
        var requested = haiku
        for effort in ["low", "", "max", nil] as [String?] {
            requested.requestedEffort = effort
            let reply = try await phone.end(of: phone.ask("Hello", in: named.chat, model: requested, .text("Yes.")))
            expect(reply.state == .done && model.receivedEffort == (effort ?? selection.effort), "the provider ran with the wrong effort")
        }
        expect(AIAccountStore.shared.selection == selection, "the phone changed the model of the Mac")
        requested.requestedEffort = "unsupported"
        let before = model.requests
        let rejected = try await phone.end(of: phone.ask("Hello", model: requested, .text("?")))
        expect(rejected.state == .failed && rejected.problem?.isEmpty == false && model.requests == before, "unsupported effort reached the provider")
        var fixed = RelayModel(provider: "claude", model: "sonnet", name: "", providerName: "")
        fixed.requestedEffort = ""
        let auto = try await phone.end(of: phone.ask("Hello", model: fixed, .text("Yes.")))
        expect(auto.state == .done && model.receivedEffort == "", "Auto failed on a model without effort levels")
        let asked = model.requests
        fixed.requestedEffort = "high"
        let unavailable = try await phone.end(of: phone.ask("Hello", model: fixed, .text("?")))
        expect(unavailable.state == .failed && model.requests == asked, "an unavailable effort reached the provider")
        for unknown in [RelayModel(provider: "claude", model: "gpt", name: "", providerName: ""), RelayModel(provider: "chatgpt", model: "gpt-6.2-sol", name: "", providerName: "")] {
            let end = try await phone.end(of: phone.ask("Hello", model: unknown, .text("?")))
            expect(end.state == .failed && end.problem?.isEmpty == false && model.requests == asked, "a model that the Mac does not have is \(end)")
        }
    }

    static func desk() async throws {
        for number in 0..<45 {
            var chat = AIConversation(provider: .claude, model: "opus")
            chat.append(.user(text: "Chat \(number)"))
            try await AIConversationStore.shared.saveConversation(chat)
        }
        let phone = Phone()
        phone.service.disconnect()
        phone.service.timing.deskDelay = .milliseconds(100)
        phone.service.timing.deskPause = .milliseconds(400)
        let before = phone.desks.count
        phone.connect()
        try await wait("the desk") { phone.desks.count == before + 1 }
        guard let desk = phone.desks.last else { return }
        expect(desk.models.map(\.model) == AIModelCatalog.claudeCode.map(\.id) && desk.models.allSatisfy { $0.provider == "claude" && $0.providerName == "Claude" }, "the models are \(desk.models)")
        expect(desk.selected?.model == "opus" && desk.selected?.name == "Claude Opus", "the selected model is \(String(describing: desk.selected))")
        expect(desk.chats.count == 40 && zip(desk.chats, desk.chats.dropFirst()).allSatisfy { $0.updated >= $1.updated }, "there are \(desk.chats.count) chats")
        expect(phone.sent.last?.message.to == "", "the desk is not for everyone")

        // Several changes at once are one message, and the next one waits.
        var chat = AIConversation(provider: .claude, model: "opus")
        chat.append(.user(text: "A chat for the desk"))
        try await AIConversationStore.shared.saveConversation(chat)
        AIAccountStore.shared.select(AIModelChoice(provider: .claude, model: "sonnet"))
        try await wait("the changed desk") { phone.desks.count == before + 2 }
        expect(phone.desks.last?.selected?.model == "sonnet" && phone.desks.last?.chats.first?.title == "A chat for the desk", "the desk did not follow")
        AIAccountStore.shared.select(AIModelChoice(provider: .claude, model: "opus", effort: "high"))
        try await wait("the next desk") { phone.desks.count == before + 3 }
        let times = phone.sent.filter { if case .desk = $0.message.body { true } else { false } }.suffix(3).map(\.at)
        expect(zip(times, times.dropFirst()).allSatisfy { $0.duration(to: $1) >= .milliseconds(399) }, "desks came faster than they should")
        // What changes nothing is not sent.
        NotificationCenter.default.post(name: .aiConversationChanged, object: chat.id)
        // The deferred integrity check writes its timestamp on the database maintenance queue.
        let manager = DeckSQLManager.shared
        await withCheckedContinuation { done in
            manager.dbBackgroundQueue.async {
                UserDefaults.standard.set(Date(), forKey: manager.integrityCheckLastRunKey)
                done.resume()
            }
        }
        try await pause(700)
        expect(phone.desks.count == before + 3, "the same desk was sent again")

        let mode = DeckUserDefaults.aiPermissionMode
        defer { DeckUserDefaults.aiPermissionMode = mode }
        let key = PrefKey.aiPermissionMode.rawValue
        let next: AIPermissionMode = mode == .ask ? .auto : .ask
        await Task.detached { DeckUserDefaults.storage.set(next.rawValue, forKey: key) }.value
        try await wait("the mode changed off the main actor") { phone.desks.last?.mode?.rawValue == next.rawValue }
    }

    /// The Mac looks for messages often while somebody waits, and then less.
    static func attention() async throws {
        let phone = Phone()
        phone.service.timing.attention = .milliseconds(200)
        expect(phone.paces == [.watch], "the paces are \(phone.paces)")
        let before = model.holdCount
        let request = phone.ask("Hello", .text("Wait"), .hold)
        let hold = try await waitForHold(after: before)
        try await pause(500)
        expect(phone.paces.last == .live, "the Mac does not look for an answer while it waits for one")
        try model.goOn(hold)
        _ = try await phone.end(of: request)
        try await wait("less attention") { phone.paces.last == .watch }
        phone.service.disconnect()
        expect(phone.paces.last == .off, "the Mac looks for messages without a connection")
    }

    // MARK: - Sending

    private struct Unreachable: Error {}

    /// A way that takes its time and fails as often as it is told to.
    private actor Channel: RelayChannel {
        private(set) var arrived: [RelayMessage] = []
        private(set) var tries = 0
        private var failures: Int
        private let delay: Duration

        init(failures: Int = 0, delay: Duration = .zero) {
            self.failures = failures
            self.delay = delay
        }

        func send(_ message: RelayMessage) async throws {
            tries += 1
            try await Task.sleep(for: delay)
            guard failures == 0 else {
                failures -= 1
                throw Unreachable()
            }
            arrived.append(message)
        }

        var revisions: [Int] { arrived.compactMap { if case .report(let report) = $0.body { report.revision } else { nil } } }
    }

    static func post() async throws {
        func report(_ revision: Int, _ state: RelayReport.State = .running) -> RelayMessage {
            RelayMessage(from: Phone.mac, to: Phone.name, body: .report(RelayReport(request: "r", revision: revision, state: state)))
        }
        // A phone nearby gets everything at once. iCloud is slow and gets the newest, the last one last.
        let (near, slow) = (Channel(), Channel(delay: .milliseconds(120)))
        let post = RemoteAIPost(nearby: near, cloud: slow, pause: .milliseconds(100), retry: .milliseconds(50))
        let start = ContinuousClock.now
        for revision in 1...20 {
            await post.send(report(revision))
            try await pause(10)
        }
        expect(start.duration(to: .now) < .milliseconds(1_500), "iCloud held the reports up")
        await post.send(report(21, .done))
        let (direct, stored) = (await near.revisions, await slow.revisions)
        expect(direct == Array(1...21), "nearby came \(direct)")
        expect(stored.last == 21 && stored == stored.sorted() && stored.count < 8, "in iCloud came \(stored)")

        // Without a connection the end is tried until it arrives, and `send` waits for that.
        let offline = Channel(failures: 3)
        let patient = RemoteAIPost(nearby: Channel(failures: .max), cloud: offline, pause: .milliseconds(20), retry: .milliseconds(20))
        await patient.send(report(1))
        await patient.send(report(2, .done))
        let (kept, tries) = (await offline.revisions, await offline.tries)
        expect(kept == [2] && tries == 4, "after a lost connection came \(kept) in \(tries) tries")

        // Without iCloud a phone nearby gets everything once, and one that is away gets the end when it is back.
        let only = Channel()
        let withoutCloud = RemoteAIPost(nearby: only, cloud: nil, pause: .milliseconds(20), retry: .milliseconds(20))
        for revision in 1...5 { await withoutCloud.send(report(revision)) }
        await withoutCloud.send(report(6, .done))
        try await pause(100)
        let once = await only.revisions
        expect(once == Array(1...6), "without iCloud came \(once)")
        let away = Channel(failures: 4)
        let waiting = RemoteAIPost(nearby: away, cloud: nil, pause: .milliseconds(20), retry: .milliseconds(20))
        await waiting.send(report(7, .done))
        let late = await away.revisions
        expect(late == [7], "a phone that was away got \(late)")

        // After the end of sync nothing is tried again but the end of a request.
        let gone = Channel(failures: 5)
        let ended = RemoteAIPost(nearby: Channel(failures: .max), cloud: gone, pause: .milliseconds(20), retry: .milliseconds(20))
        await ended.send(RelayMessage(from: Phone.mac, to: "", body: .desk(RelayDesk(models: [], selected: nil, chats: []))))
        await ended.send(report(1))
        await ended.stop()
        let before = await gone.tries
        try await pause(150)
        let after = await gone.tries
        expect(after <= before, "a message was tried \(after - before) times after the end")
    }
}
#endif
