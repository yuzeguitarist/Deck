// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI

final class CursorAssistantController: @unchecked Sendable {
    static let shared = CursorAssistantController()

    private var window: NSWindow?
    private var hostingView: NSHostingView<CursorAssistantView>?
    private var viewModel = CursorAssistantViewModel()
    private var globalMouseMonitor: Any?
    private var localMouseMonitor: Any?

    private let windowWidth: CGFloat = 420
    private let itemHeight: CGFloat = 42
    private let padding: CGFloat = 6
    private let maxVisibleItems = 8

    private init() {
        setupCallbacks()
    }

    private func setupCallbacks() {
        let service = CursorAssistantService.shared

        service.onShow = { [weak self] items, position in
            self?.show(items: items, at: position)
        }

        service.onHide = { [weak self] in
            self?.hide()
        }

        service.onSelect = { [weak self] item in
            self?.pasteItem(item)
        }

        service.onSelectionChange = { [weak self] index in
            self?.viewModel.selectedIndex = index
        }
    }

    // MARK: - Public Methods

    func show(items: [ClipboardItem], at position: NSPoint) {
        viewModel.items = items
        viewModel.selectedIndex = 0

        if window == nil {
            createWindow()
        }

        updateWindowSize(itemCount: items.count)
        updatePosition(near: position)

        window?.orderFront(nil)
        startDismissMonitoring()

        startSelectionObservation()
    }

    func hide() {
        window?.orderOut(nil)
        stopDismissMonitoring()
        viewModel.items = []
        viewModel.selectedIndex = 0
    }

