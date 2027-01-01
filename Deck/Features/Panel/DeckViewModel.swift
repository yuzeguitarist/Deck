// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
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
    /// One line per item in the vertical panel.
    var usesCompactRows: Bool = DeckUserDefaults.usesCompactRows
    var horizontalPanelHeight: CGFloat = CGFloat(DeckUserDefaults.horizontalPanelHeight)
    
    var query: String = ""
    var isSearching: Bool = false
    var pendingSearchCharacter: String?  // Character to append when switching to search mode
    var isVimInsertModeActive: Bool = false
    
    var focusArea: FocusArea = .history
    /// Whether the keyboard belongs to the cards. While a text is being written the insertion point shows where
    /// the keyboard is, and no card may look selected as well.
    var areCardsFocused: Bool {
        switch focusArea {
        case .history, .tags: true
        case .search, .newTag, .editTag: false
        }
    }
    var isShowingDeleteConfirm: Bool = false
    /// The items of a selection of two or more, in the order they were selected.
    var markedItemIDs: [Int64] = [] {
        didSet { updateListPosition() }
    }
    /// Currently focused single history item ID synced from `HistoryListView` (zero observation churn).
    @ObservationIgnored var focusedHistoryItemID: Int64?
    /// The panel stays open while other apps are used. Set by `MainWindowController.setPinned`.
    var isPanelPinned: Bool = false {
        didSet { updateListPosition() }
    }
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
        let above = Const.horizontalToolbarInset + Const.horizontalToolbarHeight + Const.horizontalToolbarListSpacing + Const.space4
        return max(horizontalPanelHeight - above - roomBelowCards, Const.cardSize).rounded()
    }

    /// From the cards to the lower edge of the panel: the bar, or without one as much as makes the corners of
    /// cards and panel share their centers.
    var roomBelowCards: CGFloat {
        let bar = Const.space4 + Const.horizontalQueueBarHeight, bare = Const.horizontalCardInset
        return bare + (bar - bare) * barBelowCards.share
    }

    /// The bar for the queue, the selection or the wave.
    let barBelowCards = PanelBarSpace()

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

    var searchKeyword: String { lastSearchRequest?.keyword ?? "" }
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
        let parsed = SearchRuleParser.parseUserQuery(query)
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

    /// Searches for the items of an app. The keyboard goes to the search field, where Esc ends the search.
    func showItems(fromApp name: String) {
        dismissRulePicker()
        query = "\(SearchRuleToken.marker)app:" + (name.contains(" ") ? "\"\(name)\" " : "\(name) ")
        onSearchChanged(debounceInput: false)
        focusArea = .search
        refreshSearchFocus()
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
    
    @discardableResult
    func addTag(name: String, color: Color) -> DeckTag {
        let newId = TagIdentities.nextLocal(after: tags.map(\.id).max())
        let tag = DeckTag(id: newId, name: name, color: color, isSystem: false)
        tags.append(tag)
        saveUserTags()
        return tag
    }

    func tagForReceivedItem(_ received: LANSharedTag) -> DeckTag {
        if received.role == .important { return .important }
        let color = DeckTag.colorIndex(from: received.colorHex)
        let personal = tags.filter { !$0.isSystem && $0.name == received.name }
        if let existing = personal.first(where: { $0.colorIndex == color }) { return existing }
        // Only a v3 tag without an explicit role needs to be identified by its display fields.
        if received.role == nil, let system = tags.first(where: {
            $0.isSystem && $0.isAssignable && $0.name == received.name && $0.colorIndex == color
        }) {
            return system
        }
        return personal.first ?? addTag(name: received.name, color: DeckTag.colorPalette[color])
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
        
        guard ClipboardService.shared.paste(item, asPlainText: asPlainText) else { return }
        let expectedChangeCount = ClipboardService.shared.pasteboard.changeCount

        guard DeckUserDefaults.pasteDirectly else {
            MainWindowController.shared.returnToPreviousApp()
            return
        }
        
        MainWindowController.shared.returnToPreviousApp {
            self.simulatePaste(for: item, expectedPasteboardChangeCount: expectedChangeCount)
        }
    }

    /// "Paste", or where the paste goes while the panel stays open over other apps.
    var pasteTitle: String {
        guard isPanelPinned, let app = MainWindowController.shared.preApp?.localizedName else {
            return String(localized: "粘贴")
        }
        return String(format: NSLocalizedString("粘贴到“%@”", comment: "Context menu: paste into the app that is in front, while the panel stays open"), app)
    }

    private func updateListPosition() {
        dataStore.keepsListPosition = isPanelPinned || !markedItemIDs.isEmpty
    }

    /// The selected items if `item` is one of them, otherwise only `item`.
    func selection(around item: ClipboardItem) -> [ClipboardItem] {
        guard let id = item.id, markedItemIDs.contains(id) else { return [item] }
        return markedItems
    }

    var markedItems: [ClipboardItem] {
        guard !markedItemIDs.isEmpty else { return [] }
        let loaded = Dictionary(dataStore.items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return markedItemIDs.compactMap { loaded[$0] }
    }

    var focusedHistoryItem: ClipboardItem? {
        guard let id = focusedHistoryItemID else { return nil }
        return dataStore.items.first { $0.id == id }
    }

    func clearMarks() {
        if !markedItemIDs.isEmpty {
            markedItemIDs = []
        }
    }

    func pasteSelection(around item: ClipboardItem, asPlainText: Bool = false) {
        let items = selection(around: item)
        guard items.count > 1 else { return pasteItem(item, asPlainText: asPlainText) }

        let service = ClipboardService.shared
        let groups = service.groupsForPaste(items, asPlainText: asPlainText)
        let permission = DeckUserDefaults.pasteDirectly ? PastePermission.current : nil
        guard permission == .granted, groups.count > 1 else {
            // With limited access we cannot send separate pastes, and a combined write would drop private formats.
            if permission == .limited, items.contains(where: \.isUnsupported) {
                Diagnostics.begin(.pasteTarget)?.finish(.permissionDenied)
                NSSound.beep()
                return
            }
            guard service.write(items, asPlainText: asPlainText) else { return }
            let expectedChangeCount = service.pasteboard.changeCount
            markedItemIDs = []
            MainWindowController.shared.returnToPreviousApp {
                if DeckUserDefaults.pasteDirectly {
                    self.simulatePaste(for: nil, expectedPasteboardChangeCount: expectedChangeCount)
                }
            }
            return
        }

        // An app takes either the text or the files of one paste, so each kind is pasted by itself, in order.
        markedItemIDs = []
        MainWindowController.shared.returnToPreviousApp {
            let app = MainWindowController.shared.preApp
            Task { @MainActor in
                for group in groups where service.write(group, asPlainText: asPlainText) {
                    let expectedChangeCount = service.pasteboard.changeCount
                    await self.deliverPaste(
                        for: group.count == 1 ? group[0] : nil,
                        to: app,
                        target: Diagnostics.begin(.pasteTarget),
                        expectedPasteboardChangeCount: expectedChangeCount
                    )
                    try? await Task.sleep(for: .milliseconds(350))
                }
            }
        }
    }

    func copySelection(around item: ClipboardItem) {
        let items = selection(around: item)
        guard items.count > 1 else { return copyItem(item) }
        if ClipboardService.shared.write(items) {
            ClipboardService.shared.playLocalCopyFeedback()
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

        guard ClipboardService.shared.paste(item, asPlainText: asPlainText) else { return }
        let expectedChangeCount = ClipboardService.shared.pasteboard.changeCount

        if pasteboardOnly { return }

        simulatePaste(
            for: item,
            targetApplication: targetApplication,
            fallbackToPreviousApplication: fallbackToPreviousApplication,
            expectedPasteboardChangeCount: expectedChangeCount
        )
    }
    
    func copyItem(_ item: ClipboardItem, asPlainText: Bool = false) {
        if ClipboardService.shared.paste(item, asPlainText: asPlainText) {
            ClipboardService.shared.playLocalCopyFeedback()
        }
    }
    
    func storeAndCopy(_ item: ClipboardItem) {
        DeckDataStore.shared.insertItem(item) { savedItem in
            ClipboardService.shared.paste(savedItem)
        }
    }
    
    private func simulatePaste(
        for item: ClipboardItem?,
        targetApplication: NSRunningApplication? = nil,
        fallbackToPreviousApplication: Bool = true,
        expectedPasteboardChangeCount: Int? = nil
    ) {
        let target = Diagnostics.begin(.pasteTarget)
        let permission = PastePermission.current
        // The item is already on the clipboard. Respect a limited grant without prompting on every paste.
        guard permission == .granted else {
            target?.finish(.permissionDenied)
            if permission == .missing {
                log.warn("Accessibility permission not granted")
                AccessibilityPermission.ask()
            }
            return
        }
        
        // Activate the explicit target app (CLI/deep link) or the previous app, then send Cmd+V.
        let previousApp = fallbackToPreviousApplication ? MainWindowController.shared.preApp : nil
        let destinationApp = targetApplication ?? previousApp
        Task { @MainActor [weak self] in
            await self?.deliverPaste(
                for: item,
                to: destinationApp,
                target: target,
                expectedPasteboardChangeCount: expectedPasteboardChangeCount
            )
        }
    }
    
    private func deliverPaste(
        for item: ClipboardItem?,
        to app: NSRunningApplication?,
        target: Diagnostics.Measurement?,
        expectedPasteboardChangeCount: Int? = nil
    ) async {
        if let app {
            guard !app.isTerminated else {
                target?.finish(.targetChanged)
                NSSound.beep()
                return
            }
            let activated = MainWindowController.shared.activateTargetApplication(app, forPasteDelivery: true)
            // Wait for app activation before sending keystroke
            try? await Task.sleep(for: .milliseconds(activated ? 50 : 100))
            // Enforce target app activation for both pinned and non-pinned panel pastes so Cmd+V
            // never lands in an unintended foreground window (CL-02).
            for _ in 0..<40 where !app.isActive && !app.isTerminated {
                try? await Task.sleep(for: .milliseconds(20))
            }
            guard !app.isTerminated,
                  app.isActive,
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier else {
                target?.finish(.targetChanged)
                NSSound.beep()
                return
            }
        }
        await ClipboardService.shared.waitForConflictingModifiersToClear(for: item, targetApplication: app)
        if let expectedPasteboardChangeCount,
           ClipboardService.shared.pasteboard.changeCount != expectedPasteboardChangeCount {
            target?.finish(.clipboardChanged)
            return
        }
        target?.finish()
        postPasteShortcut(for: item, targetApplication: app)
    }

    private func postPasteShortcut(for item: ClipboardItem?, targetApplication: NSRunningApplication?) {
        ClipboardService.shared.simulatePaste(item: item, targetApplication: targetApplication)
    }
}
