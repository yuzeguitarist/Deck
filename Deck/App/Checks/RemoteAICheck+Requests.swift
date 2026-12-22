// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#if DEBUG
import DeckSync
import Foundation

extension RemoteAICheck {
    /// Without the switch nothing runs, and a question that was refused does not run later either.
    static func switchedOff() async throws {
        let phone = Phone(isOn: false)
        let mode = DeckUserDefaults.aiPermissionMode
        let selection = AIAccountStore.shared.selection
        let other = RelayModel(provider: "claude", model: "sonnet", name: "", providerName: "")
        phone.post(.settings(RelaySettings(mode: .ask, model: other, effort: "")))
        expect(DeckUserDefaults.aiPermissionMode == mode, "a disabled Mac changed its permissions")
        expect(AIAccountStore.shared.selection == selection, "a disabled Mac changed its model")
        let asked = model.requests
        let question = phone.message(.ask(RelayQuestion(text: "Hello")))
        phone.service.receive(question)
        expect(try await phone.end(of: question.id).state == .refused, "a question was not refused")
        let chat = phone.post(.open(chat: UUID().uuidString))
        expect(try await phone.end(of: chat).state == .refused, "a chat was not refused")
        expect(phone.paces.allSatisfy { $0 == .off }, "a Mac that takes no questions looks for them")

        let later = Phone()
        later.service.receive(question)
        try await pause(150)
        expect(later.report(question.id) == nil, "a refused question ran after the switch was turned on")
        expect(model.requests == asked, "the model was asked")
    }

    static func answer() async throws {
        let clip = try await addClip("Invoice B42, due 12 December: 1,280.00 EUR")
        let phone = Phone()
        let search = AIToolCall(tool: "search_clipboard", parameters: ["query": .string("invoice")])
        let before = model.holdCount
        let request = phone.ask("Where is the invoice?", .text("I look "), .text("for it.\n\n"), .call(search), .hold, .text("It is "), .text("B42."))
        try await wait("the first report") { phone.reports[request]?.isEmpty == false }
        let first = phone.reports[request]?.first
        expect(first?.state == .running && first?.entries.map(\.text) == ["Where is the invoice?"], "the first report is \(String(describing: first))")
        let hold = try await waitForHold(after: before)
        expect(keepsAwake, "the Mac can fall asleep while it answers")
        expect(phone.interrupted == [request], "the request is not written down while it runs")
        try await wait("the search") { phone.texts(request).count == 2 }
        try model.goOn(hold)

        let end = try await phone.end(of: request)
        expect(end.state == .done && end.problem == nil && end.question == nil, "the end is \(end.state), \(end.problem ?? "")")
        expect(end.entries.map(\.role) == [.person, .assistant, .tool, .assistant], "the entries are \(end.entries.map(\.role))")
        let shown = AIToolPresentation(search)
        expect(phone.texts(request) == ["I look for it.", shown.title, "It is B42."], "the texts are \(phone.texts(request))")
        expect(end.entries[2].tool == "search_clipboard" && end.entries[2].detail == "invoice" && end.entries[2].outcome == .done, "the tool is \(end.entries[2])")
        expect(phone.reports[request]?.contains { $0.entries.last?.role == .tool } == true, "the tool was not shown while the answer went on")
        for report in phone.reports[request] ?? [] {
            expect(end.entries.map(\.id).starts(with: report.entries.map(\.id)), "entries changed their ids")
        }

        let instructions = model.received.filter { $0.role == .system }.map(\.content.text).joined()
        expect(instructions.contains("asking from their iPhone"), "the model does not know where the person is")
        expect(!model.tools.contains("queue_clipboard") && model.tools.contains("search_clipboard") && model.tools.contains("list_tags"), "the tools are \(model.tools)")
        guard let id = end.chat.flatMap(UUID.init(uuidString:)) else { throw Failure(description: "the answer has no chat") }
        let saved = try await AIService.shared.loadConversation(id: id)
        expect(saved.title == end.title && saved.lastAnswer?.hasSuffix("It is B42.") == true, "the chat was not saved: \(saved.title)")
        try await wait("the file") { phone.interrupted.isEmpty }
        try await wait("sleep") { !keepsAwake }

        // The same chat goes on at once.
        let next = phone.ask("And when is it due?", in: end.chat, .text("12 December."))
        let second = try await phone.end(of: next)
        expect(second.chat == end.chat && phone.texts(next) == ["12 December."], "the chat did not go on: \(second)")
        expect(try await AIService.shared.loadConversation(id: id).messages.filter { $0.role == .user }.count == 2, "the second question is not in the chat")
        _ = clip
    }

