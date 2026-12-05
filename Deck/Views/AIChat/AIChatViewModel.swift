// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// ViewModel that drives the AI chat panel UI state machine.

import Foundation
import SwiftUI
import Combine

enum AIChatState: Equatable {
    case idle
    case active
    case loading
    case resolved

    static func == (lhs: AIChatState, rhs: AIChatState) -> Bool {
        switch (lhs, rhs) {
        case (.idle, .idle), (.active, .active), (.loading, .loading), (.resolved, .resolved):
            return true
        default:
            return false
        }
    }
}

// MARK: - Tool Call Status (for UI display)

struct AIToolCallStatus: Identifiable {
    let id = UUID()
    let callID: String
    let toolName: String
    let displayText: String
    let searchCount: Int
}

enum AIChatScrollReason: Equatable {
    case send
    case streaming
    case completion
    case toolStatus
    case toolPrompt
    case conversationSwitch
    case error
}

struct AIChatScrollRequest: Equatable {
    var sequence: UInt64 = 0
    var reason: AIChatScrollReason = .streaming
    var animated: Bool = true

    var forcesVisible: Bool {
        switch reason {
        case .send, .toolPrompt, .conversationSwitch, .error:
            return true
        case .streaming, .completion, .toolStatus:
            return false
        }
    }
}

@MainActor
final class AIChatScrollRequests: ObservableObject {
    @Published fileprivate(set) var latest = AIChatScrollRequest()
}

enum AIChatDisplayItem: Identifiable, Equatable {
    case message(AIMessage)
    case compactDivider(CompactBoundary)

    var id: UUID {
        switch self {
        case .message(let message):
            return message.id
        case .compactDivider(let boundary):
            return boundary.id
        }
    }
}

// MARK: - ViewModel

@MainActor
final class AIChatViewModel: ObservableObject {
    let composer = AIChatComposerState()

    @Published var chatState: AIChatState = .idle
    @Published var attachment: AIMessageAttachment?
    @Published var conversation: AIConversation?
    @Published var displayItems: [AIChatDisplayItem] = []
    @Published private(set) var hasStreamingContent: Bool = false
    @Published var isGenerating: Bool = false
    @Published private(set) var isAutoScrollLockedForCurrentReply: Bool = false
    @Published var errorMessage: String?
    @Published var toolCallStatus: AIToolCallStatus?
    @Published var pendingApproval: AIToolCall?
    @Published var compactingAttempt: Int = 0
    @Published var contextUsageSnapshot: AIService.ContextUsageSnapshot?

    @Published var showSidebar: Bool = false
    @Published var conversations: [AIConversationSummary] = []
    @Published var sidebarSearchText: String = ""
    @Published var sidebarHasMore: Bool = false
    @Published var isSidebarLoading: Bool = false
    @Published var isSidebarSearchFocused: Bool = false

    let scrollRequests = AIChatScrollRequests()

    private let aiService = AIService.shared
    let streamingRenderState = AIStreamingRenderState()
    private var streamTask: Task<Void, Never>?
    private var streamFlushTask: Task<Void, Never>?
    private var pendingStreamBuffer: String = ""
    private var streamingAccumulator = AIStreamingTextAccumulator()
    private var deferredConversationUpdateAfterStreaming: AIConversation?
    /// Keeps text streaming smooth without redrawing the whole SwiftUI view at 60fps.
    private let streamFlushIntervalNanoseconds: UInt64 = 70_000_000 // 70ms
    private let streamScrollInterval: CFTimeInterval = 0.42
    private let streamScrollMinimumDeltaCharacters = 420
    private let streamScrollMinimumLineDelta = 2
    private var lastStreamScrollAt: CFAbsoluteTime = 0
    private var lastStreamScrollTextCount = 0
    private var lastStreamScrollLineCount = 0
    private var conversationSelectionTask: Task<Void, Never>?
    private var sidebarLoadTask: Task<Void, Never>?
    private var sidebarSearchTask: Task<Void, Never>?
    private var sidebarCursor: AIConversationCursor?
    private let sidebarPageSize = 30
    private var searchCallCount = 0
    private var toolStatusClearTask: Task<Void, Never>?
    private var toolStatusVisibleUntil: Date?
    private var contextUsageRefreshTask: Task<Void, Never>?
    private var activeViewStreamID: UUID?
    /// Short debounce so rapid `scheduleContextUsageRefresh` calls coalesce into one `estimateContextUsageSnapshot`.
    private let contextUsageRefreshDebounceNanoseconds: UInt64 = 80_000_000
    private let minimumToolStatusDisplayDuration: TimeInterval = 0.45

