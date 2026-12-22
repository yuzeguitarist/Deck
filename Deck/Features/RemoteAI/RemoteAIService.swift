// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import DeckSync
import Foundation

/// Answers questions that the person asks on another device, with the AI accounts of this Mac.
///
/// The steps are those of DeckSync/Spec/Relay.tla. A request is written down before the AI starts on
/// it, so it runs at most once, and the device that sent it is told how it ended.
@MainActor
final class RemoteAIService {
    static let shared = RemoteAIService()

    /// The ways to the other devices.
    struct Connection {
        /// The id of this Mac.
        let device: String
        /// Whether messages to a device go directly.
        let isNearby: (String) -> Bool
        /// Told how often to look for messages in iCloud.
        let setPace: (RelayPace) -> Void
        let send: (RelayMessage) async -> Void
        /// Tries now what could not be sent.
        var hurry: () async -> Void = {}
        /// Called when the connection is not used any more.
        var close: () async -> Void = {}
    }

    struct Timing {
        var nearbyPause = Duration.milliseconds(150)
        var cloudPause = Duration.milliseconds(900)
        /// How long a question to the person stays open. No answer means no. It is as long as the phone
        /// tries to send an answer: a notification can take minutes, and then the person unlocks and reads.
        var approval = Duration.seconds(RelayLedger.patience)
        /// How long the person is expected to do something more.
        var attention = Duration.seconds(2 * 60)
        var deskDelay = Duration.seconds(2)
        var deskPause = Duration.seconds(5)
    }

    /// Whether the person proved recently who they are, so that a protected history is open.
    var isHistoryOpen: () -> Bool = { false }
    var timing = Timing()

    private(set) var connection: Connection?
    private var filter = RelayFilter()
    private var requests: RemoteRequests?
    /// What was sent before this is too old to run.
    private var earliest = Date.distantPast
    private var turns: [String: RemoteAITurn] = [:]
    /// Whether this Mac is currently answering a question from another device.
    var hasActiveTurns: Bool { !turns.isEmpty }
    private var desk: RemoteAIDesk?
    private var calming: Task<Void, Never>?
    /// What each device said last about whether somebody looks at it. In memory only: after a launch
    /// the messages of the last day come again.
    private var presence: [String: RelayPresence] = [:]

    // MARK: - Switching

    var isOn: Bool {
        get { DeckUserDefaults.remoteAIEnabled }
        set {
            guard newValue != isOn else { return }
            if newValue {
                let now = Date().timeIntervalSince1970
                DeckUserDefaults.aiPermissionChangedAt = now
                DeckUserDefaults.aiModelChangedAt = now
            }
            DeckUserDefaults.remoteAIEnabled = newValue
            guard let connection else { return }
            if newValue {
                begin()
            } else {
                end()
                // The other devices no longer offer what they knew of this Mac.
                let nothing = RelayDesk(models: [], selected: nil, chats: [])
                Task { await connection.send(message(.desk(nothing), to: "", over: connection)) }
            }
        }
    }

    /// Begins to answer. Call it again when the ways to the other devices have changed.
    func connect(_ connection: Connection) {
        if let old = self.connection { Task { await old.close() } }
        self.connection = connection
        recover()
        if isOn { begin() } else { connection.setPace(.off) }
    }

    func disconnect() {
        end()
        if let connection { Task { await connection.close() } }
        connection = nil
    }

    /// Without iCloud a device hears only while it is near which models and chats there are.
    func deviceCameNear() {
        if let connection { Task { await connection.hurry() } }
        desk?.sendAgain()
    }

    /// Deck quits. What runs now is reported after the next launch.
    func quit() {
        turns.values.forEach { $0.abandon() }
        turns = [:]
        desk = nil
    }

    private func begin() {
        desk = RemoteAIDesk(timing: timing) { [weak self] desk in await self?.send(.desk(desk), to: "") }
        if turns.isEmpty { connection?.setPace(.watch) } else { attend() }
    }

    private func end() {
        desk = nil
        turns.values.forEach { $0.end(.stopped) }
        calming?.cancel()
        calming = nil
        connection?.setPace(.off)
    }

    // MARK: - Receiving

