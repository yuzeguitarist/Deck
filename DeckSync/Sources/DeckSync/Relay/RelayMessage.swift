// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

public import Foundation

/// What a phone and a Mac say to each other about the AI. Messages are sealed as a whole.
public struct RelayMessage: Codable, Hashable, Sendable, Identifiable {
    public let id: String
    public let from: String
    public let to: String
    /// When it was sent, by the clock of the device or channel that can be trusted most: the sender
    /// writes its own time, and who receives it corrects that.
    public private(set) var sent: Date
    public let body: Body

    public init(id: String = UUID().uuidString, from: String, to: String, sent: Date = Date(), body: Body) {
        self.id = id
        self.from = from
        self.to = to
        self.sent = sent
        self.body = body
    }

    /// The clock of the sender may be wrong. What is too old to run is decided by this time.
    func sent(at date: Date) -> RelayMessage {
        var message = self
        message.sent = date
        return message
    }

    public enum Body: Codable, Hashable, Sendable {
        /// The id of the message is the id of the request.
        case ask(RelayQuestion)
        /// Asks for a chat that the Mac has. Answered with a report.
        case open(chat: String)
        case permit(RelayPermit)
        case stop(request: String)
        case report(RelayReport)
        /// What the Mac offers. Sent to everyone when it changes.
        case desk(RelayDesk)
        /// Whether somebody looks at the phone. Sent to each Mac that answers a request of the phone.
        case presence(RelayPresence)
    }
}

/// Whether somebody looks at the phone. While nobody does, a Mac sends what the person has to know
/// and holds back the rest, so that the few times iCloud wakes the phone are not used up.
public struct RelayPresence: Codable, Hashable, Sendable {
    public enum State: String, Codable, Sendable { case looking, away }

    public var state: State
    /// Grows with every message of this kind from the phone, also across launches.
    public var number: Int

    public init(_ state: State, number: Int) {
        self.state = state
        self.number = number
    }

    /// Messages come in any order, so of two from one phone the one with the higher number counts.
    /// Notice in Spec/Relay.tla.
    public func isNewer(than other: RelayPresence?) -> Bool {
        guard let other else { return true }
        return number > other.number
    }
}

public struct RelayQuestion: Codable, Hashable, Sendable {
    public var text: String
    /// The chat to go on with, or nil for a new one.
    public var chat: String?
    /// Ids of clips that the question is about. Both devices have them.
    public var clips: [String]
    public var model: RelayModel?

    public init(text: String, chat: String? = nil, clips: [String] = [], model: RelayModel? = nil) {
        self.text = text
        self.chat = chat
        self.clips = clips
        self.model = model
    }
}

public struct RelayPermit: Codable, Hashable, Sendable {
    public enum Answer: String, Codable, Sendable { case allow, allowInChat, deny }

    public var request: String
    /// The question that was on the screen when the person answered. It counts for no other.
    public var question: String
    public var answer: Answer

    public init(request: String, question: String, answer: Answer) {
        self.request = request
        self.question = question
        self.answer = answer
    }
}

/// The state of a request. Each report replaces the one before.
public struct RelayReport: Codable, Hashable, Sendable {
    public enum State: String, Codable, Sendable {
        case running, done, failed, stopped, expired
        /// The Mac does not take requests from other devices.
        case refused

        public var isFinal: Bool { self != .running }
    }

    public var request: String
    public var revision: Int
    public var state: State
    public var chat: String?
    public var title: String?
    public var entries: [RelayEntry]
    public var question: RelayApproval?
    /// Why it failed, in words for the person.
    public var problem: String?

    public init(
        request: String, revision: Int = 0, state: State = .running, chat: String? = nil, title: String? = nil,
        entries: [RelayEntry] = [], question: RelayApproval? = nil, problem: String? = nil
    ) {
        self.request = request
        self.revision = revision
        self.state = state
        self.chat = chat
        self.title = title
        self.entries = entries
        self.question = question
        self.problem = problem
    }
}

public struct RelayEntry: Codable, Hashable, Sendable, Identifiable {
    public enum Role: String, Codable, Sendable { case person, assistant, tool }
    public enum Outcome: String, Codable, Sendable { case running, done, failed, denied }

    public var id: String
    public var role: Role
    public var text: String
    /// What a tool did in a few words, for example the search terms.
    public var detail: String?
    public var tool: String?
    public var outcome: Outcome?

    public init(id: String, role: Role, text: String, detail: String? = nil, tool: String? = nil, outcome: Outcome? = nil) {
        self.id = id
        self.role = role
        self.text = text
        self.detail = detail
        self.tool = tool
        self.outcome = outcome
    }
}

/// Something that the AI may do only with a yes.
public struct RelayApproval: Codable, Hashable, Sendable, Identifiable {
    public struct Line: Codable, Hashable, Sendable {
        public enum Kind: String, Codable, Sendable { case text, label, added, removed, warning }
        public var kind: Kind
        public var text: String

        public init(kind: Kind, text: String) {
            self.kind = kind
            self.text = text
        }
    }

    public var id: String
    public var title: String
    public var detail: String?
    public var lines: [Line]
    public var destroys: Bool

    public init(id: String, title: String, detail: String? = nil, lines: [Line] = [], destroys: Bool = false) {
        self.id = id
        self.title = title
        self.detail = detail
        self.lines = lines
        self.destroys = destroys
    }
}

public struct RelayModel: Codable, Hashable, Sendable, Identifiable {
    public var provider: String
    public var model: String
    public var name: String
    public var providerName: String

    public var id: String { provider + "/" + model }

    public init(provider: String, model: String, name: String, providerName: String) {
        self.provider = provider
        self.model = model
        self.name = name
        self.providerName = providerName
    }
}

public struct RelayDesk: Codable, Hashable, Sendable {
    public struct Chat: Codable, Hashable, Sendable, Identifiable {
        public var id: String
        public var title: String
        public var updated: Date

        public init(id: String, title: String, updated: Date) {
            self.id = id
            self.title = title
            self.updated = updated
        }
    }

    public var models: [RelayModel]
    public var selected: RelayModel?
    public var chats: [Chat]

    public init(models: [RelayModel], selected: RelayModel?, chats: [Chat]) {
        self.models = models
        self.selected = selected
        self.chats = chats
    }
}
