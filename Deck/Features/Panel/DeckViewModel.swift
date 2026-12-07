// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Observation
import SwiftUI

enum FocusArea: Hashable {
    case search
    case tags
    case history
    case newTag
    case editTag
}

@MainActor
@Observable
final class DeckViewModel {
    static let shared = DeckViewModel()

    var layoutMode: LayoutMode = LayoutMode(rawValue: DeckUserDefaults.layoutMode) ?? .horizontal
    var verticalPanelSide: VerticalPanelSide = VerticalPanelSide(rawValue: DeckUserDefaults.verticalPanelSide) ?? .right
    var horizontalPanelHeight: CGFloat = CGFloat(DeckUserDefaults.horizontalPanelHeight)
    
    var query: String = ""
    var isSearching: Bool = false
    var pendingSearchCharacter: String?  // Character to append when switching to search mode
    var isVimInsertModeActive: Bool = false
    
    var focusArea: FocusArea = .history
    var isShowingDeleteConfirm: Bool = false
    var focusRefreshToken: Int = 0
    var searchSelectAllToken: Int = 0
    var panelPresentationToken: Int = 0
    var isEditingItemTitle: Bool = false
    var titleEditingResetToken: Int = 0
    var suppressSearchFocusUntil: Date? = nil

    enum RulePickerMode: Equatable {
        case list
        case hint
    }

    var isRulePickerPresented: Bool = false
    var rulePickerMode: RulePickerMode = .list
    var rulePickerSelectionIndex: Int = 0
    var rulePickerInsertionIndex: Int = 0
    var rulePickerHintKind: SearchRuleKind? = nil
    var pendingRuleInsertKind: SearchRuleKind? = nil
    var rulePickerDeleteRequestToken: Int = 0
    var rulePickerDeleteIndex: Int = 0

    var isRuleHintVisible: Bool {
        isRulePickerPresented && rulePickerMode == .hint
    }

    @ObservationIgnored
    var pendingRestoreFocusArea: FocusArea?
    @ObservationIgnored
    var pendingRestoreVimInsertMode: Bool?
    @ObservationIgnored
    var pendingRestoreSetAt: Date?
    
    var tags: [DeckTag] = []
    var selectedTagId: Int = 1
    var isTagReordering: Bool = false
    
    var isCreatingTag: Bool = false
    var newTagName: String = String(localized: "新标签")
    var newTagColorIndex: Int = 1
    
    var editingTagId: Int?
    var editingTagName: String = ""
    var editingTagColorIndex: Int = 0
    
    var isVerticalPanelOnLeft: Bool {
        layoutMode == .vertical && verticalPanelSide == .left
    }

    /// Dynamic card size for horizontal mode, grows with panel height.
    var horizontalCardSize: CGFloat {
        // Reserve room for the taller queue bar so toggling it keeps card sizes stable.
        let overhead = Const.horizontalToolbarInset + Const.horizontalToolbarHeight
            + Const.horizontalToolbarListSpacing + Const.space4 * 2 + Const.horizontalQueueBarHeight
        return max(horizontalPanelHeight - overhead, Const.cardSize)
    }

    var selectedTag: DeckTag? {
        tags.first { $0.id == selectedTagId }
    }
    
    var isEditingTag: Bool {
        editingTagId != nil
    }
    
    var newTagColor: Color {
        DeckTag.colorPalette[newTagColorIndex % DeckTag.colorPalette.count]
    }
    
    var editingTagColor: Color {
        guard editingTagColorIndex >= 0, editingTagColorIndex < DeckTag.colorPalette.count else {
            return .blue
        }
        return DeckTag.colorPalette[editingTagColorIndex]
    }
    
    // MARK: - Private
    private let dataStore = DeckDataStore.shared
    private var searchTask: Task<Void, Never>?
    private struct SearchRequest: Equatable {
        let keyword: String
        let ruleFilters: SearchRuleFilters
        let typeFilter: [String]?
        let tagId: Int
        let isDefaultTag: Bool
        let mode: SearchMode
    }
    private var lastSearchRequest: SearchRequest?

    var hasPendingSearch: Bool { searchTask != nil || dataStore.isSearchResultPending }

    /// Reset search state - call when panel opens
    func resetSearchState() {
        cancelPendingSearch()
        query = ""
        selectedTagId = 1
        isSearching = false
        dismissRulePicker()
    }

    func cancelPendingSearch() {
        searchTask?.cancel()
        searchTask = nil
        lastSearchRequest = nil
    }

    func refreshSearchFocus() {
        focusRefreshToken &+= 1
    }