    /// Takes a message from any channel. They can come twice, late and in any order.
    func receive(_ message: RelayMessage) {
        guard let connection, message.to == connection.device, filter.isNew(message) else { return }
        // After a launch the messages of a whole day come again.
        let isRecent = message.sent.timeIntervalSinceNow > -RelayLedger.patience
        switch message.body {
        case .ask(let question): take(question, from: message)
        case .open(let chat): Task { await show(chat, for: message) }
        case .permit(let permit):
            guard requests?.ledger.permits(permit) == true else { return }
            turns[permit.request]?.answer(permit.question, with: AIToolApproval(permit.answer))
        case .stop(let request): stop(request, from: message)
        case .presence(let said):
            notice(said, from: message.from)
            return
        case .settings(let settings):
            guard isOn, isRecent, mayReadHistory, message.sent >= earliest,
                  message.sent.timeIntervalSinceNow <= RelayLedger.patience else { return }
            apply(settings, sent: message.sent)
            return
        case .report, .desk: return
        }
        if isRecent { attend() }
    }

    /// Like a change in the Mac's own settings. Only paired devices can seal a message to this Mac.
    private func apply(_ settings: RelaySettings, sent: Date) {
        if sent.timeIntervalSince1970 > DeckUserDefaults.aiPermissionChangedAt,
           let mode = settings.mode, let permissions = AIPermissionMode(rawValue: mode.rawValue) {
            DeckUserDefaults.setAIPermissionMode(permissions, at: sent)
        }
        guard sent.timeIntervalSince1970 > DeckUserDefaults.aiModelChangedAt,
              let model = settings.model, let effort = settings.effort, let provider = AIProviderType(rawValue: model.provider) else { return }
        let store = AIAccountStore.shared
        guard store.isUsable(provider), let info = store.models(for: provider).first(where: { $0.id == model.model }),
              effort.isEmpty || info.efforts.contains(effort) else { return }
        store.select(AIModelChoice(provider: provider, model: model.model, effort: effort), at: sent)
    }

    private func take(_ question: RelayQuestion, from message: RelayMessage) {
        let sent = message.sent < earliest ? .distantPast : message.sent
        switch requests?.ledger.accept(message.id, sent: sent, now: Date()) {
        case .start where !isOn:
            requests?.ledger.finish(message.id, .refused, now: Date())
            reply(RelayReport(request: message.id, state: .refused), to: message.from)
        case .start:
            requests?.origins[message.id] = RemoteRequests.Origin(device: message.from)
            let turn = RemoteAITurn(message.id, device: message.from, sent: sent, service: self)
            turns[message.id] = turn
            if requests?.save() == true {
                turn.start(question)
            } else {
                turn.end(.failed, problem: NSLocalizedString("Mac 无法保存此请求。请检查 Mac 的储存空间，然后重试。", comment: "AI on iPhone: the Mac cannot write to its disk"))
            }
        case .end(let state): reply(RelayReport(request: message.id, state: state), to: message.from)
        case .ignore, nil: break
        }
    }

    private func stop(_ request: String, from message: RelayMessage) {
        guard case .end(let state)? = requests?.ledger.stop(request, now: Date()) else { return }
        if let turn = turns[request] {
            turn.end(state)
        } else {
            reply(RelayReport(request: request, state: state), to: message.from)
        }
    }

    // MARK: - Presence

    /// Whether nobody looks at a device. Its answers then report only what the person has to know: a
    /// question and the end. Each report through iCloud is a background push to the phone, and Apple
    /// advises against more than two or three of those an hour.
    func isAway(_ device: String) -> Bool {
        presence[device]?.state == .away
    }

    /// Notice in Spec/Relay.tla: messages come in any order, so only a newer one counts. Nothing else
    /// tells whether somebody looks, not even a question: it may have been sent before the newest of
    /// these. The phone tells every Mac that it told that nobody looks when somebody does again.
    private func notice(_ said: RelayPresence, from device: String) {
        guard said.isNewer(than: presence[device]) else { return }
        let wasAway = isAway(device)
        presence[device] = said
        if wasAway, said.state == .looking { reportAll(to: device) }
    }

    /// The answers for a device report what they held back.
    private func reportAll(to device: String) {
        for turn in turns.values where turn.device == device { turn.reportHeldBack() }
    }

    /// Looks for messages more often while a request runs, and a while longer.
    private func attend() {
        guard isOn else { return }
        connection?.setPace(.live)
        calming?.cancel()
        calming = Task {
            repeat {
                try? await Task.sleep(for: timing.attention)
                guard !Task.isCancelled else { return }
            } while turns.values.contains { !$0.isOver }
            connection?.setPace(.watch)
        }
    }

    // MARK: - Sending

    private var revision = 0

    /// Reports get the time as their number, so that one after a launch counts more than those before.
    func number(_ report: RelayReport) -> RelayReport {
        var report = report
        revision = max(revision + 1, Int(Date().timeIntervalSince1970 * 1000))
        report.revision = revision
        return report
    }