    /// A fast answer becomes few reports, and more when the phone is close.
    static func pace() async throws {
        let phone = Phone()
        phone.service.timing.nearbyPause = .milliseconds(150)
        for (isNearby, least) in [(true, 150), (false, 900)] {
            phone.isNearby = isNearby
            let start = ContinuousClock.now
            let words = (0..<200).map { AIChatWindowCheck.StandInModel.Step.text("word\($0) ") }
            model.script = words.flatMap { [$0, .pause(5)] }
            let request = phone.post(.ask(RelayQuestion(text: "Many words")))
            _ = try await phone.end(of: request)
            let times = phone.sent.filter { if case .report(let report) = $0.message.body { report.request == request } else { false } }.map(\.at)
            expect(start.duration(to: times[0]) < .milliseconds(500), "the first report took \(start.duration(to: times[0]))")
            // The last one does not wait.
            for (one, next) in zip(times, times.dropFirst()).dropLast() {
                expect(one.duration(to: next) >= .milliseconds(least - 1), "two reports came within \(one.duration(to: next))")
            }
            let most = Int(start.duration(to: .now) / .milliseconds(least)) + 3
            expect((3...most).contains(times.count), "\(times.count) reports, nearby: \(isNearby)")
            expect(phone.texts(request).first?.hasSuffix("word199") == true, "the end is missing")
        }

        // Where messages take long, the end still comes last: `take` looks at the revisions.
        phone.delay = .milliseconds(80)
        phone.service.timing.cloudPause = .milliseconds(20)
        model.script = [.text("One "), .pause(50), .text("two "), .pause(50), .text("three.")]
        let slow = phone.post(.ask(RelayQuestion(text: "Slowly")))
        _ = try await phone.end(of: slow)
        try await pause(250)
        expect(phone.reports[slow]?.last?.state == .done && phone.texts(slow) == ["One two three."], "something came after the end")
    }

    /// Copies of a question do not run, not even after Deck was opened again.
    static func once() async throws {
        let phone = Phone()
        let asked = model.requests
        model.script = [.text("Once.")]
        let question = phone.message(.ask(RelayQuestion(text: "How often?")))
        phone.service.receive(question)
        phone.service.receive(question)
        _ = try await phone.end(of: question.id)
        phone.service.receive(question)
        try await wait("the file") { phone.interrupted.isEmpty }
        let later = Phone()
        later.service.receive(question)
        try await pause(150)
        expect(model.requests == asked + 1, "the question ran \(model.requests - asked) times")
        expect(later.report(question.id) == nil, "a copy was answered")
        // What is for another device or comes from this one is left alone.
        later.service.receive(RelayMessage(from: Phone.name, to: "other", body: .ask(RelayQuestion(text: "Hello"))))
        later.service.receive(RelayMessage(from: Phone.name, to: "", body: .ask(RelayQuestion(text: "Hello"))))
        try await pause(50)
        expect(model.requests == asked + 1, "a message for another device was taken")
    }

    static func late() async throws {
        let phone = Phone()
        let asked = model.requests
        let question = phone.message(.ask(RelayQuestion(text: "Anybody there?")), sent: Date(timeIntervalSinceNow: -RelayLedger.patience - 5))
        phone.service.receive(question)
        expect(try await phone.end(of: question.id).state == .expired, "a late question did not expire")
        let chat = phone.message(.open(chat: UUID().uuidString), sent: Date(timeIntervalSinceNow: -RelayLedger.patience - 5))
        phone.service.receive(chat)
        try await pause(100)
        expect(phone.report(chat.id) == nil, "a chat was sent to nobody")
        expect(model.requests == asked, "a late question ran")
    }

