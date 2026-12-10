// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#if DEBUG
import DeckSync
import Foundation

extension RemoteAICheck {
    /// The Mac never asks in its own chats here. From the phone it still asks before it deletes.
    static func approval() async throws {
        let phone = Phone()
        let allowed = try await addClip("First clip to delete")
        var request = phone.ask("Delete it", .call(deletion(of: allowed)), .text("Done."))
        var question = try await phone.question(in: request)
        expect(question.destroys && !question.title.isEmpty, "the question is \(question)")
        expect(question.lines == [RelayApproval.Line(kind: .removed, text: "First clip to delete")], "the question does not say what is deleted: \(question.lines)")
        expect(phone.report(request)?.entries.last?.outcome == .running, "the tool that waits is \(String(describing: phone.report(request)?.entries.last))")
        // Answers to other questions do not count.
        phone.post(.permit(RelayPermit(request: request, question: "another", answer: .allow)))
        phone.post(.permit(RelayPermit(request: "another", question: question.id, answer: .allow)))
        try await pause(150)
        expect(await hasClip(allowed), "an answer to another question counted")
        expect(phone.state(request) == .running, "the answer did not wait")
        phone.permit(question, in: request, .allow)
        var end = try await phone.end(of: request)
        expect(end.state == .done && end.question == nil && end.entries[1].outcome == .done, "the end is \(end)")
        expect(await !hasClip(allowed), "an allowed deletion did not happen")

        let kept = try await addClip("Second clip to keep")
        request = phone.ask("Delete it", .call(deletion(of: kept)), .text("Then not."))
        question = try await phone.question(in: request)
        phone.permit(question, in: request, .deny)
        // The person changes their mind too late.
        phone.permit(question, in: request, .allow)
        end = try await phone.end(of: request)
        expect(end.state == .done && end.entries[1].outcome == .denied && phone.texts(request).last == "Then not.", "the end is \(end)")
        expect(await hasClip(kept), "a denied deletion happened")

        // A stop counts as no.
        request = phone.ask("Delete it", .call(deletion(of: kept)), .text("Done."))
        question = try await phone.question(in: request)
        phone.post(.stop(request: request))
        expect(try await phone.end(of: request).question == nil, "a stopped request still asks")
        phone.permit(question, in: request, .allow)
        try await pause(150)
        expect(await hasClip(kept), "a deletion happened after a stop")

        // Nobody answers, and then somebody does.
        let quick = Phone(approval: .milliseconds(300))
        let before = model.holdCount
        request = quick.ask("Delete it", .call(deletion(of: kept)), .hold, .text("Then not."))
        question = try await quick.question(in: request)
        try await wait("the end of the wait") { quick.report(request)?.entries.last?.outcome == .denied }
        expect(quick.report(request)?.question == nil, "a question stays on the phone after its time")
        quick.permit(question, in: request, .allow)
        try await pause(150)
        let hold = try await waitForHold(after: before)
        try model.goOn(hold)
        end = try await quick.end(of: request)
        expect(end.entries[1].outcome == .denied, "a question without an answer ended with \(String(describing: end.entries[1].outcome))")
        expect(await hasClip(kept), "a late answer counted")

        // An approval for the chat counts once, and one that was given on the Mac does not count.
        let (one, two) = (try await addClip("Third clip"), try await addClip("Fourth clip"))
        request = phone.ask("Delete both", .call(deletion(of: one)), .call(deletion(of: two)), .text("Done."))
        question = try await phone.question(in: request)
        phone.permit(question, in: request, .allowInChat)
        question = try await phone.question(in: request, after: question.id)
        guard let chat = phone.report(request)?.chat.flatMap(UUID.init) else { throw Failure(description: "the report names no chat") }
        AIToolService.shared.toolsAllowedInChat[chat] = ["delete_clipboard"]
        phone.permit(question, in: request, .deny)
        end = try await phone.end(of: request)
        let left = [await hasClip(one), await hasClip(two)]
        expect(left == [false, true], "an approval for the chat counted again: \(left)")
        request = phone.ask("Delete it", in: chat.uuidString, .call(deletion(of: two)), .text("Then not."))
        phone.permit(try await phone.question(in: request), in: request, .deny)
        _ = try await phone.end(of: request)
        expect(await hasClip(two), "an approval that was given on the Mac counted on the phone")
    }

    /// A Mac that is set to ask before every change does so on the phone, too.
    static func strictApproval() async throws {
        DeckUserDefaults.aiPermissionMode = .ask
        defer { DeckUserDefaults.aiPermissionMode = .full }
        let phone = Phone()
        let write = AIToolCall(tool: "write_clipboard", parameters: ["text": .string("A note\nin two lines")])
        let request = phone.ask("Save a note", .call(write), .text("Saved."))
        let question = try await phone.question(in: request)
        expect(!question.destroys, "saving a note is shown as something that cannot be taken back")
        expect(question.lines.map(\.kind) == [.added, .added] && question.lines.map(\.text) == ["A note", "in two lines"], "the lines are \(question.lines)")
        phone.permit(question, in: request, .allow)
        expect(try await phone.end(of: request).entries[1].outcome == .done, "an allowed change did not happen")

        DeckUserDefaults.aiPermissionMode = .full
        let free = phone.ask("Save a note", .call(AIToolCall(tool: "write_clipboard", parameters: ["text": .string("Another note")])), .text("Saved."))
        _ = try await phone.end(of: free)
        expect(phone.reports[free]?.allSatisfy { $0.question == nil } == true, "a change that can be taken back was asked about")
    }

    /// The person sees one question at a time.
    static func questionsAtOnce() async throws {
        let phone = Phone()
        var clips: [ClipboardItem] = []
        for number in 1...3 { clips.append(try await addClip("Clip \(number) of three")) }
        let request = phone.ask("Delete all three", .together(clips.map(deletion)), .text("Done."))
        var last: String?
        var seen: [String] = []
        for answer in [RelayPermit.Answer.allow, .deny, .allow] {
            let question = try await phone.question(in: request, after: last)
            seen.append(question.lines.first?.text ?? "")
            phone.permit(question, in: request, answer)
            last = question.id
        }
        let end = try await phone.end(of: request)
        expect(Set(seen) == Set(clips.map(\.searchText)), "the questions were \(seen)")
        for clip in clips {
            expect(await hasClip(clip) == (clip.searchText == seen[1]), "the wrong clips were deleted")
        }
        expect(end.entries.filter { $0.outcome == .done }.count == 2 && end.entries.filter { $0.outcome == .denied }.count == 1, "the end is \(end)")
    }

    /// Turning it off ends what runs, and a question counts as answered with no.
    static func switchingOff() async throws {
        let phone = Phone()
        let clip = try await addClip("A clip for the switch")
        let request = phone.ask("Delete it", .text("I delete it."), .call(deletion(of: clip)), .text("Done."))
        let question = try await phone.question(in: request)
        phone.service.isOn = false
        expect(try await phone.end(of: request).state == .stopped, "an answer went on after the switch was turned off")
        phone.permit(question, in: request, .allow)
        try await pause(150)
        expect(await hasClip(clip), "a clip was deleted after the switch was turned off")
        expect(phone.paces.last == .off, "the Mac still looks for questions")
        expect(try await phone.end(of: phone.ask("Hello", .text("Hello."))).state == .refused, "a question was not refused")
        try await wait("the empty desk") { phone.desks.last.map { $0.models.isEmpty && $0.chats.isEmpty && $0.selected == nil } == true }
    }
}
#endif