    deinit {
        pendingApprovalRequest?.continuation.resume(returning: false)
    }

    var currentModelName: String {
        let config = AIProviderConfiguration.fromUserDefaults()
        return config.selectedModel
    }

    var isExpanded: Bool {
        chatState == .loading || chatState == .resolved || !displayItems.isEmpty
    }

    var isCompacting: Bool {
        compactingAttempt > 0
    }

    var compactingStatusText: String? {
        guard compactingAttempt > 0 else { return nil }
        if compactingAttempt > 1 {
            return "Compacting... +\(compactingAttempt)"
        }
        return "Compacting..."
    }

    var shouldShowContextUsageIndicator: Bool {
        isExpanded && contextUsageSnapshot != nil
    }

    // MARK: - Actions

    func sendComposerDraft() {
        send(
            text: composer.text,
            attachment: attachment,
            clearComposer: true,
            clearCurrentAttachment: true
        )
    }

    func send(
        text rawText: String,
        attachment sendAttachment: AIMessageAttachment? = nil,
        clearComposer: Bool = false,
        clearCurrentAttachment: Bool = false
    ) {
        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty || sendAttachment != nil else { return }
        guard !isGenerating, streamTask == nil else { return }

        let sendText = text
        if clearComposer {
            composer.clear()
        }
        if clearCurrentAttachment {
            attachment = nil
        }
        errorMessage = nil
        searchCallCount = 0
        clearToolCallStatus(force: true)
        // Defensive reset so a buffering task from the previous request cannot linger.
        resetStreamingBuffer()
        resetAutoScrollLockForCurrentReply()

        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
            chatState = .loading
        }
        isGenerating = true

        let viewStreamID = UUID()
        activeViewStreamID = viewStreamID

