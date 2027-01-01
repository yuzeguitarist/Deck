// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI

struct SearchFieldView: View {
    let monitorStorage: SearchBarMonitorStorage
    @State var vm = DeckViewModel.shared
    @State var shouldFocus = false
    @State var anchorView: NSView?
    @State var isExpanded = false
    @State var isHovering = false
    @State var rulePickerHandlerKey = "searchRulePicker-\(UUID().uuidString)"
    @Environment(\.colorScheme) var colorScheme

    /// Wide enough for the whole search, up to three cards.
    var expandedWidth: CGFloat {
        guard vm.layoutMode == .horizontal, !vm.query.isEmpty else { return baseWidth }
        // The symbol, the clear button and the space between them, and room to write on.
        let around: CGFloat = 15 + 12 + Const.space8 * 2 + Const.space12 * 2 + 24
        let needed = SearchRulePills.width(of: vm.query) + around
        // In steps, so the field does not move with every letter.
        let step: CGFloat = 32
        return min(max(baseWidth, (needed / step).rounded(.up) * step), vm.horizontalCardSize * 3)
    }

    var baseWidth: CGFloat {
        if vm.layoutMode == .vertical {
            // All of the bar, up to the button that closes the search. Both are 11 points from the panel's edges.
            return Const.verticalWindowWidth - 11 * 2 - Const.space12 - SearchCloseButton.size
        }
        // Landscape aligns with the card rhythm: 1st card + card spacing + half of the 2nd card.
        return ceil(vm.horizontalCardSize * 1.5 + Const.cardSpace)
    }
    var collapsedSize: CGFloat {
        vm.layoutMode == .horizontal ? Const.horizontalToolbarHeight : 32
    }

