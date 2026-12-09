// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#if DEBUG
import DeckSync
import Foundation

extension RemoteAICheck {
    /// While nobody looks at the phone, the Mac reports a question and the end, and holds the words back
    /// until somebody looks again.
    static func away() async throws {
        expect(RemoteAIService.Timing().approval == .seconds(10 * 60), "the Mac waits \(RemoteAIService.Timing().approval) for an answer")
        let phone = Phone()
        let clip = try await addClip("A clip to delete while nobody looks")
        let request = phone.ask(
            "Delete it", .text("I look for it. "), .hold, .text("Here it is."), .hold, .call(deletion(of: clip)), .hold, .text("Deleted."), .hold,
            .text(" Done"), .hold, .text("."))
        // Somebody who asks looks.
        try await wait("the words") { phone.texts(request) == ["I look for it."] }
        phone.post(.presence(RelayPresence(.away, number: 2)))
        var count = phone.reports[request]?.count ?? 0
        model.goOn()
        try await wait("the model") { model.isHolding }
        try await pause(150)
        expect(phone.reports[request]?.count == count, "words went to a phone that nobody looks at")
        // Messages about presence come in any order.
        phone.post(.presence(RelayPresence(.looking, number: 1)))
        try await pause(150)
        expect(phone.reports[request]?.count == count, "an older message about presence counted")
        phone.post(.presence(RelayPresence(.looking, number: 3)))
        try await wait("what was held back") { phone.texts(request) == ["I look for it. Here it is."] }

        // A question goes out also while nobody looks, and so does the news that it went.
        phone.post(.presence(RelayPresence(.away, number: 4)))
        count = phone.reports[request]?.count ?? 0
        model.goOn()
        let question = try await phone.question(in: request)
        expect(phone.reports[request]?.count == count + 1, "\((phone.reports[request]?.count ?? 0) - count) reports came with a question")
        phone.permit(question, in: request, .allow)
        try await wait("the question to go") { phone.report(request)?.question == nil }
        try await pause(100)
        expect(phone.reports[request]?.count == count + 2, "\((phone.reports[request]?.count ?? 0) - count) reports came for a question")
        // An answer is no sign that somebody looks: the phone sends answers again from the background.
        count = phone.reports[request]?.count ?? 0
        model.goOn()
        try await wait("the model") { model.isHolding }
        try await pause(150)
        expect(phone.reports[request]?.count == count, "words went to a phone that nobody looks at after an answer")
        expect(await !hasClip(clip), "an allowed deletion did not happen")

        // Somebody who opens a chat looks. Older messages about presence still do not count.
        _ = try await phone.end(of: phone.post(.open(chat: phone.report(request)?.chat ?? "")))
        try await wait("what was held back") { phone.texts(request).last == "Deleted." }
        phone.post(.presence(RelayPresence(.away, number: 4)))
        model.goOn()
        try await wait("the words after an older message about presence") { phone.texts(request).last == "Deleted. Done" }

        // The end goes out while nobody looks.
        phone.post(.presence(RelayPresence(.away, number: 5)))
        count = phone.reports[request]?.count ?? 0
        model.goOn()
        let end = try await phone.end(of: request)
        expect(end.state == .done && phone.texts(request).last == "Deleted. Done." && phone.reports[request]?.count == count + 1, "the end is \(end)")

        // Nobody answers: the question goes after its time, and the phone is told so.
        let quick = Phone(approval: .milliseconds(300))
        let kept = try await addClip("A clip that nobody allows to delete")
        let unanswered = quick.ask("Delete it", .call(deletion(of: kept)), .hold, .text("Then not."))
        _ = try await quick.question(in: unanswered)
        quick.post(.presence(RelayPresence(.away, number: 2)))
        try await wait("the end of the wait") { quick.report(unanswered).map { $0.question == nil } == true }
        model.goOn()
        let denied = try await quick.end(of: unanswered)
        expect(denied.entries.last?.text == "Then not.", "the end is \(denied)")
        expect(await hasClip(kept), "a deletion happened that nobody allowed")
    }
}
#endif