    static func stop() async throws {
        let phone = Phone()
        let asked = model.requests
        // Before the question.
        let early = phone.message(.ask(RelayQuestion(text: "Too late")))
        phone.post(.stop(request: early.id))
        expect(try await phone.end(of: early.id).state == .stopped, "a stop before its question was not answered")
        phone.service.receive(early)
        try await pause(100)
        expect(model.requests == asked, "a question ran that was stopped before")

        // While the answer is written.
        let request = phone.ask("Tell me a story", .text("Once upon a time"), .hold, .text(" there was more."))
        try await wait("the beginning") { phone.texts(request) == ["Once upon a time"] }
        phone.post(.stop(request: request))
        // The next question comes at once and finds what was written.
        let next = phone.ask("Go on", in: phone.report(request)?.chat, .text("There was a clipboard."))
        let end = try await phone.end(of: request)
        expect(end.state == .stopped && phone.texts(request) == ["Once upon a time"], "the stopped answer is \(end)")
        expect(try await phone.end(of: next).state == .done, "the chat did not go on after a stop: \(phone.report(next)?.problem ?? "")")
        expect(model.received.contains { $0.role == .assistant && $0.content.text == "Once upon a time" }, "the beginning was lost")
        // A stop after the end changes nothing.
        phone.post(.stop(request: next))
        try await pause(100)
        expect(phone.reports[next]?.last?.state == .done, "a finished answer was stopped")

        // Before the model is asked at all.
        let quick = phone.ask("Never mind", .hold)
        phone.post(.stop(request: quick))
        expect(try await phone.end(of: quick).state == .stopped, "a quick stop did not count")
        try await wait("the file") { phone.interrupted.isEmpty }
        try await wait("sleep") { !keepsAwake }
    }

    static func failure() async throws {
        let phone = Phone()
        let request = phone.ask("Hello", .text("Well"), .fail(AIProviderError.httpStatus(429, "rate limited")))
        let end = try await phone.end(of: request)
        expect(end.state == .failed && end.problem?.isEmpty == false && phone.texts(request) == ["Well"], "the failure is \(end)")
        let empty = phone.ask("  \n", .text("?"))
        expect(try await phone.end(of: empty).state == .failed, "a question without words was asked")
        let lost = phone.ask("Hello", in: UUID().uuidString, .text("?"))
        expect(try await phone.end(of: lost).problem == NSLocalizedString("找不到此对话。", comment: "DeckClip: no such chat"), "a chat that is gone went on")
    }

    /// Deck ends while it answers. The next one says so and does not try again.
    static func crash() async throws {
        let clip = try await addClip("A clip that survives a crash")
        let phone = Phone()
        let asked = model.requests
        model.script = [.text("I delete it."), .call(deletion(of: clip))]
        let question = phone.message(.ask(RelayQuestion(text: "Delete the clip")))
        phone.service.receive(question)
        let approval = try await phone.question(in: question.id)
        let before = phone.report(question.id)
        phone.service.quit()
        let count = phone.sent.count
        try await pause(5)

        let next = Phone()
        try await wait("the report about the crash") { next.reports[question.id] != nil }
        guard let end = next.report(question.id), let before else { throw Failure(description: "there is no report") }
        expect(end.state == .failed && end.problem?.isEmpty == false && end.question == nil, "the end is \(end)")
        expect(end.chat == before.chat && end.chat != nil, "the chat is unknown after a crash")
        expect(end.entries.first?.text == "Delete the clip", "the entries are \(end.entries)")
        var view = RelayView()
        view.see(before)
        expect(view.see(end), "the phone does not take the report after a crash")
        next.service.receive(question)
        next.permit(approval, in: question.id, .allow)
        try await pause(200)
        expect(model.requests == asked + 1, "the question ran again after a crash")
        expect(next.reports[question.id]?.count == 1, "there was more after the end")
        expect(phone.sent.count == count, "Deck still sent something after it quit")
        expect(await hasClip(clip), "an answer from before a crash deleted a clip")
        expect(Phone().interrupted.isEmpty, "the crash is reported again")
    }

