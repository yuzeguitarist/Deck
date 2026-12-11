// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import Observation

/// One conversation as the window has it: what is shown, the answer being written and the question
/// it waits for. A thread goes on answering when the window shows another one or is hidden.
@Observable
final class AIChatThread {
    struct Failure: Equatable {
        let text: String
        /// Whether the account is what is wrong, so settings help more than trying again.
        let isAboutAccount: Bool
    }

    private(set) var conversation: AIConversation?
    private(set) var items: [AIChatItem] = []
    /// The answer being written.
    private(set) var answer: AIChatAnswer?
    private(set) var failure: Failure?
    private(set) var contextUsage: AIService.ContextUsageSnapshot?
    /// Changes of Deck the model asks for, the one to answer first.
    private(set) var approvals: [Approval] = [] { didSet { onChange?(self) } }
    /// When something last happened in it.
    @ObservationIgnored var lastActivity = Date()
    /// Told when an answer ends, and when there is something to approve or not any more.
    @ObservationIgnored var onChange: ((AIChatThread) -> Void)?

    struct Approval: Identifiable {
        let id = UUID()
        let call: AIToolCall
        fileprivate let continuation: CheckedContinuation<AIToolApproval, Never>
    }

    private let service: AIService
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var arriving = ""
    @ObservationIgnored private var arrivingOffset: Int = 0
    @ObservationIgnored private var arrivingRemainingChars: Int = 0
    @ObservationIgnored private var showing: Task<Void, Never>?
    @ObservationIgnored private var usageTask: Task<Void, Never>?

    init(service: AIService = .shared) {
        self.service = service
    }

    var isAnswering: Bool { answer != nil }
    var isEmpty: Bool { items.isEmpty }

    /// What the chat is about, once it has been named.
    var name: String? {
        guard let title = conversation?.title, title != NSLocalizedString("新对话", comment: "Default AI conversation title") else { return nil }
        return title
    }

    /// The last message of the person, which can be edited.
    var lastMessage: AIChatSentMessage? {
        items.reversed().lazy.compactMap { if case .message(let message) = $0 { message } else { nil } }.first
    }

    var lastAnswer: AIChatAnswer? {
        if case .answer(let answer)? = items.last { answer } else { nil }
    }

    // MARK: - History

    func load(_ id: UUID) async {
        do {
            show(try await service.loadConversation(id: id))
        } catch {
            failure = Failure(text: NSLocalizedString("无法打开此对话。", comment: "AI chat error: a saved chat cannot be read"), isAboutAccount: false)
        }
    }

    /// Takes over what was changed elsewhere: deckclip answers in the same conversations. Returns
    /// whether the conversation is still there.
    func reload() async -> Bool {
        guard let id = conversation?.id, !isAnswering else { return true }
        guard let saved = try? await service.loadConversation(id: id) else { return false }
        guard !isAnswering, saved.id == conversation?.id else { return true }
        let isSame = saved.messages.map(\.id) == conversation?.messages.map(\.id) && saved.title == conversation?.title
            && saved.compactBoundaries.map(\.id) == conversation?.compactBoundaries.map(\.id)
        if !isSame { show(saved) }
        return true
    }

    private func show(_ saved: AIConversation) {
        conversation = saved
        items = AIChatItem.items(of: saved, reusing: items)
        failure = nil
        lastActivity = Date()
        measureContext()
    }

    // MARK: - Sending

    /// Sends a message. With `edited` it takes the place of that one and of everything after it.
    func send(_ text: String, attachments: [AIMessageAttachment] = [], instead edited: UUID? = nil) {
        let shown = AIChatSentMessage(.user(text: text, attachments: attachments))
        start(shown, from: edited)
    }

    /// Asks for another answer to the last message.
    func regenerate() {
        guard let last = lastMessage else { return }
        start(last, from: last.message.id)
    }

