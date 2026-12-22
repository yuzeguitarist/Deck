// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import DeckSync
import Foundation

/// A question from another device while it is answered: the answer as it is written, what the person
/// is asked meanwhile, and the reports about both.
@MainActor
final class RemoteAITurn {
    private struct Problem: LocalizedError {
        var errorDescription: String?
    }

    private struct Question {
        let approval: RelayApproval
        let answer: CheckedContinuation<AIToolApproval, Never>
    }

    let request: String
    /// Whether the end is on its way. Nothing counts after it.
    private(set) var isOver = false
    /// The chat the answer is in, once it has begun.
    private(set) var chat: UUID?

    /// The device that asked.
    let device: String
    private let service: RemoteAIService
    private let attachmentDeadline: ContinuousClock.Instant
    /// The chat the question names.
    private var namedChat: String?
    private var title: String?
    private var answer = RemoteAnswer()
    private var work: Task<Void, Never>?
    private var activity: (any NSObjectProtocol)?

    /// What waits for the person, the one they see first.
    private var questions: [Question] = []
    private var waiting: Task<Void, Never>?

    private var pace = ReportPace()
    private var hasNews = false
    private var reporting: Task<Void, Never>?
    /// The question in the last report.
    private var reported: String?

    init(_ request: String, device: String, sent: Date, service: RemoteAIService) {
        attachmentDeadline = .now + .seconds(max(0, RelayLedger.patience + min(0, sent.timeIntervalSinceNow)))
        self.request = request
        self.device = device
        self.service = service
    }

    func start(_ question: RelayQuestion) {
        activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Answering a question from iPhone")
        namedChat = question.chat
        answer.ask(question.text)
        changed()
        work = Task { await run(question) }
    }

    /// Ends the request. Only the first end counts.
    func end(_ state: RelayReport.State, problem: String? = nil) {
        guard !isOver else { return }
        abandon()
        answer.end()
        let last = service.number(report(state, problem: problem))
        let (connection, before) = (service.connection, reporting)
        Task {
            // An older report must not arrive after the last one.
            await before?.value
            if let connection { await connection.send(RelayMessage(from: connection.device, to: device, body: .report(last))) }
            service.finished(request, state)
            rest()
            await settle()
            service.remove(self)
        }
        Task {
            // Without the internet the end is sent later. The Mac does not stay awake for that.
            try? await Task.sleep(for: .seconds(30))
            rest()
        }
    }

    /// Stops everything without a report.
    func abandon() {
        isOver = true
        work?.cancel()
        reporting?.cancel()
        waiting?.cancel()
        questions.forEach { $0.answer.resume(returning: .deny) }
        questions = []
    }

    /// Waits until the answer is saved as far as it got.
    func settle() async {
        await work?.value
        if let chat { await AIService.shared.answerEnd(in: chat) }
    }

    private func rest() {
        guard let activity else { return }
        ProcessInfo.processInfo.endActivity(activity)
        self.activity = nil
    }

    // MARK: - Answering

    private static let instructions = """
        The person is asking from their iPhone now. Deck on their Mac answers, and your tools work on the Mac. They cannot see its screen, and what you put on its clipboard is not on the iPhone. What they want to have there goes into your answer, or into the history with write_clipboard: both devices have it. Where Deck asks before a change, it asks on the iPhone. The screen is small, so keep tables narrow.
        """

    /// Lining up clips to paste needs somebody at the Mac. The list is the same through a chat, because an
    /// agent that gets other tools has to start again.
    private static let tools = Set(AIToolService.shared.scriptTools(allowed: nil).map(\.name))
        .union(AIScriptRunner.isAvailable ? [AIToolService.scriptTool] : []).subtracting(["queue_clipboard"])

    private func run(_ question: RelayQuestion) async {
        do {
            for try await event in try await begin(question) { handle(event) }
            // The loop also ends when the task is cancelled.
            try Task.checkCancellation()
            end(.done)
        } catch AIProviderError.cancelled {
            end(.stopped)
        } catch is CancellationError {
            end(.stopped)
        } catch {
            let problem = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
            end(.failed, problem: problem.isEmpty ? NSLocalizedString("未收到回复。请重试。", comment: "AI chat error without a description") : problem)
        }
    }