    func suppressSearchFocus(for interval: TimeInterval) {
        suppressSearchFocusUntil = Date().addingTimeInterval(interval)
    }

    var isSearchFocusSuppressed: Bool {
        if let until = suppressSearchFocusUntil {
            return Date() < until
        }
        return false
    }

    func requestSearchSelectAll() {
        searchSelectAllToken &+= 1
    }

    func notePanelWillPresent() {
        panelPresentationToken &+= 1
    }

    func resetTitleEditing() {
        isEditingItemTitle = false
        titleEditingResetToken &+= 1
    }

    func notePendingRestore(focusArea: FocusArea, vimInsertMode: Bool?) {
        pendingRestoreFocusArea = focusArea
        pendingRestoreVimInsertMode = vimInsertMode
        pendingRestoreSetAt = Date()
    }

    func consumePendingRestore(maxAge: TimeInterval) -> (FocusArea?, Bool?) {
        defer {
            pendingRestoreFocusArea = nil
            pendingRestoreVimInsertMode = nil
            pendingRestoreSetAt = nil
        }

        guard let setAt = pendingRestoreSetAt,
              Date().timeIntervalSince(setAt) <= maxAge else {
            return (nil, nil)
        }
        return (pendingRestoreFocusArea, pendingRestoreVimInsertMode)
    }

    
    init() {
        #if DEBUG
        if MemOptIsolation.isActive {
            tags = DeckTag.systemTags
            return
        }
        #endif
        loadTags()
    }
    
    // MARK: - Search
    func onSearchChanged(debounceInput: Bool = true) {
        let parsed = SearchRuleParser.parse(query)
        let request = SearchRequest(
            keyword: parsed.keyword,
            ruleFilters: parsed.ruleFilters,
            typeFilter: getTypeFilterForCurrentTag(),
            tagId: getTagFilterForCurrentTag(),
            isDefaultTag: selectedTagId == 1,
            mode: DeckUserDefaults.searchMode
        )
        guard request != lastSearchRequest else { return }
        lastSearchRequest = request
        searchTask?.cancel()
        dataStore.cancelSupersededSearch()

        let total = dataStore.totalCount
        let delay: Duration
        if !debounceInput || query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            delay = .zero
        } else if DeckUserDefaults.securityModeEnabled || total > 50_000 {
            delay = .milliseconds(240)
        } else if total > 20_000 {
            delay = .milliseconds(180)
        } else if !dataStore.isPanelActive {
            delay = .milliseconds(120)
        } else {
            delay = .milliseconds(60)
        }