    private func start(_ message: AIChatSentMessage, from replaced: UUID?) {
        let running = isAnswering
        if let replaced, let index = items.firstIndex(where: { if case .message(let shown) = $0 { shown.message.id == replaced } else { false } }) {
            items.removeSubrange(index...)
        }
        failure = nil
        let previous = task
        let new = AIChatAnswer()
        items.append(.message(message))
        items.append(.answer(new))
        answer = new
        lastActivity = Date()
        task = Task { [weak self] in
            if running {
                // A new message ends the answer before it; what that had written is kept.
                if let id = self?.conversation?.id { await self?.service.stopAnswer(in: id) } else { previous?.cancel() }
                await previous?.value
            }
            await self?.run(message, answer: new, from: replaced)
        }
    }

    private func run(_ message: AIChatSentMessage, answer: AIChatAnswer, from replaced: UUID?) async {
        var base = conversation
        if let replaced, let messages = base?.messages, let index = messages.firstIndex(where: { $0.id == replaced }) {
            base?.replaceMessages(Array(messages[..<index]))
        }
        var failed: Error?
        do {
            let (saved, stream) = try await service.sendUserMessage(
                text: message.message.content.text,
                attachments: message.message.content.attachments,
                in: base,
                approvalHandler: { [weak self] call, _ in await self?.ask(about: call) ?? .deny }
            )
            conversation = saved
            if let sent = saved.messages.last, let index = items.firstIndex(where: { $0.id == message.id }) {
                items[index] = .message(AIChatSentMessage(sent, id: message.id))
            }
            for try await event in stream { handle(event, for: answer, failed: &failed) }
        } catch {
            failed = failed ?? error
        }
        await finish(answer, with: failed)
    }

    private func handle(_ event: AIStreamEvent, for answer: AIChatAnswer, failed: inout Error?) {
        lastActivity = Date()
        switch event {
        case .textDelta(let delta):
            enqueueArriving(delta)
            showArriving(in: answer)
        case .toolCall(let call), .toolProgress(let call):
            showAll(in: answer)
            answer.update(call)
        case .conversationUpdated(let updated):
            conversation = updated
        case .compacting(let attempt):
            answer.status = attempt > 0 ? NSLocalizedString("正在为较早的消息生成摘要…", comment: "AI chat: earlier messages are being summarized") : nil
        case .compactCompleted(let boundary):
            answer.status = nil
            if let index = items.firstIndex(where: { $0.id == answer.id }) { items.insert(.compaction(boundary.id), at: index) }
        case .done, .toolRound:
            break
        case .error(let error):
            failed = error
        }
    }

    private func finish(_ answer: AIChatAnswer, with error: Error?) async {
        // Let what has arrived come in before the answer ends, but do not make anyone wait for it.
        if error == nil, arrivingRemainingChars > 0 { try? await Task.sleep(for: .milliseconds(120)) }
        showAll(in: answer)
        let saved = conversation?.messages ?? []
        let start = saved.lastIndex { $0.role == .user }.map { $0 + 1 } ?? saved.endIndex
        answer.finish(error == nil ? .complete : .interrupted, savedAs: saved[start...])
        if let error, !Self.isCancellation(error) { failure = Self.failure(for: error) }
        if answer.parts.isEmpty { items.removeAll { $0.id == answer.id } }
        if self.answer === answer { self.answer = nil }
        lastActivity = Date()
        measureContext()
        onChange?(self)
    }

    func stop() {
        for approval in approvals { approval.continuation.resume(returning: .deny) }
        approvals = []
        if let id = conversation?.id, service.isAnswering(id) {
            Task { await service.stopAnswer(in: id) }
        } else {
            task?.cancel()
        }
    }

    // MARK: - Text that arrives

    private func enqueueArriving(_ delta: String) {
        guard !delta.isEmpty else { return }
        if arrivingRemainingChars == 0 {
            arriving = delta
            arrivingOffset = 0
            arrivingRemainingChars = delta.count
        } else {
            arriving += delta
            arrivingRemainingChars += delta.count
        }
    }