    var searchShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: collapsedSize / 2, style: .continuous)
    }

    var expandedSearchFill: Color {
        colorScheme == .light
            ? Color.black.opacity(0.048)
            : Color.white.opacity(0.055)
    }

    var expandedSearchBorder: Color {
        colorScheme == .light
            ? Color.black.opacity(0.16)
            : Color.white.opacity(0.22)
    }

    var expandedSearchBorderWidth: CGFloat {
        colorScheme == .light ? 0.75 : 0.65
    }

    var expandedSearchTopHighlight: Color {
        colorScheme == .light
            ? Color.white.opacity(0.70)
            : Color.white.opacity(0.09)
    }

    var expandedSearchInnerShade: Color {
        colorScheme == .light
            ? Color.black.opacity(0.065)
            : Color.black.opacity(0.30)
    }

    var collapsedSearchFill: Color {
        isHovering ? Const.adaptiveGray(0.08, darkOpacity: 0.15) : Color.clear
    }

    var expandCollapseAnimation: Animation {
        .spring(response: 0.3, dampingFraction: 0.86)
    }


    var body: some View {
        searchBarContent
            .background(SearchRulePickerAnchorView(anchorView: $anchorView))
            .onAppear { handleAppear() }
            .onDisappear { handleDisappear() }
            .onChange(of: vm.panelPresentationToken) { _, _ in handlePanelPresentation() }
            .onChange(of: vm.focusArea) { oldValue, newValue in handleFocusAreaChange(oldValue, newValue) }
            .onChange(of: vm.query) { _, _ in handleQueryChange() }
            .onChange(of: vm.isRulePickerPresented) { _, _ in handleRulePickerChange() }
            .onChange(of: vm.rulePickerMode) { _, _ in handleRulePickerModeChange() }
            .onChange(of: anchorView) { _, newValue in handleAnchorViewChange(newValue) }
    }

    var searchBarContent: some View {
        let width = isExpanded ? expandedWidth : collapsedSize
        let minimumWidth = vm.layoutMode == .horizontal ? collapsedSize : width

        return HStack(spacing: isExpanded ? Const.space8 : 0) {
            searchIcon
            searchTextField
            clearButton
        }
        .padding(.horizontal, isExpanded ? Const.space12 : 0)
        .frame(minWidth: minimumWidth, idealWidth: width, maxWidth: width)
        .animation(.spring(response: 0.26, dampingFraction: 0.9), value: expandedWidth)
        .frame(height: collapsedSize)
        .background { searchBackground }
        .contentShape(Rectangle())
        .onHover { hovering in
            isHovering = isExpanded ? false : hovering
        }
        .onTapGesture { handleTap() }
    }

    // MARK: - Sub-views

    var searchIcon: some View {
        Image(systemName: "magnifyingglass")
            .foregroundStyle(isExpanded ? Color.secondary : Color.primary.opacity(0.7))
            .font(.system(size: 15, weight: .medium))
            .scaleEffect(isExpanded ? 0.94 : 1.0)
    }

    var searchTextField: some View {
        SearchTextField(
            text: $vm.query,
            shouldFocus: $shouldFocus,
            hasLeft: vm.focusArea == .history,
            focusRefreshToken: vm.focusRefreshToken,
            selectAllToken: vm.searchSelectAllToken,
            pendingRuleInsertKind: $vm.pendingRuleInsertKind,
            ruleInsertionIndex: vm.rulePickerInsertionIndex,
            deleteRuleRequestToken: vm.rulePickerDeleteRequestToken,
            deleteRuleIndex: vm.rulePickerDeleteIndex,
            isRuleHintVisible: vm.isRuleHintVisible,
            placeholder: String(localized: "搜索剪贴板..."),
            onTextChange: {
                vm.onSearchChanged()
            },
            onFocusChange: { focused in
                if focused {
                    vm.focusArea = .search
                }
            },
            onRequestRulePicker: { insertionIndex in
                vm.presentRulePicker(insertionIndex: insertionIndex)
            },
            onRuleHintCommit: {
                if vm.isRuleHintVisible {
                    vm.dismissRulePicker()
                }
            }
        )
        .font(.system(size: 14))
        .frame(maxWidth: isExpanded ? .infinity : 0)
        .opacity(isExpanded ? 1 : 0)
        .clipped()
    }

    @ViewBuilder
    var clearButton: some View {
        if isExpanded && !vm.query.isEmpty {
            Button {
                vm.clearQuery()
                shouldFocus = true
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.secondary)
                    .font(.system(size: 12))
            }
            .buttonStyle(.plain)
        }
    }

    @ViewBuilder
    var searchBackground: some View {
        if #available(macOS 26.0, *) {
            ZStack {
                Capsule().fill(collapsedSearchFill)
                    .opacity(isExpanded ? 0 : 1)
                Color.clear.glassEffect(isExpanded ? .regular.interactive() : .identity, in: .capsule)
            }
            .animation(.easeOut(duration: 0.14), value: isHovering)
        } else if isExpanded {
            searchShape
                .fill(expandedSearchFill)
                .overlay { expandedSearchChrome }
                .clipShape(searchShape)
        } else if vm.layoutMode == .horizontal {
            searchShape.fill(collapsedSearchFill)
        } else {
            Circle()
                .fill(collapsedSearchFill)
                .frame(width: collapsedSize - 2, height: collapsedSize - 2)
        }
    }

    @ViewBuilder
    var expandedSearchChrome: some View {
        if isExpanded {
            searchShape
                .strokeBorder(expandedSearchBorder, lineWidth: expandedSearchBorderWidth)

            searchShape
                .stroke(expandedSearchTopHighlight, lineWidth: 0.8)
                .blur(radius: 0.45)
                .offset(y: -0.7)
                .mask(searchTopInsetMask)

            searchShape
                .stroke(expandedSearchInnerShade, lineWidth: 1.0)
                .blur(radius: 0.9)
                .offset(y: 0.8)
                .mask(searchBottomInsetMask)
        }
    }

    var searchTopInsetMask: some View {
        VStack(spacing: 0) {
            LinearGradient(
                stops: [
                    .init(color: Color.black, location: 0),
                    .init(color: Color.black.opacity(0.45), location: 0.48),
                    .init(color: Color.clear, location: 1)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: collapsedSize * 0.62)
            Spacer(minLength: 0)
        }
    }

    var searchBottomInsetMask: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            LinearGradient(
                stops: [
                    .init(color: Color.clear, location: 0),
                    .init(color: Color.black.opacity(0.42), location: 0.48),
                    .init(color: Color.black, location: 1)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: collapsedSize * 0.68)
        }
    }


    func expand() {
        withAnimation(expandCollapseAnimation) {
            isExpanded = true
        }
        vm.focusArea = .search
        vm.refreshSearchFocus()
        shouldFocus = true
    }

    func handleTap() {
        if !isExpanded {
            expand()
        } else {
            vm.focusArea = .search
            vm.refreshSearchFocus()
            shouldFocus = true
        }
    }

    // MARK: - Lifecycle & State Handlers

    func handleAppear() {
        syncPresentationState(animated: false)

        EventDispatcher.shared.registerHandler(matching: .keyDown, key: rulePickerHandlerKey, priority: 200) { event in
            if vm.handleSearchClearShortcut(event) {
                return nil
            }
            return vm.handleRulePickerKey(event)
        }

        // Click-outside monitor: keep search only when clicking inside search or tag area
        monitorStorage.clickOutsideMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [monitorStorage] event in
            Self.leaveSearch(unlessAt: event.locationInWindow, monitorStorage)
            return event
        }
        monitorStorage.tapMonitor = MainWindowController.shared.window?.contentView.map { content in
            TouchMonitor.taps(on: content) { [weak monitorStorage] place in
                if let monitorStorage { Self.leaveSearch(unlessAt: place, monitorStorage) }
            }
        }
    }

    private static func leaveSearch(unlessAt place: NSPoint, _ monitorStorage: SearchBarMonitorStorage) {
        let vm = DeckViewModel.shared
        guard vm.focusArea == .search, !vm.isRulePickerPresented, !PanelMenu.shared.isOpen else { return }
        guard let anchor = monitorStorage.searchAnchor, anchor.window != nil else { return }
        let searchSafeZone = anchor.convert(anchor.bounds, to: nil).insetBy(dx: -4, dy: -4)
        let isInSearchSafeZone = searchSafeZone.contains(place)
        let isInTagSafeZone: Bool
        if let tagAnchor = monitorStorage.tagAnchor, tagAnchor.window != nil {
            isInTagSafeZone = monitorStorage.tagLocalRects.contains { localRect in
                tagAnchor.convert(localRect, to: nil).contains(place)
            }
        } else {
            isInTagSafeZone = false
        }

        if !isInSearchSafeZone && !isInTagSafeZone {
            vm.focusArea = .history
        }
    }

    func handleDisappear() {
        EventDispatcher.shared.unregisterHandler(rulePickerHandlerKey)
        SearchRulePickerPanelController.hideIfInitialized()
        if let monitor = monitorStorage.clickOutsideMonitor {
            NSEvent.removeMonitor(monitor)
            monitorStorage.clickOutsideMonitor = nil
        }
        monitorStorage.tapMonitor = nil
    }

    func handleFocusAreaChange(_ oldValue: FocusArea, _ newValue: FocusArea) {
        if newValue == .search {
            if !isExpanded {
                withAnimation(expandCollapseAnimation) {
                    isExpanded = true
                }
            }
            shouldFocus = !vm.isSearchFocusSuppressed
                && !(vm.isRulePickerPresented && vm.rulePickerMode == .list)
        } else {
            shouldFocus = false
            // Collapse when leaving search with empty query
            if vm.query.isEmpty && isExpanded {
                withAnimation(expandCollapseAnimation) {
                    isExpanded = false
                }
            }
        }
        if newValue == .search,
           DeckUserDefaults.vimNavigationEnabled,
           DeckUserDefaults.vimStartInInsertMode {
            vm.isVimInsertModeActive = true
        }
        // Handle pending search character from keyboard input in history view
        if oldValue != .search && newValue == .search,
           let pending = vm.pendingSearchCharacter {
            Task { @MainActor in
                await Task.yield()
                vm.query += pending
                vm.pendingSearchCharacter = nil
            }
        }
    }

    func handlePanelPresentation() {
        shouldFocus = false
        isHovering = false
        syncPresentationState(animated: false)
    }

    func handleQueryChange() {
        syncPresentationState(animated: true)
    }

    func handleRulePickerChange() {
        if vm.focusArea == .search {
            shouldFocus = !vm.isSearchFocusSuppressed
                && !(vm.isRulePickerPresented && vm.rulePickerMode == .list)
        }
        if vm.isRulePickerPresented {
            if let anchorView {
                SearchRulePickerPanelController.shared.show(relativeTo: anchorView, width: baseWidth)
            }
        } else {
            SearchRulePickerPanelController.hideIfInitialized()
        }
    }

    func handleRulePickerModeChange() {
        if vm.focusArea == .search {
            shouldFocus = !vm.isSearchFocusSuppressed
                && !(vm.isRulePickerPresented && vm.rulePickerMode == .list)
        }
        if vm.isRulePickerPresented, let anchorView {
            SearchRulePickerPanelController.shared.update(relativeTo: anchorView, width: baseWidth)
        }
    }

    func handleAnchorViewChange(_ newValue: NSView?) {
        monitorStorage.searchAnchor = newValue
        if vm.isRulePickerPresented, let newValue {
            SearchRulePickerPanelController.shared.show(relativeTo: newValue, width: baseWidth)
        }
    }

    func syncPresentationState(animated: Bool) {
        let wantsFocus = vm.focusArea == .search
            && !vm.isSearchFocusSuppressed
            && !(vm.isRulePickerPresented && vm.rulePickerMode == .list)
        let wantsExpanded = wantsFocus || !vm.query.isEmpty || vm.isRulePickerPresented

        shouldFocus = wantsFocus
        guard isExpanded != wantsExpanded else { return }

        if animated {
            withAnimation(expandCollapseAnimation) {
                isExpanded = wantsExpanded
            }
        } else {
            isExpanded = wantsExpanded
        }
    }
}
