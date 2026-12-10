// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Observation
import SwiftUI

/// What the chat window shows and does. It outlives the window being closed.
@Observable
final class AIChatModel {
    private(set) var thread: AIChatThread
    /// The chat that is being loaded from disk.
    private var opening: UUID?
    private(set) var attachments: [AIChatAttachment] = []
    /// The sent message that is being changed in the field.
    private(set) var edited: AIChatSentMessage?
    /// Whether something is written in the field.
    private(set) var hasText = false
    private(set) var isHistoryShown = false
    /// Whether something that can be attached is held over the window.
    var isDropTarget = false {
        didSet { if isDropTarget != oldValue { onLayoutChange?() } }
    }
    /// Counts up to bring the end of the conversation into view.
    private(set) var scrollRequest = 0
    /// The app that was in front before the window, which answers can be pasted into.
    var targetApp: NSRunningApplication?
    let history: AIChatHistory

    @ObservationIgnored weak var field: AIChatField?
    @ObservationIgnored weak var scroller: AIChatScroller?
    @ObservationIgnored weak var searchField: NSTextField?
    /// Told when the size of the window or of the message field may have to change.
    @ObservationIgnored var onLayoutChange: (() -> Void)?
    /// Puts the window away, and gives the keyboard back to the app it was taken from or not.
    @ObservationIgnored var onClose: ((_ returnsFocus: Bool) -> Void)?
    /// Told when the model asks for a yes, which nobody sees while the window is away.
    @ObservationIgnored var onQuestion: (() -> Void)?
    /// Chats that are still being answered while another one is shown.
    private var background: [AIChatThread] = []
    /// Whether the visible chat or any background chat is currently answering.
    var isAnyThreadAnswering: Bool {
        thread.isAnswering || background.contains { $0.isAnswering }
    }
    @ObservationIgnored private(set) var recentClips: [ClipboardItem] = []
    @ObservationIgnored private var isSendingWhenLoaded = false
    @ObservationIgnored private var observer: NSObjectProtocol?
    private let service: AIService

    init(service: AIService = .shared) {
        self.service = service
        history = AIChatHistory(service: service)
        thread = AIChatThread(service: service)
        thread.onChange = { [weak self] in self?.changed($0) }
        observer = NotificationCenter.default.addObserver(forName: .aiConversationChanged, object: nil, queue: .main) { [weak self] note in
            let id = note.object as? UUID
            MainActor.assumeIsolated { self?.conversationChanged(id) }
        }
    }

    /// Whether the window is more than the bar.
    var isExpanded: Bool { !thread.isEmpty || isHistoryShown }

    /// Whether the bar shows the way to the history. The conversation has it in its header.
    var offersHistory: Bool { !isExpanded && !hasText }

    var isLoadingAttachment: Bool { attachments.contains { $0.state == .loading } }

    var canSend: Bool { hasText || attachments.contains { $0.content != nil || $0.state == .loading } }

    // MARK: - Writing

    func textChanged() {
        let isWritten = field?.string.contains { !$0.isWhitespace } ?? false
        if isWritten != hasText { hasText = isWritten }
        if isWritten { service.prepareAnswer(in: thread.conversation) }
        onLayoutChange?()
    }

    func submit() {
        guard canSend else { return }
        guard !isLoadingAttachment, opening == nil else {
            isSendingWhenLoaded = true
            return
        }
        let text = field?.string.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let ready = attachments.compactMap(\.content)
        guard !text.isEmpty || !ready.isEmpty else { return }
        let replaced = edited?.message.id
        clearField()
        thread.send(text, attachments: ready, instead: replaced)
        scrollToEnd()
        onLayoutChange?()
    }

    private func clearField() {
        isSendingWhenLoaded = false
        attachments = []
        edited = nil
        field?.setText("")
    }

    /// Puts a sent message back into the field, to send it differently.
    func edit(_ message: AIChatSentMessage) {
        edited = message
        attachments = message.message.content.attachments.map { AIChatAttachment($0) }
        field?.setText(message.message.content.text)
        focusField()
        onLayoutChange?()
    }

    func editLast() {
        if let last = thread.lastMessage, !thread.isAnswering { edit(last) }
    }

    func cancelEditing() {
        guard edited != nil else { return }
        clearField()
        onLayoutChange?()
    }

    func regenerate() {
        thread.regenerate()
        scrollToEnd()
    }

    func scrollToEnd() {
        scrollRequest += 1
    }

    // MARK: - Keys

    /// Takes back the last thing that asks for attention, and puts the window away when there is none.
    func escape() {
        if let approval = thread.approvals.first {
            thread.respond(.deny, to: approval.id)
        } else if edited != nil {
            cancelEditing()
        } else {
            onClose?(true)
        }
    }

    /// Says yes to the question above the field, or sends what is in it.
    func confirm(_ answer: AIToolApproval) {
        if let approval = thread.approvals.first {
            thread.respond(answer, to: approval.id)
        } else if answer == .allow {
            submit()
        }
    }