    /// Text comes in gulps; showing it at an even pace reads better. The pace follows what is
    /// waiting, so the text is never far behind.
    private func showArriving(in answer: AIChatAnswer) {
        guard showing == nil else { return }
        showing = Task { [weak self] in
            while let self, self.arrivingRemainingChars > 0, !Task.isCancelled {
                let step = max(3, Int((Double(self.arrivingRemainingChars) * 0.3).rounded(.up)))
                let start = self.arriving.utf8.index(self.arriving.startIndex, offsetBy: self.arrivingOffset)
                let end = self.arriving.index(start, offsetBy: step, limitedBy: self.arriving.endIndex) ?? self.arriving.endIndex
                let chunk = String(self.arriving[start..<end])
                let consumedChars = min(step, self.arrivingRemainingChars)
                self.arrivingRemainingChars -= consumedChars
                self.arrivingOffset = self.arriving.utf8.distance(from: self.arriving.startIndex, to: end)

                if self.arrivingRemainingChars == 0 || end == self.arriving.endIndex {
                    self.arriving = ""
                    self.arrivingOffset = 0
                    self.arrivingRemainingChars = 0
                } else if self.arrivingOffset >= 4096 {
                    self.arriving = String(self.arriving[end...])
                    self.arrivingOffset = 0
                }

                answer.append(chunk)
                try? await Task.sleep(for: .milliseconds(33))
            }
            self?.showing = nil
        }
    }

    private func showAll(in answer: AIChatAnswer) {
        showing?.cancel()
        showing = nil
        guard arrivingRemainingChars > 0 else {
            arriving = ""
            arrivingOffset = 0
            return
        }
        let start = arriving.utf8.index(arriving.startIndex, offsetBy: arrivingOffset)
        let tail = String(arriving[start...])
        arriving = ""
        arrivingOffset = 0
        arrivingRemainingChars = 0
        if !tail.isEmpty {
            answer.append(tail)
        }
    }

    // MARK: - Approvals

    private func ask(about call: AIToolCall) async -> AIToolApproval {
        let box = AIChatApprovalBox()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else {
                    continuation.resume(returning: .deny)
                    return
                }
                let approval = Approval(call: call, continuation: continuation)
                box.id = approval.id
                approvals.append(approval)
                lastActivity = Date()
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                guard let id = box.id else { return }
                self?.respond(.deny, to: id)
            }
        }
    }

    func respond(_ response: AIToolApproval, to id: UUID) {
        guard let index = approvals.firstIndex(where: { $0.id == id }) else { return }
        approvals.remove(at: index).continuation.resume(returning: response)
        lastActivity = Date()
    }

    // MARK: - Helpers

    private func measureContext() {
        usageTask?.cancel()
        usageTask = Task(priority: .utility) { [weak self, service, conversation] in
            try? await Task.sleep(for: .milliseconds(100))
            guard !Task.isCancelled else { return }
            let usage = await service.estimateContextUsageSnapshot(for: conversation)
            guard !Task.isCancelled else { return }
            self?.contextUsage = usage
        }
    }

    private static func isCancellation(_ error: Error) -> Bool {
        if case AIProviderError.cancelled = error { return true }
        return error is CancellationError
    }

    private static func failure(for error: Error) -> Failure {
        let isAboutAccount = switch error {
        case AIProviderError.notConfigured: true
        case AIProviderError.httpStatus(let code, _): (401...403).contains(code)
        default: false
        }
        let text = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        return Failure(
            text: text.isEmpty ? NSLocalizedString("未收到回复。请重试。", comment: "AI chat error without a description") : text, isAboutAccount: isAboutAccount
        )
    }
}

/// Carries an approval's id to where its task is cancelled.
@MainActor private final class AIChatApprovalBox {
    var id: UUID?
}

/// A message of the person. It keeps its place in the list when it is saved and gets another id.
struct AIChatSentMessage: Identifiable {
    let id: UUID
    let message: AIMessage

    init(_ message: AIMessage, id: UUID? = nil) {
        self.id = id ?? message.id
        self.message = message
    }
}
