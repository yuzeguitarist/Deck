// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI

struct TagChipsView: View {
    let monitorStorage: SearchBarMonitorStorage
    /// Whether the edge of the panel cuts the tags off, and not a control beside them, before which they fade.
    let endsAtPanelEdge: Bool
    @State var vm = DeckViewModel.shared
    @Environment(\.accessibilityReduceMotion) var reduceMotion

    /// How far from the ends of the bar a selected tag comes to rest: clear of the fade and of the panel's corner.
    private static let scrollRest: CGFloat = Const.space12
    static let selectionAnimation = Animation.spring(response: 0.32, dampingFraction: 0.8)
    static let dragLiftAnimation = Animation.interactiveSpring(
        response: 0.24,
        dampingFraction: 0.82,
        blendDuration: 0.12
    )
    static let tagSwapAnimation = Animation.interactiveSpring(
        response: 0.26,
        dampingFraction: 0.84,
        blendDuration: 0.16
    )
    static let tagMutationAnimation = Animation.interactiveSpring(
        response: 0.32,
        dampingFraction: 0.76,
        blendDuration: 0.14
    )
    /// The field of a new tag grows out of the add button, and shrinks back into it.
    static let tagCreationAnimation = Animation.spring(response: 0.36, dampingFraction: 0.82)
    static let tagChipMutationTransition = AnyTransition.opacity
    static let draggedTagScale: CGFloat = 1.055

    // MARK: - Tag Drag Reorder State
    @State var draggingTagId: Int? = nil
    @State var dragTranslation: CGFloat = 0
    @State var tagFrames: [Int: CGRect] = [:]
    @State var isCommandHeld: Bool = false
    @State var commandMonitor: Any? = nil
    @State var scrollAnchorView: NSView?
    @State var isAddButtonHovering: Bool = false
    @State var viewportWidth: CGFloat = 0
    @State var scrollContentFrame: CGRect = .zero
    @State var heldGlass: HeldGlass?
    /// The tag that a dragged card is over.
    @State var dropTargetID: Int?

    var scrollEdges: TagScrollEdges {
        guard viewportWidth > 0 else { return .clear }

        func strength(forOverflow overflow: CGFloat) -> CGFloat {
            // Before clipping to the tag content, let the scroll padding on both sides ease into the feathering.
            let progress = min(1, max(0, overflow / Const.space4))
            return progress * progress * (3 - 2 * progress)
        }

        return TagScrollEdges(
            left: strength(forOverflow: -scrollContentFrame.minX),
            right: endsAtPanelEdge ? 0 : strength(forOverflow: scrollContentFrame.maxX - viewportWidth)
        )
    }

    var body: some View {
        tagScrollView
        .onChange(of: scrollAnchorView) { _, newValue in
            monitorStorage.tagAnchor = newValue
        }
        .onPreferenceChange(TagFramePreferenceKey.self) { frames in
            // Update only when not dragging, so the manually compensated frame is not overwritten
            if draggingTagId == nil {
                tagFrames = frames
            } else {
                // While dragging, update only the frames of non-dragged tags
                for (id, frame) in frames where id != draggingTagId {
                    tagFrames[id] = frame
                }
            }
            updateTagLocalRects()
        }
        .onChange(of: isCommandHeld) { _, newValue in
            // Cancel the drag when the Command key is released
            if !newValue && draggingTagId != nil {
                handleDragCancelled()
            }
        }
        .onAppear {
            commandMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { event in
                isCommandHeld = event.modifierFlags.contains(.command)
                return event
            }
        }
        .onDisappear {
            if let monitor = commandMonitor {
                NSEvent.removeMonitor(monitor)
                commandMonitor = nil
            }
            monitorStorage.tagAnchor = nil
            monitorStorage.tagLocalRects = []
        }
    }

    // MARK: - Subviews

    var tagScrollView: some View {
        ScrollViewReader { proxy in
            tagViewport
                .onChange(of: vm.selectedTagId) { _, selectedTagID in
                    guard draggingTagId == nil,
                          viewportWidth > 0,
                          let frame = tagFrames[selectedTagID], frame.width < viewportWidth else { return }
                    let places = Self.scrollRest...max(Self.scrollRest, viewportWidth - Self.scrollRest - frame.width)
                    guard !places.contains(frame.minX) else { return }
                    let place = min(max(frame.minX, places.lowerBound), places.upperBound)
                    withAnimation(reduceMotion ? nil : Self.selectionAnimation) {
                        // The anchor is the same share of the tag and of the bar.
                        proxy.scrollTo(selectedTagID, anchor: UnitPoint(x: place / (viewportWidth - frame.width), y: 0.5))
                    }
                }
        }
    }