    func copyLastAnswer() {
        guard let text = thread.lastAnswer?.text, !text.isEmpty else { return }
        AIChatPasteboard.copyFormatted(text)
    }

    func focusField() {
        guard let field else { return }
        field.window?.makeFirstResponder(field)
    }

    // MARK: - Attaching

    private static let attachmentLimit = 10

    func attach(_ attachment: AIMessageAttachment) {
        add(AIChatAttachment(attachment))
    }

    @discardableResult
    private func add(_ attachment: AIChatAttachment) -> Bool {
        guard attachments.count < Self.attachmentLimit else {
            NSSound.beep()
            return false
        }
        attachments.append(attachment)
        service.prepareAnswer(in: thread.conversation)
        onLayoutChange?()
        return true
    }

    private func load(name: String, symbol: String, _ read: @escaping () async throws -> AIMessageAttachment) {
        let placeholder = AIChatAttachment(name: name, symbol: symbol, state: .loading)
        guard add(placeholder) else { return }
        Task { [weak self] in
            let state: AIChatAttachment.State
            do {
                state = .ready(try await read())
            } catch {
                state = .failed(error.localizedDescription)
            }
            guard let self, let index = self.attachments.firstIndex(where: { $0.id == placeholder.id }) else { return }
            self.attachments[index].state = state
            guard self.isSendingWhenLoaded, !self.isLoadingAttachment else { return }
            self.isSendingWhenLoaded = false
            // Not without what could not be read.
            if !self.attachments.contains(where: { if case .failed = $0.state { true } else { false } }) { self.submit() }
        }
    }

    func attach(_ files: [URL]) {
        for file in files {
            load(name: file.lastPathComponent, symbol: AIChatAttachment.symbol(of: file)) { try await AIMessageAttachment.file(at: file) }
        }
    }

    func attach(_ clip: ClipboardItem) {
        if let text = AIMessageAttachment.text(of: clip) {
            attach(text)
        } else {
            load(name: AIChatAttachment.name(of: clip), symbol: AIChatAttachment.symbol(of: clip)) { try await AIMessageAttachment.clip(clip) }
        }
    }