    func pasteItem(_ item: ClipboardItem) {
        let triggerLength = CursorAssistantService.shared.matchedTriggerWordLength

        // Hide the window (hiding via the service fires the onHide callback)
        hide()

        // Delete the trigger word first, then paste
        if triggerLength > 0 {
            CursorAssistantService.shared.deleteTriggerWord(length: triggerLength)
            CursorAssistantService.shared.resetTriggerWordLength()

            DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) {
                ClipboardService.shared.paste(item, asPlainText: false)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                    ClipboardService.shared.simulatePaste()
                }
            }
        } else {
            ClipboardService.shared.paste(item, asPlainText: false)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                ClipboardService.shared.simulatePaste()
            }
        }
    }

    // MARK: - Private Methods

    private func createWindow() {
        let initialHeight = CGFloat(maxVisibleItems) * itemHeight + padding * 2

        let window = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: windowWidth, height: initialHeight),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        window.level = .popUpMenu
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.isMovable = false
        window.hidesOnDeactivate = false
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        window.ignoresMouseEvents = false

        let assistantView = CursorAssistantView(viewModel: viewModel) { [weak self] item in
            self?.pasteItem(item)
        }

        let hosting = NSHostingView(rootView: assistantView)
        window.contentView = hosting

        self.hostingView = hosting
        self.window = window
    }

    private func updateWindowSize(itemCount: Int) {
        guard let window = window else { return }

        let visibleCount = min(itemCount, maxVisibleItems)
        let height = CGFloat(visibleCount) * itemHeight + padding * 2

        var frame = window.frame
        frame.size.width = windowWidth
        frame.size.height = height
        window.setFrame(frame, display: true)
    }

    private func updatePosition(near cursorPosition: NSPoint) {
        guard let window = window else { return }

        let anchor = normalizedAnchorPoint(from: cursorPosition)
        guard let screen = screen(containing: anchor) ?? NSScreen.main ?? NSScreen.screens.first else { return }

        let screenFrame = screen.visibleFrame
        let windowSize = window.frame.size

        var x = anchor.x + 10
        var y = anchor.y - windowSize.height - 10

        if x + windowSize.width > screenFrame.maxX {
            x = anchor.x - windowSize.width - 10
        }
        if x < screenFrame.minX {
            x = screenFrame.minX + 10
        }

        if y < screenFrame.minY {
            y = anchor.y + 20
        }
        if y + windowSize.height > screenFrame.maxY {
            y = screenFrame.maxY - windowSize.height - 10
        }

        window.setFrameOrigin(NSPoint(x: x, y: y))
    }

    private func normalizedAnchorPoint(from point: NSPoint) -> NSPoint {
        // Clamp bad coordinates to the nearest screen instead of falling back to the mouse, which would hijack terminal use
        if screen(containing: point) != nil {
            return point
        }

        guard let screen = nearestScreen(to: point) ?? NSScreen.main ?? NSScreen.screens.first else {
            return NSEvent.mouseLocation
        }

        let frame = screen.visibleFrame.insetBy(dx: 10, dy: 10)
        return NSPoint(
            x: min(max(point.x, frame.minX), frame.maxX),
            y: min(max(point.y, frame.minY), frame.maxY)
        )
    }

    private func screen(containing point: NSPoint) -> NSScreen? {
        NSScreen.screens.first(where: { screen in
            screen.visibleFrame.contains(point) || screen.frame.contains(point)
        })
    }

    private func nearestScreen(to point: NSPoint) -> NSScreen? {
        NSScreen.screens.min { lhs, rhs in
            distance(from: point, to: lhs.visibleFrame) < distance(from: point, to: rhs.visibleFrame)
        }
    }

    private func distance(from point: NSPoint, to rect: NSRect) -> CGFloat {
        let dx: CGFloat
        if point.x < rect.minX {
            dx = rect.minX - point.x
        } else if point.x > rect.maxX {
            dx = point.x - rect.maxX
        } else {
            dx = 0
        }

        let dy: CGFloat
        if point.y < rect.minY {
            dy = rect.minY - point.y
        } else if point.y > rect.maxY {
            dy = point.y - rect.maxY
        } else {
            dy = 0
        }

        return hypot(dx, dy)
    }

    private func startSelectionObservation() {
        // Simple polling of CursorAssistantService selection changes (@Observable already drives UI updates)
    }

    private func startDismissMonitoring() {
        guard globalMouseMonitor == nil, localMouseMonitor == nil else { return }

        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown]) { [weak self] event in
            let clickPoint = event.locationInWindow
            Task { @MainActor [weak self] in
                self?.handleOutsideClick(at: clickPoint)
            }
        }

        localMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown]) { [weak self] event in
            let clickPoint: NSPoint
            if let eventWindow = event.window {
                clickPoint = eventWindow.convertToScreen(NSRect(origin: event.locationInWindow, size: .zero)).origin
            } else {
                clickPoint = event.locationInWindow
            }
            Task { @MainActor [weak self] in
                self?.handleOutsideClick(at: clickPoint)
            }
            return event
        }
    }

    private func stopDismissMonitoring() {
        if let monitor = globalMouseMonitor {
            NSEvent.removeMonitor(monitor)
            globalMouseMonitor = nil
        }
        if let monitor = localMouseMonitor {
            NSEvent.removeMonitor(monitor)
            localMouseMonitor = nil
        }
    }

    @MainActor
    private func handleOutsideClick(at clickPoint: NSPoint) {
        guard let window = window, window.isVisible else { return }

        guard !window.frame.contains(clickPoint) else { return }

        DispatchQueue.main.async {
            CursorAssistantService.shared.hide()
        }
    }
}

@Observable
final class CursorAssistantViewModel {
    var items: [ClipboardItem] = []
    var selectedIndex: Int = 0 {
        didSet {
            CursorAssistantService.shared.selectedIndex = selectedIndex
        }
    }
}

// MARK: - Cursor Assistant View