    func send(_ body: RelayMessage.Body, to device: String) async {
        guard let connection else { return }
        await connection.send(message(body, to: device, over: connection))
    }

    private func message(_ body: RelayMessage.Body, to device: String, over connection: Connection) -> RelayMessage {
        RelayMessage(from: connection.device, to: device, body: body)
    }

    /// Reports the end of a request that does not run. It is written down when it was sent: if Deck
    /// quits before, the message that asked for it is read again.
    private func reply(_ report: RelayReport, to device: String) {
        let report = number(report)
        Task {
            await send(.report(report), to: device)
            requests?.save()
        }
    }

    // MARK: - Requests that run

    func began(_ request: String, in chat: UUID) {
        requests?.origins[request]?.chat = chat
        requests?.save()
    }

    func asks(_ question: String, in request: String) {
        requests?.ledger.ask(question, in: request)
    }

    /// Later answers to this question do not count.
    func closeQuestion(_ question: String, in request: String) {
        _ = requests?.ledger.permits(RelayPermit(request: request, question: question, answer: .deny))
    }

    /// The end of a request was sent. Until then the file says that it runs: if Deck quits before, the
    /// next launch reports it.
    func finished(_ request: String, _ state: RelayReport.State) {
        requests?.ledger.finish(request, state, now: Date())
        requests?.origins[request] = nil
        requests?.save()
    }

    func remove(_ turn: RemoteAITurn) {
        if turns[turn.request] === turn { turns[turn.request] = nil }
    }

    /// Waits until the answers that ended in a chat are saved, so that the next one finds them there.
    func settle(_ chat: UUID) async {
        for turn in turns.values where turn.isOver && turn.chat == chat { await turn.settle() }
    }

    /// Requests that ran when Deck ended are not tried again.
    private func recover() {
        guard requests == nil else { return }
        do {
            requests = try RemoteRequests.load()
        } catch {
            // Nobody knows any more what ran.
            log.error("Remote AI: the requests cannot be read: \(error)")
            requests = RemoteRequests()
            earliest = Date()
        }
        for request in requests?.ledger.recover(now: Date()) ?? [] {
            let origin = requests?.origins.removeValue(forKey: request)
            var report = number(RelayReport(request: request, state: .failed, chat: origin?.chat?.uuidString))
            report.problem = NSLocalizedString("Mac 上的 Deck 在回复时退出。请重新提问。", comment: "AI on iPhone: Deck quit while it answered")
            Task {
                if let chat = origin?.chat, let saved = try? await AIService.shared.loadConversation(id: chat) {
                    report.title = saved.title
                    report.entries = RelayEntry.entries(of: RemoteAnswer.entries(of: saved.messages[(saved.messages.lastIndex { $0.role == .user } ?? 0)...]))
                }
                await send(.report(report), to: origin?.device ?? "")
                requests?.save()
            }
        }
    }

    // MARK: - Chats

    var mayReadHistory: Bool {
        !DeckUserDefaults.securityModeEnabled || DeckUserDefaults.remoteAIWhenLocked || isHistoryOpen()
    }

    static var lockedProblem: String {
        NSLocalizedString("Mac 上的剪贴板历史已锁定。请在 Mac 上解锁，或在 Deck 的 iCloud 同步设置中打开“锁定时允许访问”。", comment: "AI on iPhone: the protected history of the Mac is locked")
    }

    /// Answers with the newest messages of a chat. Nobody waits for it any more when it comes late.
    private func show(_ chat: String, for message: RelayMessage) async {
        guard Date().timeIntervalSince(message.sent) <= RelayLedger.patience else { return }
        var report = RelayReport(request: message.id, state: .done, chat: chat)
        if !isOn {
            report.state = .refused
        } else if !mayReadHistory {
            (report.state, report.problem) = (.failed, Self.lockedProblem)
        } else if let id = UUID(uuidString: chat), let saved = try? await AIService.shared.loadConversation(id: id) {
            report.title = saved.title
            report.entries = RelayEntry.entries(of: RemoteAnswer.entries(of: saved.messages), most: 200)
        } else {
            report.state = .failed
            report.problem = NSLocalizedString("找不到此对话。", comment: "DeckClip: no such chat")
        }
        await send(.report(number(report)), to: message.from)
    }
}

private extension AIToolApproval {
    init(_ answer: RelayPermit.Answer) {
        self = switch answer {
        case .allow: .allow
        case .allowInChat: .allowForChat
        case .deny: .deny
        }
    }
}