        streamTask = Task(priority: .userInitiated) { [weak self, aiService] in
            guard !Task.isCancelled, self?.activeViewStreamID == viewStreamID else { return }
            do {
                let (updatedConversation, stream) = try await aiService.sendUserMessage(
                    text: sendText,
                    attachment: sendAttachment,
                    in: self?.conversation,
                    approvalHandler: { [weak self] toolCall in
                        await self?.requestApproval(for: toolCall, streamID: viewStreamID) ?? false
                    }
                )

                do {
                    guard let self, self.activeViewStreamID == viewStreamID else { return }
                    self.conversation = updatedConversation
                    self.displayItems = self.makeDisplayItems(from: updatedConversation)
                    self.scheduleContextUsageRefresh(for: updatedConversation)
                    self.requestScrollToBottom(reason: .send)
                }

                for try await event in stream {
                    if Task.isCancelled { break }
                    guard let self, self.activeViewStreamID == viewStreamID else { return }

                    switch event {
                    case .textDelta(let delta):
                        if self.compactingAttempt != 0 {
                            self.compactingAttempt = 0
                        }
                        self.enqueueStreamingDelta(delta)
                        if self.chatState != .resolved {
                            withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                                self.chatState = .resolved
                            }
                        }
                        if self.toolCallStatus != nil {
                            self.clearToolCallStatus()
                        }

                    case .toolCall(let call):
                        self.compactingAttempt = 0
                        self.handleToolCallUI(call)

                    case .conversationUpdated(let updatedConversation):
                        let shouldDeferConversationUpdate = self.shouldDeferConversationUpdateUntilStreamingEnds
                        self.conversation = updatedConversation
                        if shouldDeferConversationUpdate {
                            // Keep the live tail visible until .done hands off to the
                            // persisted transcript, so the layout never briefly doubles.
                            self.deferredConversationUpdateAfterStreaming = updatedConversation
                        } else {
                            self.deferredConversationUpdateAfterStreaming = nil
                            self.displayItems = self.makeDisplayItems(from: updatedConversation)
                        }

                    case .compacting(let attempt):
                        self.compactingAttempt = max(0, attempt)

                    case .compactCompleted:
                        self.compactingAttempt = 0
                        self.scheduleContextUsageRefresh()

                    case .done(let message):
                        self.compactingAttempt = 0
                        // Merge the last batch straight into the completed message to avoid publishing another streaming frame.
                        self.streamFlushTask?.cancel()
                        self.streamFlushTask = nil
                        self.flushPendingStreamBuffer(publishRenderState: false)

                        let streamedFinalText = self.streamingAccumulator.fullText
                        self.pendingStreamBuffer.removeAll(keepingCapacity: false)

                        var finalMessage = message
                        if !streamedFinalText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            // Trust the text already shown while streaming, so format differences in the done packet cannot cause a visible jump.
                            finalMessage.content.text = streamedFinalText
                        } else if finalMessage.content.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            finalMessage.content.text = streamedFinalText
                        }

                        if let currentConversation = self.consumeConversationForCompletion(with: finalMessage) {
                            self.conversation = currentConversation
                            self.displayItems = self.makeDisplayItems(from: currentConversation)
                        } else {
                            var items = self.displayItems
                            if !items.contains(where: {
                                guard case .message(let existing) = $0 else { return false }
                                return existing.id == finalMessage.id
                            }) {
                                items.append(.message(finalMessage))
                            }
                            self.displayItems = items
                        }

                        self.clearStreamingDisplay()
                        self.scheduleContextUsageRefresh()
                        self.requestScrollToBottom(reason: .completion)

                    case .error(let error):
                        self.compactingAttempt = 0
                        self.errorMessage = error.localizedDescription
                        self.requestScrollToBottom(reason: .error)
                    }
                }
            } catch is CancellationError {
                // User cancelled - OK
            } catch {
                guard let self, self.activeViewStreamID == viewStreamID else { return }
                self.compactingAttempt = 0
                self.errorMessage = self.friendlyErrorMessage(for: error)
                self.requestScrollToBottom(reason: .error)
            }

            guard let self, self.activeViewStreamID == viewStreamID else { return }
            self.isGenerating = false
            self.compactingAttempt = 0
            self.resetAutoScrollLockForCurrentReply()
            self.clearToolCallStatus()
            self.streamTask = nil
            self.activeViewStreamID = nil
            if self.chatState == .loading {
                withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                    self.chatState = self.displayItems.isEmpty ? .idle : .resolved
                }
            }
        }
    }

    func stopGenerating() {
        streamTask?.cancel()
        streamTask = nil
        activeViewStreamID = nil
        contextUsageRefreshTask?.cancel()
        contextUsageRefreshTask = nil
        resetStreamingBuffer()
        isGenerating = false
        compactingAttempt = 0
        resetAutoScrollLockForCurrentReply()
        clearToolCallStatus(force: true)
        clearStreamingDisplay()
        if pendingApproval != nil {
            rejectToolCall()
        }
        if chatState == .loading {
            withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                chatState = displayItems.isEmpty ? .idle : .resolved
            }
        }
    }

    func prepareForClose() {
        streamTask?.cancel()
        streamTask = nil
        activeViewStreamID = nil
        streamFlushTask?.cancel()
        streamFlushTask = nil
        contextUsageRefreshTask?.cancel()
        contextUsageRefreshTask = nil
        conversationSelectionTask?.cancel()
        conversationSelectionTask = nil
        cancelSidebarTasks()
        toolStatusClearTask?.cancel()
        toolStatusClearTask = nil
        resetStreamingBuffer()
        resetAutoScrollLockForCurrentReply()
        cancelPendingApprovalIfNeeded()
        clearToolCallStatus(force: true)
        isGenerating = false
        compactingAttempt = 0
    }

    func regenerate() {
        guard let conv = conversation, !conv.messages.isEmpty else { return }

        var msgs = conv.messages
        guard let lastUserIndex = msgs.lastIndex(where: { $0.role == .user }) else { return }

        let lastUser = msgs[lastUserIndex]

        msgs.removeSubrange(lastUserIndex..<msgs.endIndex)

        var updatedConv = conv
        updatedConv.replaceMessages(msgs)
        conversation = updatedConv
        displayItems = makeDisplayItems(from: updatedConv)
        send(text: lastUser.content.text, attachment: lastUser.content.attachment)
    }

    func newConversation() {
        streamTask?.cancel()
        streamTask = nil
        activeViewStreamID = nil
        resetStreamingBuffer()
        conversation = nil
        displayItems = []
        contextUsageSnapshot = nil
        composer.clear()
        attachment = nil
        errorMessage = nil
        isGenerating = false
        compactingAttempt = 0
        resetAutoScrollLockForCurrentReply()
        clearToolCallStatus(force: true)
        searchCallCount = 0
        conversationSelectionTask?.cancel()
        conversationSelectionTask = nil
        cancelSidebarTasks()
        cancelPendingApprovalIfNeeded()
        // A new chat stays expanded and only clears the content area, avoiding a collapse back to the capsule.
        chatState = .resolved
        scheduleContextUsageRefresh(for: nil)
        aiService.prepareAgentForNewChat()
    }

    func setAttachment(_ att: AIMessageAttachment?) {
        attachment = att
        if att != nil {
            withAnimation(.spring(response: 0.25, dampingFraction: 0.9)) {
                chatState = .active
            }
        }
    }

    func removeAttachment() {
        attachment = nil
        // Keep behavior aligned with "new conversation":
        // after removing the chip, stay in expanded mode instead of collapsing to capsule.
        withAnimation(.spring(response: 0.20, dampingFraction: 0.9)) {
            chatState = .resolved
        }
        scheduleContextUsageRefresh()
    }

    // MARK: - Sidebar

    func loadConversations(reset: Bool = true) {
        sidebarLoadTask?.cancel()

        let query = sidebarSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if reset {
            sidebarCursor = nil
            sidebarHasMore = false
        }
        let cursor = reset ? nil : sidebarCursor
        if !isSidebarLoading { isSidebarLoading = true }

        sidebarLoadTask = Task(priority: .userInitiated) { [weak self, aiService, sidebarPageSize] in
            let started = CFAbsoluteTimeGetCurrent()

            let page = await aiService.listConversations(
                query: query,
                cursor: cursor,
                limit: sidebarPageSize
            )
            guard !Task.isCancelled, let self else { return }

            if reset {
                self.conversations = page.items
            } else {
                var seen = Set(self.conversations.map(\.id))
                let deduped = page.items.filter { seen.insert($0.id).inserted }
                self.conversations.append(contentsOf: deduped)
            }

            self.sidebarCursor = page.nextCursor
            self.sidebarHasMore = page.hasMore
            self.sidebarLoadTask = nil
            self.isSidebarLoading = false
            let elapsedMs = Int((CFAbsoluteTimeGetCurrent() - started) * 1000)
            await log.debug("AIChat: 侧栏\(reset ? "首屏" : "翻页")加载 \(page.items.count) 条，耗时 \(elapsedMs)ms")
        }
    }

    func scheduleSidebarSearch() {
        sidebarSearchTask?.cancel()
        sidebarSearchTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled, let self else { return }
            self.sidebarSearchTask = nil
            self.loadConversations(reset: true)
        }
    }

    func cancelSidebarTasks() {
        sidebarLoadTask?.cancel()
        sidebarSearchTask?.cancel()
        sidebarLoadTask = nil
        sidebarSearchTask = nil
        if isSidebarLoading { isSidebarLoading = false }
    }

    func loadMoreConversationsIfNeeded(current summary: AIConversationSummary) {
        guard sidebarHasMore, !isSidebarLoading else { return }
        guard let index = conversations.firstIndex(where: { $0.id == summary.id }) else { return }
        let thresholdIndex = max(conversations.count - 6, 0)
        if index >= thresholdIndex {
            loadConversations(reset: false)
        }
    }

    func selectConversation(_ summary: AIConversationSummary) {
        streamTask?.cancel()
        streamTask = nil
        activeViewStreamID = nil
        resetStreamingBuffer()
        isGenerating = false
        compactingAttempt = 0
        resetAutoScrollLockForCurrentReply()
        clearStreamingDisplay()
        cancelPendingApprovalIfNeeded()
        clearToolCallStatus(force: true)
        errorMessage = nil
        contextUsageSnapshot = nil

        conversationSelectionTask?.cancel()
        conversationSelectionTask = Task(priority: .userInitiated) { [weak self, aiService] in
            do {
                try Task.checkCancellation()
                let conv = try await aiService.loadConversation(id: summary.id)
                guard !Task.isCancelled, let self else { return }
                self.conversation = conv
                self.displayItems = self.makeDisplayItems(from: conv)
                withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                    self.chatState = self.displayItems.isEmpty ? .idle : .resolved
                }
                self.scheduleContextUsageRefresh(for: conv)
                self.requestScrollToBottom(reason: .conversationSwitch)
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.errorMessage = self.friendlyErrorMessage(for: error)
            }
        }
    }

    func deleteConversation(_ summary: AIConversationSummary) {
        Task { [weak self, aiService] in
            do {
                try await aiService.deleteConversation(id: summary.id)
                guard let self else { return }
                if self.conversation?.id == summary.id {
                    self.newConversation()
                }
                self.loadConversations(reset: true)
            } catch {
                guard let self else { return }
                self.errorMessage = self.friendlyErrorMessage(for: error)
            }
        }
    }

    func renameConversation(_ summary: AIConversationSummary, newTitle: String) {
        Task { [weak self, aiService] in
            do {
                try await aiService.renameConversation(id: summary.id, newTitle: newTitle)
                guard let self else { return }
                self.loadConversations(reset: true)
                if self.conversation?.id == summary.id {
                    self.conversation?.title = newTitle
                }
            } catch {
                guard let self else { return }
                self.errorMessage = self.friendlyErrorMessage(for: error)
            }
        }
    }

    // MARK: - Tool Approval

    private func requestApproval(for toolCall: AIToolCall, streamID: UUID) async -> Bool {
        let approvalID = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled, activeViewStreamID == streamID,
                      pendingApprovalRequest == nil else {
                    continuation.resume(returning: false)
                    return
                }
                pendingApprovalRequest = (approvalID, continuation)
                pendingApproval = toolCall
                requestScrollToBottom(reason: .toolPrompt)
            }
        } onCancel: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.pendingApprovalRequest?.id == approvalID else { return }
                self.cancelPendingApprovalIfNeeded()
            }
        }
    }

    private var pendingApprovalRequest: (id: UUID, continuation: CheckedContinuation<Bool, Never>)?

    /// Ends a pending tool approval with `false` without duplicate `resume` (e.g. new chat, switch conversation, teardown).
    private func cancelPendingApprovalIfNeeded() {
        let continuation = pendingApprovalRequest?.continuation
        pendingApprovalRequest = nil
        pendingApproval = nil
        continuation?.resume(returning: false)
    }

    func approveToolCall() {
        let continuation = pendingApprovalRequest?.continuation
        pendingApprovalRequest = nil
        pendingApproval = nil
        continuation?.resume(returning: true)
        requestScrollToBottom(reason: .toolPrompt)
    }

    func rejectToolCall() {
        cancelPendingApprovalIfNeeded()
        clearToolCallStatus(force: true)
        requestScrollToBottom(reason: .toolPrompt)
    }

    // MARK: - Private

    private func handleToolCallUI(_ call: AIToolCall) {
        if call.approved == false {
            clearToolCallStatus(force: true)
            requestScrollToBottom(reason: .toolStatus)
            return
        }

        let isSameDisplayedCall = toolCallStatus?.callID == call.id

        if call.result != nil || call.approved != nil {
            if isSameDisplayedCall {
                clearToolCallStatus()
            } else if let status = makeToolCallStatus(for: call, isSameDisplayedCall: false) {
                showToolCallStatus(status)
            } else {
                clearToolCallStatus()
            }
        } else {
            if let status = makeToolCallStatus(for: call, isSameDisplayedCall: isSameDisplayedCall) {
                showToolCallStatus(status)
            } else {
                clearToolCallStatus(force: true)
            }
        }

        requestScrollToBottom(reason: .toolStatus)
    }

    private func makeToolCallStatus(for call: AIToolCall, isSameDisplayedCall: Bool) -> AIToolCallStatus? {
        if call.tool == "search_clipboard" {
            if !isSameDisplayedCall {
                searchCallCount += 1
            }
            let query = call.parameters["query"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let displayQuery = query.isEmpty ? "(empty)" : query
            let suffix = searchCallCount > 1 ? " +\(searchCallCount - 1)" : ""
            return AIToolCallStatus(
                callID: call.id,
                toolName: call.tool,
                displayText: "Searching \"\(displayQuery)\"\(suffix)",
                searchCount: searchCallCount
            )
        }

        let displayText: String = switch call.tool {
        case "write_clipboard":         "Writing to clipboard..."
        case "delete_clipboard":        "Deleting..."
        case "list_script_plugins":     "Listing plugins..."
        case "read_script_plugin":      "Reading plugin..."
        case "read_skill_detail":       "Reading skill..."
        case "record_memory":           "Saving memory..."
        case "delete_memory":           "Deleting memory..."
        case "save_session_context":    "Saving session context..."
        case "read_session_context":    "Reading session context..."
        case "delete_session_context":  "Deleting session context..."
        case "run_script_transform":    "Running script plugin..."
        case "generate_script_plugin":  "Creating script plugin..."
        case "modify_script_plugin":    "Modifying script plugin..."
        case "delete_script_plugin":    "Deleting script plugin..."
        case "generate_smart_rule":     "Creating smart rule..."
        case "list_smart_rules":        "Listing smart rules..."
        case "read_smart_rule":         "Reading smart rule..."
        case "modify_smart_rule":       "Modifying smart rule..."
        case "delete_smart_rule":       "Deleting smart rule..."
        default:                        "Running \(call.tool)..."
        }

        return AIToolCallStatus(
            callID: call.id,
            toolName: call.tool,
            displayText: displayText,
            searchCount: 0
        )
    }

    private func showToolCallStatus(_ status: AIToolCallStatus) {
        toolStatusClearTask?.cancel()
        toolStatusClearTask = nil
        toolCallStatus = status
        toolStatusVisibleUntil = Date().addingTimeInterval(minimumToolStatusDisplayDuration)
    }

    private func clearToolCallStatus(force: Bool = false) {
        if force {
            toolStatusClearTask?.cancel()
            toolStatusClearTask = nil
            toolStatusVisibleUntil = nil
            toolCallStatus = nil
            return
        }

        guard toolCallStatus != nil else {
            toolStatusClearTask?.cancel()
            toolStatusClearTask = nil
            toolStatusVisibleUntil = nil
            return
        }

        let remaining = toolStatusVisibleUntil?.timeIntervalSinceNow ?? 0
        guard remaining > 0 else {
            toolStatusClearTask?.cancel()
            toolStatusClearTask = nil
            toolStatusVisibleUntil = nil
            toolCallStatus = nil
            return
        }

        // The existing task already targets the same visible-until deadline.
        guard toolStatusClearTask == nil else { return }
        toolStatusClearTask = Task { [weak self] in
            let nanoseconds = UInt64(remaining * 1_000_000_000)
            try? await Task.sleep(nanoseconds: nanoseconds)
            guard !Task.isCancelled else { return }
            self?.clearToolCallStatus(force: true)
        }
    }

    private func makeDisplayItems(from conversation: AIConversation) -> [AIChatDisplayItem] {
        let groupedBoundaries = Dictionary(grouping: conversation.compactBoundaries, by: \.messageIndex)
        var items: [AIChatDisplayItem] = []
        items.reserveCapacity(conversation.messages.count + conversation.compactBoundaries.count)

        for (index, message) in conversation.messages.enumerated() {
            if message.isVisibleToUser {
                items.append(.message(message))
            }

            if let boundaries = groupedBoundaries[index] {
                for boundary in boundaries.sorted(by: { $0.timestamp < $1.timestamp }) {
                    items.append(.compactDivider(boundary))
                }
            }
        }

        return items
    }

    // MARK: - Streaming Buffering

    private func enqueueStreamingDelta(_ delta: String) {
        guard !delta.isEmpty else { return }
        pendingStreamBuffer.append(contentsOf: delta)
        scheduleStreamFlushIfNeeded()
    }

    private func scheduleStreamFlushIfNeeded() {
        guard streamFlushTask == nil else { return }
        streamFlushTask = Task { [weak self, streamFlushIntervalNanoseconds] in
            try? await Task.sleep(nanoseconds: streamFlushIntervalNanoseconds)
            guard !Task.isCancelled else { return }
            self?.flushPendingStreamBuffer()
        }
    }

    private func flushPendingStreamBuffer(publishRenderState: Bool = true) {
        guard !pendingStreamBuffer.isEmpty else {
            streamFlushTask = nil
            return
        }

        let flushedText = pendingStreamBuffer
        autoreleasepool {
            streamingAccumulator.append(flushedText)
        }
        if publishRenderState {
            streamingRenderState.replace(with: streamingAccumulator.fullText)
        }
        if !hasStreamingContent, streamingAccumulator.hasContent {
            hasStreamingContent = true
        }
        pendingStreamBuffer.removeAll(keepingCapacity: true)
        requestScrollToBottom(reason: .streaming)
        streamFlushTask = nil
    }

    private func resetStreamingBuffer() {
        streamFlushTask?.cancel()
        streamFlushTask = nil
        pendingStreamBuffer.removeAll(keepingCapacity: false)
        deferredConversationUpdateAfterStreaming = nil
        lastStreamScrollAt = 0
        lastStreamScrollTextCount = 0
        lastStreamScrollLineCount = 0
        clearStreamingDisplay()
    }

    func handleExpandedVisibilityChanged() {
        if isExpanded {
            scheduleContextUsageRefresh()
        }
    }

    private func requestScrollToBottom(reason: AIChatScrollReason) {
        guard shouldAutoScroll(for: reason) else { return }

        if AIChatScrollRequest(reason: reason, animated: false).forcesVisible {
            lastStreamScrollAt = CFAbsoluteTimeGetCurrent()
            lastStreamScrollTextCount = streamingAccumulator.characterCount
            lastStreamScrollLineCount = streamingAccumulator.lineBreakCount
            emitScrollRequest(reason: reason)
            return
        }

        let now = CFAbsoluteTimeGetCurrent()
        let deltaCount = streamingAccumulator.characterCount - lastStreamScrollTextCount
        let deltaLines = streamingAccumulator.lineBreakCount - lastStreamScrollLineCount
        let shouldScroll = deltaLines >= streamScrollMinimumLineDelta
            || deltaCount >= streamScrollMinimumDeltaCharacters
            || now - lastStreamScrollAt >= streamScrollInterval

        guard shouldScroll else { return }
        lastStreamScrollAt = now
        lastStreamScrollTextCount = streamingAccumulator.characterCount
        lastStreamScrollLineCount = streamingAccumulator.lineBreakCount
        emitScrollRequest(reason: reason)
    }

    private func emitScrollRequest(reason: AIChatScrollReason) {
        scrollRequests.latest = AIChatScrollRequest(
            sequence: scrollRequests.latest.sequence &+ 1,
            reason: reason,
            animated: scrollAnimationEnabled(for: reason)
        )
    }

    private func scrollAnimationEnabled(for reason: AIChatScrollReason) -> Bool {
        switch reason {
        case .send, .toolStatus:
            return true
        case .streaming:
            return false
        case .completion, .toolPrompt, .conversationSwitch, .error:
            return false
        }
    }

    private var shouldDeferConversationUpdateUntilStreamingEnds: Bool {
        isGenerating && (hasStreamingContent || !pendingStreamBuffer.isEmpty || streamingAccumulator.hasContent)
    }

    private func consumeConversationForCompletion(with finalMessage: AIMessage) -> AIConversation? {
        let currentConversation = deferredConversationUpdateAfterStreaming ?? conversation
        deferredConversationUpdateAfterStreaming = nil

        guard var currentConversation else { return nil }

        if let existingIndex = currentConversation.messages.lastIndex(where: { $0.id == finalMessage.id }) {
            // Prefer the persisted conversation structure when it already contains the
            // final assistant turn. This preserves hidden tool-dispatch messages and
            // keeps visible assistant messages from regaining toolCalls metadata.
            var mergedMessage = currentConversation.messages[existingIndex]
            mergedMessage.role = finalMessage.role
            mergedMessage.timestamp = finalMessage.timestamp
            mergedMessage.content.text = finalMessage.content.text
            mergedMessage.content.attachment = finalMessage.content.attachment
            mergedMessage.content.format = finalMessage.content.format
            currentConversation.messages[existingIndex] = mergedMessage
        } else {
            currentConversation.append(finalMessage)
        }

        return currentConversation
    }

    func lockAutoScrollForCurrentReply() {
        guard isGenerating, !isAutoScrollLockedForCurrentReply else { return }
        isAutoScrollLockedForCurrentReply = true
    }

    func shouldAutoScroll(for reason: AIChatScrollReason) -> Bool {
        !(isGenerating && isAutoScrollLockedForCurrentReply)
    }

    private func resetAutoScrollLockForCurrentReply() {
        guard isAutoScrollLockedForCurrentReply else { return }
        isAutoScrollLockedForCurrentReply = false
    }

    private func clearStreamingDisplay() {
        streamingAccumulator.clear()
        streamingRenderState.clear()
        if hasStreamingContent {
            hasStreamingContent = false
        }
    }

    private func scheduleContextUsageRefresh(for conversation: AIConversation? = nil) {
        contextUsageRefreshTask?.cancel()
        let explicitConversation = conversation
        let debounceNs = contextUsageRefreshDebounceNanoseconds
        contextUsageRefreshTask = Task(priority: .utility) { [weak self, aiService] in
            try? await Task.sleep(nanoseconds: debounceNs)
            guard !Task.isCancelled, self != nil else { return }
            let targetConversation = explicitConversation ?? self?.conversation
            let snapshot = await aiService.estimateContextUsageSnapshot(for: targetConversation)
            guard !Task.isCancelled, let self else { return }
            self.contextUsageSnapshot = snapshot
        }
    }

    private func friendlyErrorMessage(for error: Error) -> String {
        if let providerError = error as? AIProviderError {
            let message = providerError.localizedDescription
            return message.isEmpty ? "未知错误" : message
        }
        let desc = error.localizedDescription
        if desc.contains("timed out") || desc.contains("timeout") {
            return "连接超时，请检查网络后重试"
        }
        if desc.contains("429") {
            return "请求过于频繁，请稍后再试"
        }
        if desc.contains("401") || desc.contains("Unauthorized") {
            return "认证失败，请检查 API 配置"
        }
        if desc.contains("Connection refused") || desc.contains("Could not connect") {
            return "无法连接服务器，请检查网络或服务地址"
        }
        return desc
    }
}