struct CursorAssistantView: View {
    @Bindable var viewModel: CursorAssistantViewModel
    let onSelect: (ClipboardItem) -> Void

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 0) {
                    ForEach(Array(viewModel.items.enumerated()), id: \.element.uniqueId) { index, item in
                        CursorAssistantItemRow(
                            item: item,
                            index: index,
                            isSelected: index == viewModel.selectedIndex,
                            onTap: {
                                viewModel.selectedIndex = index
                                onSelect(item)
                            }
                        )
                        .id(index)
                    }
                }
                .padding(.vertical, 4)
            }
            // Follow arrow-key selection when items exceed the visible rows (template library, #138)
            .onChange(of: viewModel.selectedIndex) { _, newIndex in
                proxy.scrollTo(newIndex)
            }
        }
        .frame(width: 420)
        .background {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(.ultraThinMaterial)
                .shadow(color: .black.opacity(0.25), radius: 12, y: 6)
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

// MARK: - Item Row

private struct CursorAssistantItemRow: View {
    let item: ClipboardItem
    let index: Int
    let isSelected: Bool
    let onTap: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 10) {
            Text(index < 9 ? "\(index + 1)" : "")
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .foregroundStyle(isSelected ? .primary : .secondary)
                .frame(width: 18, height: 18)
                .background {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(isSelected ? Color.primary.opacity(0.15) : Color.clear)
                }

            Image(systemName: item.itemType.icon)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(isSelected ? .primary : .secondary)
                .frame(width: 16)

            Text(previewText)
                .font(.system(size: 12))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background {
            if isSelected {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(colorScheme == .dark ? Color.white.opacity(0.1) : Color.black.opacity(0.06))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(
                                colorScheme == .dark ? Color.white.opacity(0.2) : Color.black.opacity(0.15),
                                lineWidth: 1
                            )
                    )
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            onTap()
        }
    }

    private var previewText: String {
        let maxLength = 80

        if let title = item.displayTitle {
            return title
        }

        switch item.itemType {
        case .image:
            if let image = NSImage(data: item.data) {
                let size = image.size
                return String.localizedStringWithFormat(
                    NSLocalizedString("图片 %d×%d", comment: "Cursor Assistant image size"),
                    Int(size.width),
                    Int(size.height)
                )
            }
            return NSLocalizedString("图片", comment: "Image")
        case .file:
            if let paths = item.filePaths {
                if paths.count == 1 {
                    return URL(fileURLWithPath: paths[0]).lastPathComponent
                } else {
                    return String.localizedStringWithFormat(
                        NSLocalizedString("%d 个文件", comment: "Cursor Assistant file count"),
                        paths.count
                    )
                }
            }
            return NSLocalizedString("文件", comment: "File")
        case .color:
            return item.searchText.prefix(maxLength).description
        case .url:
            return item.searchText.prefix(maxLength).description
        case .code:
            let text = item.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
            return String(text.prefix(maxLength)).replacingOccurrences(of: "\n", with: " ")
        default:
            let text = item.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
            return String(text.prefix(maxLength)).replacingOccurrences(of: "\n", with: " ")
        }
    }
}

#Preview {
    CursorAssistantView(
        viewModel: {
            let vm = CursorAssistantViewModel()
            vm.items = [
                ClipboardItem(
                    pasteboardType: .string,
                    data: "Hello World".data(using: .utf8)!,
                    previewData: nil,
                    timestamp: Int64(Date().timeIntervalSince1970),
                    appPath: "",
                    appName: "Safari",
                    searchText: "Hello World",
                    contentLength: 11,
                    tagId: -1
                ),
                ClipboardItem(
                    pasteboardType: .string,
                    data: "https://example.com".data(using: .utf8)!,
                    previewData: nil,
                    timestamp: Int64(Date().timeIntervalSince1970),
                    appPath: "",
                    appName: "Chrome",
                    searchText: "https://example.com",
                    contentLength: 19,
                    tagId: -1
                ),
            ]
            vm.selectedIndex = 0
            return vm
        }()
    ) { _ in }
    .frame(width: 320)
    .background(Color.black.opacity(0.5))
}