    func chooseFiles() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        // The chat window floats over everything else, so this has to as well.
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        panel.begin { [weak self] response in
            MainActor.assumeIsolated {
                guard let self else { return }
                if response == .OK { self.attach(panel.urls) }
                self.focusField()
            }
        }
    }

    func remove(_ attachment: AIChatAttachment) {
        attachments.removeAll { $0.id == attachment.id }
        onLayoutChange?()
    }

    /// Takes files, pictures and long text from a pasteboard as attachments. False for text that
    /// belongs into the field.
    func take(from pasteboard: NSPasteboard) -> Bool {
        if let files = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !files.isEmpty {
            attach(files)
            return true
        }
        if let text = pasteboard.string(forType: .string) {
            guard text.utf16.count > 2_000 || text.utf8.count(where: { $0 == 10 }) > 30 else { return false }
            attach(AIMessageAttachment.text(text))
            return true
        }
        for type in [NSPasteboard.PasteboardType.png, .tiff, NSPasteboard.PasteboardType("public.jpeg")] {
            guard let data = pasteboard.data(forType: type) else { continue }
            load(name: NSLocalizedString("粘贴的图片", comment: "AI chat attachment: name of a pasted picture"), symbol: "photo") {
                try await AIMessageAttachment.picture(data)
            }
            return true
        }
        return false
    }

    /// Reads the clips that are offered beside files, so the menu with them opens at once.
    func readRecentClips() {
        Task { [weak self] in
            let clips = await DeckDataStore.shared.fetchRecentItems(limit: 20, types: [])
            self?.recentClips = Array(clips.lazy.filter(AIChatAttachment.canAttach).prefix(6))
        }
    }

    // MARK: - Chats

    /// What is written in the field is not part of a chat yet and stays.
    func startNew() {
        cancelEditing()
        isSendingWhenLoaded = false
        opening = nil
        thread.lastActivity = Date()
        if !thread.isEmpty {
            leaveThread()
            thread = makeThread()
            onLayoutChange?()
        }
        focusField()
    }

    /// The window was away for long: a new chat, unless something is still going on.
    func startAfresh() {
        guard !thread.isAnswering, !hasText else { return }
        edited = nil
        attachments = []
        opening = nil
        if !thread.isEmpty { thread = makeThread() }
        showHistory(false)
        onLayoutChange?()
    }

    /// The chat that is highlighted in the history.
    var shownChat: UUID? { opening ?? thread.conversation?.id }

    /// Opens a chat. The current one stays on screen until the new one is loaded, so the view is never empty.
    func open(_ chat: AIConversationSummary) {
        guard chat.id != shownChat else { return }
        cancelEditing()
        // A message that waits was meant for the chat that was shown.
        isSendingWhenLoaded = false
        if chat.id == thread.conversation?.id {
            opening = nil
        } else if let running = background.first(where: { $0.conversation?.id == chat.id }) {
            show(running)
        } else {
            opening = chat.id
            let opened = makeThread()
            Task { [weak self] in
                await opened.load(chat.id)
                if self?.opening == chat.id { self?.show(opened) }
            }
        }
    }

    private func show(_ other: AIChatThread) {
        cancelEditing()
        leaveThread()
        background.removeAll { $0 === other }
        thread = other
        onLayoutChange?()
        if isSendingWhenLoaded, !isLoadingAttachment {
            isSendingWhenLoaded = false
            // A chat that could not be read would begin anew with the message.
            if thread.conversation != nil { submit() }
        }
    }

    private func leaveThread() {
        opening = nil
        if thread.isAnswering { background.append(thread) }
    }

    enum Activity {
        case answering
        /// Waits for a yes or no.
        case asking
    }

    /// What goes on in a chat, shown or not.
    func activity(in chat: AIConversationSummary) -> Activity? {
        guard let thread = (background + [thread]).first(where: { $0.conversation?.id == chat.id }), thread.isAnswering else { return nil }
        return thread.approvals.isEmpty ? .answering : .asking
    }

    /// Whether a chat that is not shown waits for a yes or no.
    var isAskedElsewhere: Bool { background.contains { !$0.approvals.isEmpty } }

    private func makeThread() -> AIChatThread {
        let thread = AIChatThread(service: service)
        thread.onChange = { [weak self] in self?.changed($0) }
        return thread
    }

    private func changed(_ thread: AIChatThread) {
        if !thread.isAnswering { background.removeAll { $0 === thread } }
        if !thread.approvals.isEmpty { onQuestion?() }
        guard thread === self.thread else { return }
        onLayoutChange?()
        if !thread.isAnswering, NSWorkspace.shared.isVoiceOverEnabled, let text = thread.failure?.text ?? thread.lastAnswer.map({ MarkdownExport.plainText($0.text) }) {
            AccessibilityNotification.Announcement(String(text.prefix(1_000))).post()
        }
    }

    private func conversationChanged(_ id: UUID?) {
        if isHistoryShown { history.load(after: .milliseconds(150)) }
        guard let shown = thread.conversation?.id, id == nil || id == shown, !thread.isAnswering else { return }
        Task { [weak self, thread] in
            let exists = await thread.reload()
            guard let self, self.thread === thread, !thread.isAnswering else { return }
            // Deleted in settings or by deckclip.
            if !exists { self.thread = self.makeThread() }
            self.onLayoutChange?()
        }
    }

    // MARK: - History

    func showHistory(_ isShown: Bool) {
        guard isShown != isHistoryShown else { return }
        isHistoryShown = isShown
        if isShown {
            history.load()
        } else {
            history.finishDeleting()
            history.query = ""
            focusField()
        }
        onLayoutChange?()
    }

    func search() {
        showHistory(true)
        // The field is there once the list has been drawn.
        DispatchQueue.main.async { [weak self] in
            guard let field = self?.searchField else { return }
            field.window?.makeFirstResponder(field)
        }
    }

    /// Leaves what is searched for first, then the search, then the history.
    func leaveSearch() {
        if !history.query.isEmpty {
            history.query = ""
            searchField?.stringValue = ""
        } else if thread.isEmpty {
            showHistory(false)
        } else {
            endSearch()
        }
    }

    /// Gives the keyboard back to the message field. What was searched for stays.
    func endSearch() {
        history.highlighted = nil
        focusField()
    }

    private var highlightedChat: AIConversationSummary? {
        history.visibleChats.first { $0.id == history.highlighted }
    }

    func openHighlighted() {
        guard let chat = highlightedChat ?? (history.query.isEmpty ? nil : history.visibleChats.first) else { return }
        open(chat)
        history.highlighted = nil
        focusField()
    }

    func deleteHighlighted() {
        guard let chat = highlightedChat else { return }
        history.moveHighlight(by: history.visibleChats.last?.id == chat.id ? -1 : 1)
        delete(chat)
    }

    func delete(_ chat: AIConversationSummary) {
        history.delete(chat)
        background.first { $0.conversation?.id == chat.id }?.stop()
        if chat.id == opening { opening = nil }
        if chat.id == thread.conversation?.id {
            thread.stop()
            thread = makeThread()
            onLayoutChange?()
        }
    }

    // MARK: - Answers

    /// Pastes an answer into the app that was in front and leaves the window, as pasting a clip does.
    func paste(_ markdown: String) {
        guard let targetApp else { return }
        onClose?(false)
        DeckViewModel.shared.pasteItemWithoutPresenting(
            AIChatPasteboard.clip(markdown), asPlainText: true, targetApplication: targetApp, fallbackToPreviousApplication: false
        )
    }

    func save(_ markdown: String) {
        DeckDataStore.shared.insertItem(AIChatPasteboard.clip(markdown))
    }

    func openAccountSettings() {
        onClose?(false)
        SettingsWindowController.shared.showWindow(selecting: .aiAssistant)
    }
}