        searchTask = Task { @MainActor [weak self] in
            if delay > .zero {
                try? await Task.sleep(for: delay)
            }
            guard !Task.isCancelled else { return }
            self?.performPendingSearch()
        }
    }

    func clearQuery() {
        dismissRulePicker()
        guard !query.isEmpty else { return }
        query = ""
        onSearchChanged()
    }

    func flushPendingSearch() {
        guard dataStore.isPanelActive, searchTask != nil else { return }
        searchTask?.cancel()
        performPendingSearch()
    }

    private func performPendingSearch() {
        guard dataStore.isPanelActive, searchTask != nil, let request = lastSearchRequest else { return }
        searchTask = nil
        if request.keyword.isEmpty && request.ruleFilters.isEmpty && request.isDefaultTag {
            dataStore.resetToDefault()
            isSearching = false
        } else {
            dataStore.search(
                keyword: request.keyword,
                typeFilter: request.typeFilter,
                tagId: request.tagId,
                ruleFilters: request.ruleFilters,
                searchMode: request.mode
            )
            isSearching = true
        }
    }

    @discardableResult
    func pasteIntoPanelEditor(_ editor: NSTextView?, from sender: Any?) -> Bool {
        let previousQuery = query
        let isSearchEditor = focusArea == .search && editor?.hasMarkedText() == false
        let handled = NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: sender)
        if handled, isSearchEditor, editor?.hasMarkedText() == false, query != previousQuery {
            flushPendingSearch()
        }
        return handled
    }
    
    private func getTypeFilterForCurrentTag() -> [String]? {
        selectedTag?.typeFilter
    }
    
    private func getTagFilterForCurrentTag() -> Int {
        guard let tag = selectedTag else { return -1 }
        if tag.isSystem {
            return tag.isImportant ? tag.id : -1
        }
        return tag.id
    }

    // MARK: - Rule Picker Actions

    func presentRulePicker(insertionIndex: Int) {
        // Only fires while the search field is focused
        guard focusArea == .search else { return }
        rulePickerInsertionIndex = insertionIndex
        rulePickerSelectionIndex = 0
        rulePickerMode = .list
        rulePickerHintKind = nil
        isRulePickerPresented = true
    }

    func dismissRulePicker() {
        isRulePickerPresented = false
        rulePickerHintKind = nil
        rulePickerMode = .list
        pendingRuleInsertKind = nil
    }

    func activateSelectedRule() {
        let rules = SearchRuleKind.allCases
        guard rulePickerSelectionIndex >= 0, rulePickerSelectionIndex < rules.count else { return }
        activateRule(rules[rulePickerSelectionIndex])
    }

    func activateRule(_ kind: SearchRuleKind) {
        rulePickerMode = .hint
        rulePickerHintKind = kind
        pendingRuleInsertKind = kind
        isRulePickerPresented = true

        // Restore input state after a rule is chosen (search field regains focus)
        focusArea = .search
        refreshSearchFocus()
    }

    func handleSearchClearShortcut(_ event: NSEvent) -> Bool {
        guard focusArea == .search else { return false }

        let relevantModifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        guard relevantModifiers == .control else { return false }

        let isControlU = event.keyCode == KeyCode.u ||
            event.charactersIgnoringModifiers?.lowercased() == "u"
        guard isControlU else { return false }

        clearQuery()
        focusArea = .search
        refreshSearchFocus()
        return true
    }

    func handleRulePickerKey(_ event: NSEvent) -> NSEvent? {
        guard isRulePickerPresented else { return event }

        // ESC: close the popup and return to search state
        if event.keyCode == KeyCode.escape {
            if rulePickerMode == .hint {
                rulePickerDeleteIndex = rulePickerInsertionIndex
                rulePickerDeleteRequestToken &+= 1
            }
            dismissRulePicker()
            focusArea = .search
            refreshSearchFocus()
            return nil
        }

        // List mode: only respond to up/down/return and swallow all other keys, so the no-input state holds
        if rulePickerMode == .list {
            let count = SearchRuleKind.allCases.count
            switch event.keyCode {
            case KeyCode.slash:
                // The user may just want to type "/" (e.g. path search). Pressing / again closes the rule panel
                // and reinserts "/" at its original position in the search field.
                let ns = query as NSString
                let idx = min(max(rulePickerInsertionIndex, 0), ns.length)
                query = ns.replacingCharacters(in: NSRange(location: idx, length: 0), with: "/")
                onSearchChanged()
                dismissRulePicker()
                focusArea = .search
                refreshSearchFocus()
                return nil
            case KeyCode.upArrow, KeyCode.k:
                if count > 0 {
                    rulePickerSelectionIndex = (rulePickerSelectionIndex - 1 + count) % count
                }
                return nil
            case KeyCode.downArrow, KeyCode.j:
                if count > 0 {
                    rulePickerSelectionIndex = (rulePickerSelectionIndex + 1) % count
                }
                return nil
            case KeyCode.key1, KeyCode.key2, KeyCode.key3, KeyCode.key4, KeyCode.key5,
                 KeyCode.key6, KeyCode.key7, KeyCode.key8, KeyCode.key9, KeyCode.key0:
                let numberKeyToIndex: [UInt16: Int] = [
                    KeyCode.key1: 0,
                    KeyCode.key2: 1,
                    KeyCode.key3: 2,
                    KeyCode.key4: 3,
                    KeyCode.key5: 4,
                    KeyCode.key6: 5,
                    KeyCode.key7: 6,
                    KeyCode.key8: 7,
                    KeyCode.key9: 8,
                    KeyCode.key0: 9
                ]
                if let idx = numberKeyToIndex[event.keyCode], idx < count {
                    rulePickerSelectionIndex = idx
                }
                return nil
            case KeyCode.return, KeyCode.keypadEnter:
                activateSelectedRule()
                return nil
            case KeyCode.delete, KeyCode.forwardDelete:
                dismissRulePicker()
                focusArea = .search
                refreshSearchFocus()
                return nil
            default:
                return nil
            }
        }

        // Hint mode: do not intercept anything except ESC, so the user can type normally
        return event
    }
    
    // MARK: - Tag Management
    private func loadTags() {
        let mergedTags = DeckTag.systemTags + DeckUserDefaults.userTags
        tags = applySavedTagOrder(to: mergedTags)
        saveTagDisplayOrder()
    }

    /// Called externally to refresh tags (e.g. after receiving a shared group)
    func reloadTags() {
        loadTags()
    }

    private func saveUserTags() {
        DeckUserDefaults.userTags = tags.filter { !$0.isSystem }
        saveTagDisplayOrder()
    }

    private func saveTagDisplayOrder() {
        DeckUserDefaults.tagDisplayOrder = tags.map(\.id)
    }

    private func applySavedTagOrder(to mergedTags: [DeckTag]) -> [DeckTag] {
        let savedOrder = DeckUserDefaults.tagDisplayOrder
        guard !savedOrder.isEmpty else { return mergedTags }

        let fallbackIndex = Dictionary(uniqueKeysWithValues: mergedTags.enumerated().map { ($0.element.id, $0.offset) })
        let rank = Dictionary(uniqueKeysWithValues: savedOrder.enumerated().map { ($0.element, $0.offset) })

        return mergedTags.sorted { lhs, rhs in
            let lhsRank = rank[lhs.id] ?? Int.max
            let rhsRank = rank[rhs.id] ?? Int.max
            if lhsRank != rhsRank {
                return lhsRank < rhsRank
            }
            return (fallbackIndex[lhs.id] ?? 0) < (fallbackIndex[rhs.id] ?? 0)
        }
    }
    
    func selectTag(_ tag: DeckTag) {
        selectedTagId = tag.id
        onSearchChanged(debounceInput: false)
    }

    func beginTagReordering() {
        guard !isTagReordering else { return }
        isTagReordering = true
        focusArea = .tags
    }

    func moveTag(tagId: Int, to index: Int) {
        guard let sourceIndex = tags.firstIndex(where: { $0.id == tagId }),
              !tags.isEmpty else { return }

        let targetIndex = min(max(index, 0), tags.count - 1)
        guard sourceIndex != targetIndex else { return }

        let movingTag = tags.remove(at: sourceIndex)
        tags.insert(movingTag, at: targetIndex)
    }

    func finishTagReordering() {
        guard isTagReordering else { return }
        isTagReordering = false
        saveTagDisplayOrder()
    }

    func cancelTagReordering() {
        isTagReordering = false
    }
    
    func addTag(name: String, color: Color) {
        let maxUserId = DeckUserDefaults.userTags.map(\.id).max() ?? 4
        let newId = maxUserId + 1
        let tag = DeckTag(id: newId, name: name, color: color, isSystem: false)
        tags.append(tag)
        saveUserTags()
    }
    
    func updateTag(_ tag: DeckTag, name: String? = nil, color: Color? = nil) {
        guard !tag.isSystem,
              let index = tags.firstIndex(where: { $0.id == tag.id }) else { return }
        
        if let newName = name {
            tags[index].name = newName
        }
        if let newColor = color {
            tags[index].color = newColor
        }
        saveUserTags()
    }
    
    func removeTag(_ tag: DeckTag) {
        guard !tag.isSystem else { return }
        let wasSelectedTag = selectedTagId == tag.id
        
        tags.removeAll { $0.id == tag.id }
        
        if wasSelectedTag {
            selectedTagId = DeckTag.systemTags.first?.id ?? 1
            onSearchChanged()
        }
        
        saveUserTags()
        dataStore.removeTagFromItems(tag.id)
    }
    
    func startCreatingTag() {
        isCreatingTag = true
        newTagName = String(localized: "新标签")
        newTagColorIndex = (newTagColorIndex + 1) % DeckTag.colorPalette.count
        if newTagColorIndex == 0 { newTagColorIndex = 1 }
        focusArea = .newTag
    }
    
    func commitNewTag() {
        let trimmed = newTagName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            addTag(name: trimmed, color: newTagColor)
        }
        cancelNewTag()
    }
    
    func cancelNewTag() {
        isCreatingTag = false
        focusArea = .history
    }
    
    func startEditingTag(_ tag: DeckTag) {
        guard !tag.isSystem else { return }
        editingTagId = tag.id
        editingTagName = tag.name
        editingTagColorIndex = tag.colorIndex
        focusArea = .editTag
    }
    
    func commitEditingTag() {
        guard let tagId = editingTagId,
              let tag = tags.first(where: { $0.id == tagId }) else {
            cancelEditingTag()
            return
        }
        
        let trimmed = editingTagName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            updateTag(tag, name: trimmed, color: editingTagColor)
        }
        cancelEditingTag()
    }
    
    func cancelEditingTag() {
        editingTagId = nil
        editingTagName = ""
        focusArea = .history
    }
    
    func cycleEditingTagColor() {
        editingTagColorIndex = (editingTagColorIndex + 1) % DeckTag.colorPalette.count
        if editingTagColorIndex == 0 { editingTagColorIndex = 1 }
    }
    
    // MARK: - Actions
    func pasteItem(_ item: ClipboardItem, asPlainText: Bool = false) {
        let wasSearching = isSearching
        if wasSearching { isSearching = false }
        
        defer {
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 200_000_000)
                self?.isSearching = wasSearching
            }
        }
        
        ClipboardService.shared.paste(item, asPlainText: asPlainText)

        guard DeckUserDefaults.pasteDirectly else {
            MainWindowController.shared.dismissPanelAndRestoreFocus()
            consumeTemporaryItemIfNeeded(item)
            return
        }
        
        MainWindowController.shared.dismissPanelAndRestoreFocus {
            self.simulatePaste(for: item)
            self.consumeTemporaryItemIfNeeded(item)
        }
    }

    /// Paste without opening or toggling the panel (for CLI Bridge / deep links).
    func pasteItemWithoutPresenting(
        _ item: ClipboardItem,
        asPlainText: Bool = false,
        pasteboardOnly: Bool = false,
        targetApplication: NSRunningApplication? = nil,
        fallbackToPreviousApplication: Bool = true
    ) {
        let wasSearching = isSearching
        if wasSearching { isSearching = false }

        defer {
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 200_000_000)
                self?.isSearching = wasSearching
            }
        }

        ClipboardService.shared.paste(item, asPlainText: asPlainText)

        if pasteboardOnly {
            consumeTemporaryItemIfNeeded(item)
            return
        }

        simulatePaste(
            for: item,
            targetApplication: targetApplication,
            fallbackToPreviousApplication: fallbackToPreviousApplication
        )
        consumeTemporaryItemIfNeeded(item)
    }
    
    func copyItem(_ item: ClipboardItem, asPlainText: Bool = false) {
        if ClipboardService.shared.paste(item, asPlainText: asPlainText) {
            ClipboardService.shared.playLocalCopyFeedback()
        }
    }
    
    func deleteItem(_ item: ClipboardItem) {
        DeckDataStore.shared.deleteItem(item)
    }

    func consumeTemporaryItemIfNeeded(_ item: ClipboardItem) {
        guard item.isTemporary else { return }
        let uniqueId = item.uniqueId
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 100_000_000)
            _ = await DeckDataStore.shared.deleteItemByUniqueId(uniqueId)
        }
    }

    func storeAndCopy(_ item: ClipboardItem) {
        DeckDataStore.shared.insertItem(item) { savedItem in
            ClipboardService.shared.paste(savedItem)
        }
    }
    
    private func simulatePaste(
        for item: ClipboardItem,
        targetApplication: NSRunningApplication? = nil,
        fallbackToPreviousApplication: Bool = true
    ) {
        guard AXIsProcessTrusted() else {
            log.warn("Accessibility permission not granted")
            requestAccessibilityPermission()
            return
        }
        
        // Activate the explicit target app (CLI/deep link) or the previous app, then send Cmd+V.
        let previousApp = fallbackToPreviousApplication ? MainWindowController.shared.preApp : nil
        if let destinationApp = targetApplication ?? previousApp {
            let activated = destinationApp.activate(options: [.activateAllWindows])

            // Wait for app activation before sending keystroke
            let delay = activated ? 0.05 : 0.1
            let delayNs = UInt64(delay * 1_000_000_000)
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: delayNs)
                self?.postPasteShortcut(for: item, targetApplication: destinationApp)
            }
        } else {
            // No previous app, just send keystroke
            postPasteShortcut(for: item, targetApplication: nil)
        }
    }
    
    private func postPasteShortcut(for item: ClipboardItem, targetApplication: NSRunningApplication?) {
        ClipboardService.shared.simulatePaste(item: item, targetApplication: targetApplication)
    }
    
    private func requestAccessibilityPermission() {
        let alert = NSAlert()
        alert.messageText = NSLocalizedString("需要辅助功能权限", comment: "Accessibility permission required")
        alert.informativeText = NSLocalizedString("Deck 需要辅助功能权限才能自动粘贴到其它应用。请在系统偏好设置中授权。", comment: "Accessibility permission description")
        alert.alertStyle = .informational
        alert.addButton(withTitle: NSLocalizedString("打开设置", comment: "Open settings"))
        alert.addButton(withTitle: NSLocalizedString("稍后设置", comment: "Set later"))
        
        let response = alert.runModal()
        if response == .alertFirstButtonReturn {
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                NSWorkspace.shared.open(url)
            }
        }
    }
}