    /// Nothing starts that cannot be written down, and a file that cannot be read counts as if everything had run.
    static func disk() async throws {
        let file = URL(fileURLWithPath: DeckSQLManager.shared.getStorageDirectory()).appendingPathComponent("RemoteRequests.json")
        try? FileManager.default.removeItem(at: file)
        let phone = Phone()
        let asked = model.requests
        try FileManager.default.createDirectory(at: file.appendingPathComponent("in the way"), withIntermediateDirectories: true)
        let request = phone.ask("Hello", .text("Hello."))
        let end = try await phone.end(of: request)
        expect(end.state == .failed && end.problem?.isEmpty == false, "the end is \(end)")
        expect(model.requests == asked, "a question ran that was not written down")
        try FileManager.default.removeItem(at: file)

        try Data("{".utf8).write(to: file)
        let question = phone.message(.ask(RelayQuestion(text: "Did this run?")))
        try await pause(20)
        let next = Phone()
        next.service.receive(question)
        expect(try await next.end(of: question.id).state == .expired, "a question ran that may have run before")
        expect(model.requests == asked, "a question ran that may have run before")
        expect(try await next.end(of: next.ask("Hello", .text("Hello."))).state == .done, "new questions do not run")
    }

    /// An answer in Deck's own window is not interrupted from outside. The person at the Mac may interrupt one for the phone.
    static func busyChat() async throws {
        let phone = Phone()
        let before = model.holdCount
        model.script = [.text("From the window"), .hold, .text(", whole.")]
        let (chat, stream) = try await AIService.shared.sendUserMessage(text: "Asked on the Mac", in: nil)
        let hold = try await waitForHold(after: before)
        let asked = model.requests
        let request = phone.post(.ask(RelayQuestion(text: "Asked on the phone", chat: chat.id.uuidString)))
        let end = try await phone.end(of: request)
        expect(end.state == .failed && end.problem?.contains("Mac") == true && end.chat == chat.id.uuidString, "the end is \(end)")
        expect(model.requests == asked && AIService.shared.isAnswering(chat.id), "the answer on the Mac was interrupted")
        try model.goOn(hold)
        try await wait("the Mac's answer to end") { !AIService.shared.isAnswering(chat.id) }
        var text = ""
        for try await event in stream { if case .done(let message) = event { text = message.content.text } }
        expect(text == "From the window, whole.", "the answer on the Mac is \(text)")

        let remote = phone.ask("Asked on the phone", in: chat.id.uuidString, .text("For the phone"), .hold)
        _ = try await waitForHold(after: hold)
        try await wait("the phone's answer") { phone.texts(remote) == ["For the phone"] }
        model.script = [.text("From the window again.")]
        let saved = try await AIService.shared.loadConversation(id: chat.id)
        let (_, second) = try await AIService.shared.sendUserMessage(text: "Asked on the Mac again", in: saved)
        expect(try await phone.end(of: remote).state == .stopped, "the phone was not told that its answer ended")
        try await wait("the second Mac answer to end") { !AIService.shared.isAnswering(chat.id) }
        for try await _ in second {}
    }

    static func protectedHistory() async throws {
        let phone = Phone()
        let chat = try await phone.end(of: phone.ask("Before", .text("Before."))).chat
        MemOptIsolation.isProtected = true
        defer {
            MemOptIsolation.isProtected = false
            DeckUserDefaults.remoteAIWhenLocked = false
        }
        let asked = model.requests
        let locked = try await phone.end(of: phone.ask("Locked?", .text("No.")))
        expect(locked.state == .failed && locked.problem?.contains("Mac") == true && model.requests == asked, "a locked history was read: \(locked)")
        let opened = try await phone.end(of: phone.post(.open(chat: chat ?? "")))
        expect(opened.state == .failed && opened.entries.isEmpty, "a chat was sent while the history was locked")
        phone.service.isHistoryOpen = { true }
        expect(try await phone.end(of: phone.ask("Unlocked?", .text("Yes."))).state == .done, "an open history could not be used")
        phone.service.isHistoryOpen = { false }
        DeckUserDefaults.remoteAIWhenLocked = true
        expect(try await phone.end(of: phone.ask("Allowed?", .text("Yes."))).state == .done, "the switch for a locked history does nothing")
        expect(try await phone.end(of: phone.post(.open(chat: chat ?? ""))).state == .done, "the switch for a locked history does nothing for chats")
    }
}
#endif