    var tagViewport: some View {
        let tags = vm.tags
        let tagIDs = tags.map(\.id)
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Const.space8) {
                ForEach(tags) { tag in
                    tagChip(for: tag, tagIDs: tagIDs)
                }

                // Add/new-tag control lives inside tag area, directly after the last tag.
                tagCreationStrip
            }
            .padding(.horizontal, Const.space4)
            .frame(minHeight: TagChipMetrics.controlSize, alignment: .center)
            .onGeometryChange(for: CGRect.self) { geometry in
                geometry.frame(in: .named("tagScrollArea"))
            } action: { frame in
                scrollContentFrame = frame
            }
            .background {
                TagDropArea(
                    tags: tags, frames: tagFrames.mapValues { $0.offsetBy(dx: -scrollContentFrame.minX, dy: -scrollContentFrame.minY) },
                    target: $dropTargetID
                )
            }
            .background { TagFingerArea(isEnabled: vm.editingTagId == nil && !vm.isCreatingTag && !isCommandHeld, onFinger: followFinger) }
            .backgroundPreferenceValue(TagSelectionBoundsKey.self) { anchor in
                GeometryReader { geometry in
                    if let anchor {
                        SlidingSelection(
                            frame: heldGlass?.frame ?? geometry[anchor], isStill: reduceMotion || draggingTagId != nil, isHeld: heldGlass != nil
                        )
                            .opacity(isOverlappingWithDragged(tagId: vm.selectedTagId) ? 0.35 : 1.0)
                    }
                }
            }
            .animation(
                draggingTagId == nil ? Self.tagMutationAnimation : nil,
                value: TagMutationAnimationKey(tagIDs: tagIDs.sorted())
            )
            .animation(reduceMotion ? nil : Self.tagCreationAnimation, value: vm.isCreatingTag)
            .animation(reduceMotion ? nil : Self.tagCreationAnimation, value: vm.editingTagId)
        }
        .coordinateSpace(name: "tagScrollArea")
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
            viewportWidth = width
        }
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        .scrollDisabled(draggingTagId != nil)
        // The glass under a finger is higher than the row.
        .scrollClipDisabled(heldGlass != nil)
        .scrollContentBackground(.hidden)
        .modifier(TagScrollEdgeFeather(edges: scrollEdges))
        .background(SearchAreaAnchorView(anchorView: $scrollAnchorView))
    }

    @ViewBuilder
    func tagChip(for tag: DeckTag, tagIDs: [Int]) -> some View {
        if vm.editingTagId == tag.id {
            EditingTagChipView(tag: tag)
                .background(tagFrameReader(for: tag.id))
                .transition(Self.tagChipMutationTransition)
        } else {
            let isSelected = (heldGlass?.tagID ?? vm.selectedTagId) == tag.id
            TagChipView(tag: tag, isSelected: isSelected, isDragging: draggingTagId == tag.id, isDropTarget: dropTargetID == tag.id, scrollEdges: scrollEdges)
                .anchorPreference(key: TagSelectionBoundsKey.self, value: .bounds) { bounds in
                    isSelected && draggingTagId != tag.id ? bounds : nil
                }
                .background(tagFrameReader(for: tag.id))
                .offset(x: draggingTagId == tag.id ? dragTranslation : 0)
                .zIndex(draggingTagId == tag.id ? 100 : 0)
                .scaleEffect(draggingTagId == tag.id ? Self.draggedTagScale : 1.0)
                .shadow(
                    color: draggingTagId == tag.id ? .black.opacity(0.25) : .clear,
                    radius: draggingTagId == tag.id ? 12 : 0,
                    x: 0,
                    y: draggingTagId == tag.id ? 5 : 0
                )
                .opacity(isOverlappingWithDragged(tagId: tag.id) ? 0.35 : 1.0)
                .animation(Self.dragLiftAnimation, value: draggingTagId == tag.id)
                .animation(
                    draggingTagId == tag.id ? nil : Self.tagSwapAnimation,
                    value: tagIDs
                )
                .highPriorityGesture(
                    reorderGesture
                        .onChanged { value in
                            handleDragChanged(tag: tag, value: value)
                        }
                        .onEnded { _ in
                            handleDragEnded()
                        }
                )
                .transition(Self.tagChipMutationTransition)
        }
    }

    @ViewBuilder
    func tagFrameReader(for tagId: Int) -> some View {
        GeometryReader { geo in
            Color.clear.preference(
                key: TagFramePreferenceKey.self,
                value: [tagId: geo.frame(in: .named("tagScrollArea"))]
            )
        }
    }

    func updateTagLocalRects() {
        // Treat only each tag chip's actual footprint as the safe area, excluding reserved blank space
        monitorStorage.tagLocalRects = tagFrames.values.map { frame in
            frame.insetBy(dx: -4, dy: -4)
        }
    }

    var controlButtonHoverFill: Color {
        Const.adaptiveGray(0.08, darkOpacity: 0.15)
    }

    /// The add button, and the field that it turns into: one capsule that changes its width.
    var tagCreationStrip: some View {
        ZStack(alignment: .leading) {
            if vm.isCreatingTag {
                NewTagChipView()
                    .transition(.opacity)
            } else {
                Button {
                    vm.startCreatingTag()
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: TagChipMetrics.controlSize, height: TagChipMetrics.controlSize)
                        .background(Circle().fill(controlButtonHoverFill).opacity(isAddButtonHovering ? 1 : 0))
                        .contentShape(Circle())
                }
                .buttonStyle(TagPressStyle())
                .accessibilityLabel(String(localized: "新标签"))
                .onHover { isAddButtonHovering = $0 }
                .animation(.easeOut(duration: 0.14), value: isAddButtonHovering)
                .onDisappear { isAddButtonHovering = false }
                .transition(.opacity)
            }
        }
        .frame(height: TagChipMetrics.controlSize)
        // The name comes into sight as the capsule reaches it.
        .clipShape(Capsule())
        .background { TagEditingCapsule(isShown: vm.isCreatingTag) }
        .id("tagCreation")
    }

    // MARK: - Glass under a finger

    /// The glass that a finger holds, and the tag that it is on.
    struct HeldGlass: Equatable {
        let frame: CGRect
        let tagID: Int
    }

    /// The glass has its middle under the finger and never leaves what is in sight of the row. On the way from one tag to the
    /// next it changes from the width of the one to that of the other.
    private func glass(at place: CGFloat, visible: ClosedRange<CGFloat>) -> HeldGlass? {
        let placed = vm.tags.compactMap { tag in tagFrames[tag.id].map { (id: tag.id, frame: $0.offsetBy(dx: -scrollContentFrame.minX, dy: -scrollContentFrame.minY)) } }
        guard let first = placed.first?.frame, let last = placed.last?.frame else { return nil }
        func width(at middle: CGFloat) -> CGFloat {
            let next = placed.first { $0.frame.midX >= middle }?.frame ?? last
            let previous = placed.last { $0.frame.midX <= middle }?.frame ?? first
            let way = next.midX > previous.midX ? (middle - previous.midX) / (next.midX - previous.midX) : 0
            return previous.width + (next.width - previous.width) * way
        }
        let growth = TagChipMetrics.heldGrowth
        let wanted = min(max(place, first.midX), last.midX)
        let half = width(at: wanted) / 2 + growth.width
        let middle = min(max(wanted, visible.lowerBound + half), max(visible.upperBound - half, visible.lowerBound + half))
        guard let tag = placed.min(by: { abs($0.frame.midX - middle) < abs($1.frame.midX - middle) }) else { return nil }
        return HeldGlass(
            frame: CGRect(x: middle - half, y: first.minY - growth.height, width: half * 2, height: first.height + growth.height * 2), tagID: tag.id
        )
    }

    private func followFinger(_ phase: TagFingerArea.Phase) {
        switch phase {
        case .held(let place, let visible):
            heldGlass = glass(at: place, visible: visible)
        case .left:
            if let tag = vm.tags.first(where: { $0.id == heldGlass?.tagID }) { vm.selectTag(tag) }
            heldGlass = nil
        case .lost:
            heldGlass = nil
        }
    }

    // MARK: - Drag Handling

    /// Without ⌘ a finger scrolls the tags.
    private var reorderGesture: DragGesture {
        isCommandHeld ? DragGesture(minimumDistance: 4) : .pointer(minimumDistance: 4)
    }

    func handleDragChanged(tag: DeckTag, value: DragGesture.Value) {
        guard isCommandHeld else {
            if draggingTagId != nil {
                handleDragCancelled()
            }
            return
        }

        if draggingTagId == nil {
            withAnimation(Self.dragLiftAnimation) {
                draggingTagId = tag.id
            }
            vm.beginTagReordering()
        }

        guard draggingTagId == tag.id else { return }

        // Follows only the horizontal axis, no acceleration; uses the mouse offset directly
        let raw = value.translation.width
        dragTranslation = clampedTranslation(raw)

        performSwapsIfNeeded(draggedId: tag.id)
    }

    func handleDragEnded() {
        guard draggingTagId != nil else { return }
        withAnimation(Self.dragLiftAnimation) {
            dragTranslation = 0
            draggingTagId = nil
        }
        vm.finishTagReordering()
    }

    func handleDragCancelled() {
        guard draggingTagId != nil else { return }
        withAnimation(Self.tagSwapAnimation) {
            dragTranslation = 0
            draggingTagId = nil
        }
        vm.cancelTagReordering()
        withAnimation(Self.tagSwapAnimation) {
            vm.reloadTags()
        }
    }

    // MARK: - Swap Detection

    /// Loops over adjacent swaps, handling fast drags that cross several tags
    func performSwapsIfNeeded(draggedId: Int) {
        var didSwap = true
        while didSwap {
            didSwap = false

            guard let draggedIndex = vm.tags.firstIndex(where: { $0.id == draggedId }),
                  let draggedFrame = tagFrames[draggedId] else { return }

            let visualCenter = draggedFrame.midX + dragTranslation
            let allTagFrames = vm.tags.compactMap { tagFrames[$0.id] }
            let leftBound = allTagFrames.map(\.minX).min() ?? draggedFrame.minX
            let rightBound = allTagFrames.map(\.maxX).max() ?? draggedFrame.maxX
            let minOffset = leftBound - draggedFrame.minX
            let maxOffset = rightBound - draggedFrame.maxX
            let boundaryTolerance: CGFloat = 0.5
            let hitLeftBoundary = dragTranslation <= minOffset + boundaryTolerance
            let hitRightBoundary = dragTranslation >= maxOffset - boundaryTolerance

            if draggedIndex > 0 {
                let leftTag = vm.tags[draggedIndex - 1]
                let isFirstNeighbor = draggedIndex - 1 == 0
                if let leftFrame = tagFrames[leftTag.id],
                   visualCenter < leftFrame.midX || (isFirstNeighbor && hitLeftBoundary) {
                    let compensation = leftFrame.width + Const.space8
                    dragTranslation += compensation

                    // Update the frame cache manually to avoid inconsistent data between frames
                    let newDraggedFrame = CGRect(
                        x: leftFrame.minX, y: draggedFrame.minY,
                        width: draggedFrame.width, height: draggedFrame.height
                    )
                    let newLeftFrame = CGRect(
                        x: leftFrame.minX + draggedFrame.width + Const.space8,
                        y: leftFrame.minY,
                        width: leftFrame.width, height: leftFrame.height
                    )
                    tagFrames[draggedId] = newDraggedFrame
                    tagFrames[leftTag.id] = newLeftFrame

                    vm.moveTag(tagId: draggedId, to: draggedIndex - 1)
                    didSwap = true
                    continue
                }
            }

            if draggedIndex < vm.tags.count - 1 {
                let rightTag = vm.tags[draggedIndex + 1]
                let isLastNeighbor = draggedIndex + 1 == vm.tags.count - 1
                if let rightFrame = tagFrames[rightTag.id],
                   visualCenter > rightFrame.midX || (isLastNeighbor && hitRightBoundary) {
                    let compensation = rightFrame.width + Const.space8
                    dragTranslation -= compensation

                    let newRightFrame = CGRect(
                        x: draggedFrame.minX, y: rightFrame.minY,
                        width: rightFrame.width, height: rightFrame.height
                    )
                    let newDraggedFrame = CGRect(
                        x: draggedFrame.minX + rightFrame.width + Const.space8,
                        y: draggedFrame.minY,
                        width: draggedFrame.width, height: draggedFrame.height
                    )
                    tagFrames[rightTag.id] = newRightFrame
                    tagFrames[draggedId] = newDraggedFrame

                    vm.moveTag(tagId: draggedId, to: draggedIndex + 1)
                    didSwap = true
                    continue
                }
            }
        }

        // Re-apply the bounds clamp after swapping
        dragTranslation = clampedTranslation(dragTranslation)
    }

    func isOverlappingWithDragged(tagId: Int) -> Bool {
        guard let dragId = draggingTagId,
              dragId != tagId,
              let dragFrame = tagFrames[dragId],
              let targetFrame = tagFrames[tagId] else {
            return false
        }
        let visualDragFrame = dragFrame.offsetBy(dx: dragTranslation, dy: 0)
        return visualDragFrame.intersects(targetFrame)
    }

    func clampedTranslation(_ raw: CGFloat) -> CGFloat {
        guard let dragId = draggingTagId,
              let dragFrame = tagFrames[dragId] else { return raw }

        let allTagFrames = vm.tags.compactMap { tagFrames[$0.id] }
        guard !allTagFrames.isEmpty else { return raw }

        let leftBound = allTagFrames.map(\.minX).min() ?? 0
        let rightBound = allTagFrames.map(\.maxX).max() ?? 0

        let minOffset = leftBound - dragFrame.minX
        let maxOffset = rightBound - dragFrame.maxX

        return min(max(raw, minOffset), maxOffset)
    }

}