    private func begin(_ question: RelayQuestion) async throws -> AsyncThrowingStream<AIStreamEvent, Error> {
        guard service.mayReadHistory else { throw Problem(errorDescription: RemoteAIService.lockedProblem) }
        let attachments = try await attachments(question.clips)
        guard !attachments.isEmpty || !question.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw Problem(errorDescription: NSLocalizedString("请输入消息。", comment: "DeckClip chat error: invalid prompt"))
        }
        if !attachments.isEmpty {
            answer.ask(question.text, about: attachments.map(AIChatAttachment.name(of:)).joined(separator: ", "))
            changed()
        }
        var conversation: AIConversation?
        if let name = question.chat {
            guard let id = UUID(uuidString: name) else { throw Self.noSuchChat }
            await service.settle(id)
            do { conversation = try await AIService.shared.loadConversation(id: id) } catch { throw Self.noSuchChat }
        }
        let options = AITurnOptions(
            choice: try Self.choice(question.model, in: conversation), permissions: DeckUserDefaults.aiPermissionMode.forRemoteQuestions,
            asksEveryTime: true,
            tools: Self.tools, instructions: Self.instructions)
        try Task.checkCancellation()
        guard service.mayReadHistory else { throw Problem(errorDescription: RemoteAIService.lockedProblem) }
        guard attachments.isEmpty || .now < attachmentDeadline else { throw Self.missingClip }
        // Nothing may come between this and the call, because a new message ends the answer before it.
        if let conversation, AIService.shared.isAnswering(conversation.id) {
            throw Problem(errorDescription: NSLocalizedString("Mac 正在此对话中生成回复。请等待完成，然后重试。", comment: "AI on iPhone: the chat is being answered on the Mac"))
        }
        let (saved, events) = try await AIService.shared.sendUserMessage(
            text: question.text, attachments: attachments, in: conversation, options: options,
            approvalHandler: { [weak self] call, risk in await self?.ask(call, risk) ?? .deny })
        chat = saved.id
        title = saved.title
        if !isOver {
            service.began(request, in: saved.id)
            changed()
        }
        return events
    }

    private static var noSuchChat: Problem {
        Problem(errorDescription: NSLocalizedString("找不到此对话。", comment: "DeckClip: no such chat"))
    }

    private static var missingClip: Problem {
        Problem(errorDescription: NSLocalizedString("Mac 上没有所附的剪贴板记录。请等待 iCloud 同步完成，然后重试。", comment: "AI on iPhone: the Mac does not have an attached clip"))
    }

    /// The clips a question is about. Both devices know them by the same id, and their content comes from this Mac.
    private func attachments(_ clips: [String]) async throws -> [AIMessageAttachment] {
        var attachments: [AIMessageAttachment] = []
        for id in clips {
            // Messages can overtake their clips. All attachments share the question's original deadline.
            var delay = Duration.milliseconds(100)
            while true {
                try Task.checkCancellation()
                guard service.mayReadHistory else { throw Problem(errorDescription: RemoteAIService.lockedProblem) }
                guard .now < attachmentDeadline else { throw Self.missingClip }
                if let item = await DeckDataStore.shared.fetchItem(uniqueId: id) {
                    attachments.append(try await AIMessageAttachment.clip(item))
                    break
                }
                guard id.utf8.count == 64, id.allSatisfy(\.isHexDigit) else { throw Self.missingClip }
                try await Task.sleep(until: min(.now + delay, attachmentDeadline), clock: .continuous)
                delay = min(delay * 2, .seconds(2))
            }
        }
        return attachments
    }

    /// The model that the question names, or else the one of the chat. What is selected on the Mac stays.
    private static func choice(_ model: RelayModel?, in conversation: AIConversation?) throws -> AIModelChoice {
        let store = AIAccountStore.shared
        func choice(_ provider: AIProviderType, _ model: String) -> AIModelChoice {
            let effort = AIProviderConfiguration.fromUserDefaults().effort(for: provider)
            let efforts = store.models(for: provider).first { $0.id == model }?.efforts ?? []
            return AIModelChoice(provider: provider, model: model, effort: efforts.contains(effort) ? effort : "")
        }
        if let model {
            guard let provider = AIProviderType(rawValue: model.provider), store.isUsable(provider),
                RemoteAIDesk.currentModel(model.model, for: provider) == model.model,
                store.models(for: provider).contains(where: { $0.id == model.model }) || (store.selection.provider, store.selection.model) == (provider, model.model)
            else {
                throw Problem(errorDescription: NSLocalizedString("Mac 上无法使用所选模型。请选择其他模型。", comment: "AI on iPhone: the Mac does not have this model any more"))
            }
            if let effort = model.requestedEffort {
                // Auto removes an override, even when the model offers no explicit levels.
                guard effort.isEmpty || store.models(for: provider).contains(where: { $0.id == model.model && $0.efforts.contains(effort) }) else {
                    throw Problem(errorDescription: NSLocalizedString("此模型不支持所选思考强度。请更换档位后重试。", comment: "AI on iPhone: the model no longer offers the selected effort"))
                }
                return AIModelChoice(provider: provider, model: model.model, effort: effort)
            }
            return choice(provider, model.model)
        }
        if let conversation {
            guard store.isUsable(conversation.provider) else {
                throw Problem(errorDescription: NSLocalizedString("Mac 上无法使用所选模型。请选择其他模型。", comment: "AI on iPhone: the Mac does not have this model any more"))
            }
            return choice(conversation.provider, RemoteAIDesk.currentModel(conversation.model, for: conversation.provider))
        }
        guard store.isUsable(store.selection.provider) else {
            throw Problem(errorDescription: NSLocalizedString("Mac 未连接 AI 账户。请在 Mac 的 AI 设置中添加账户。", comment: "AI on iPhone: the Mac has no AI account"))
        }
        let current = RemoteAIDesk.currentModel(store.selection.model, for: store.selection.provider)
        return current == store.selection.model ? store.selection : choice(store.selection.provider, current)
    }

    private func handle(_ event: AIStreamEvent) {
        guard !isOver else { return }
        switch event {
        case .textDelta(let text): answer.write(text)
        case .toolCall(let call), .toolProgress(let call): answer.use(call)
        case .conversationUpdated(let conversation): title = conversation.title
        case .done(let message) where !answer.hasText: answer.write(message.content.text)
        case .done, .toolRound, .compacting, .compactCompleted, .error: return // An error also ends the stream.
        }
        changed()
    }

    // MARK: - Asking the person

    private func ask(_ call: AIToolCall, _ risk: AIToolRisk) async -> AIToolApproval {
        let approval = RelayApproval(call, risk: risk)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled, !isOver else { return continuation.resume(returning: .deny) }
                questions.append(Question(approval: approval, answer: continuation))
                if questions.count == 1 { showQuestion() }
            }
        } onCancel: {
            Task { @MainActor in self.answer(approval.id, with: .deny) }
        }
    }

    /// Puts the next question to the person. There is never more than one open.
    private func showQuestion() {
        waiting?.cancel()
        waiting = nil
        changed()
        guard let question = questions.first?.approval.id else { return }
        service.asks(question, in: request)
        waiting = Task {
            try? await Task.sleep(for: service.timing.approval)
            guard !Task.isCancelled else { return }
            answer(question, with: .deny)
        }
    }

    func answer(_ question: String, with approval: AIToolApproval) {
        guard let index = questions.firstIndex(where: { $0.approval.id == question }) else { return }
        questions.remove(at: index).answer.resume(returning: approval)
        guard index == 0 else { return }
        service.closeQuestion(question, in: request)
        showQuestion()
    }

    // MARK: - Reporting

    private func changed() {
        guard !isOver else { return }
        hasNews = true
        guard reporting == nil, isWorthSending else { return }
        reporting = Task {
            while hasNews, isWorthSending {
                let pause = service.connection?.isNearby(device) == true ? service.timing.nearbyPause : service.timing.cloudPause
                try? await Task.sleep(for: pace.wait(at: .now, pause: pause))
                guard !isOver else { return }
                // Nobody may look any more.
                guard isWorthSending else { break }
                hasNews = false
                pace.sent(at: .now)
                let report = report(.running)
                reported = report.question?.id
                await service.send(.report(service.number(report)), to: device)
            }
            reporting = nil
        }
    }

    /// Whether the news goes now: somebody looks at the device, or a question came, changed or went.
    /// The end is always sent.
    private var isWorthSending: Bool {
        !service.isAway(device) || questions.first?.approval.id != reported
    }

    /// Somebody looks at the device again: it gets at once what was held back.
    func reportHeldBack() {
        if hasNews { changed() }
    }

    private func report(_ state: RelayReport.State, problem: String? = nil) -> RelayReport {
        let question = questions.first?.approval
        return RelayReport(
            request: request, state: state, chat: chat?.uuidString ?? namedChat, title: title,
            entries: RelayEntry.entries(of: answer.entries, besides: question), question: question, problem: problem)
    }
}
