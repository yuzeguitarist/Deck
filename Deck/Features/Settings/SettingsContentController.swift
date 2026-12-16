// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Combine
import SwiftUI

/// The sidebar and the exposed rounded corners share a glass background created by the native sidebar factory.
/// The split view reuses existing content; the right side uses the system content background material with real rounded clipping.
@available(macOS 26.0, *)
@MainActor
private final class SettingsContentCanvasController: NSViewController, NSToolbarDelegate, NSSearchFieldDelegate {
    private final class SplitView: NSSplitView {
        override var dividerThickness: CGFloat { 0 }

        override func drawDivider(in rect: NSRect) {}
    }

    private final class RootView: NSView {
        weak var searchField: NSSearchField?

        override func layout() {
            super.layout()
            guard let window, let searchField else { return }
            let contentLayoutRect = convert(window.contentLayoutRect, from: nil)
            searchField.frame = NSRect(
                x: 10,
                y: contentLayoutRect.maxY - 9 - 28,
                width: 160,
                height: 28
            )
        }
    }

    private final class DarkDetailTintView: NSView {
        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            wantsLayer = true
            updateTint()
        }

        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override func hitTest(_ point: NSPoint) -> NSView? {
            nil
        }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            updateTint()
        }

        private func updateTint() {
            let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            // In dark mode `.contentBackground` nearly matches the left sidebar glass (~RGB 38 vs 40).
            // A uniform subtle light fill inside the clipped detail view gives dark mode the same
            // grayer-left / lighter-right separation as light mode while preserving the 20pt continuous corners.
            layer?.backgroundColor = isDark
                ? NSColor.white.withAlphaComponent(0.085).cgColor
                : NSColor.clear.cgColor
        }
    }

    private final class DetailBackgroundView: NSVisualEffectView {
        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            material = .contentBackground
            blendingMode = .withinWindow
            state = .active
            wantsLayer = true
            layer?.cornerRadius = 20
            layer?.cornerCurve = .continuous
            layer?.maskedCorners = [.layerMinXMinYCorner, .layerMinXMaxYCorner]
            layer?.masksToBounds = true
        }

        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }
    }

    private let navigation: SettingsNavigationState
    private let innerSplitViewController = NSSplitViewController()
    private let searchField = NSSearchField(frame: NSRect(x: 10, y: 511, width: 160, height: 28))
    private let sidebarHostingController: NSHostingController<AnyView>
    private let detailHostingController: NSHostingController<AnyView>
    private let backItem = NSToolbarItem(itemIdentifier: .init("settings.navigation.back"))
    private let forwardItem = NSToolbarItem(itemIdentifier: .init("settings.navigation.forward"))
    private var subscriptions = Set<AnyCancellable>()

    init(navigation: SettingsNavigationState) {
        self.navigation = navigation
        // Keep content on the non-vibrancy rendering so text color does not wash out from inheriting the window-wide glass.
        sidebarHostingController = NSHostingController(
            rootView: AnyView(
                SettingsSidebar()
                    .environmentObject(navigation)
                    .environment(\.backgroundMaterial, nil)
            )
        )
        detailHostingController = NSHostingController(
            rootView: AnyView(
                SettingsDetailView()
                    .environmentObject(navigation)
                    .environment(\.backgroundMaterial, nil)
            )
        )
        super.init(nibName: nil, bundle: nil)

        configureToolbarItem(backItem, symbolName: "chevron.left", action: #selector(goBack), accessibilityDescription: NSLocalizedString("返回", comment: "Settings: navigate back"))
        configureToolbarItem(forwardItem, symbolName: "chevron.right", action: #selector(goForward), accessibilityDescription: NSLocalizedString("前进", comment: "Settings: navigate forward"))

        navigation.$canGoBack
            .combineLatest(navigation.$canGoForward)
            .sink { [weak self] canGoBack, canGoForward in
                self?.backItem.isEnabled = canGoBack
                self?.forwardItem.isEnabled = canGoForward
            }
            .store(in: &subscriptions)

        navigation.$searchQuery
            .sink { [weak self] query in
                guard let self, self.searchField.stringValue != query else { return }
                self.searchField.stringValue = query
            }
            .store(in: &subscriptions)

        navigation.$searchBlurRequest
            .sink { [weak self] _ in
                self?.resignSearchIfEditing()
            }
            .store(in: &subscriptions)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func loadView() {
        let root = RootView(frame: NSRect(x: 0, y: 0, width: 780, height: 600))
        view = root

        let splitView = SplitView()
        splitView.isVertical = true
        innerSplitViewController.splitView = splitView

        let sidebarController = NSViewController()
        sidebarController.view = NSView(frame: NSRect(x: 0, y: 0, width: 180, height: 600))
        let detailController = NSViewController()
        detailController.view = DetailBackgroundView(frame: NSRect(x: 0, y: 0, width: 600, height: 600))

        let sidebarItem = NSSplitViewItem(viewController: sidebarController)
        sidebarItem.minimumThickness = SettingsMetrics.sidebarWidth
        sidebarItem.maximumThickness = SettingsMetrics.sidebarWidth
        sidebarItem.canCollapse = false
        innerSplitViewController.addSplitViewItem(sidebarItem)
        innerSplitViewController.addSplitViewItem(NSSplitViewItem(viewController: detailController))

        addChild(innerSplitViewController)
        root.addSubview(innerSplitViewController.view)
        pin(innerSplitViewController.view, to: root)

        sidebarController.addChild(sidebarHostingController)
        sidebarController.view.addSubview(sidebarHostingController.view)
        sidebarHostingController.sizingOptions = []
        sidebarHostingController.view.additionalSafeAreaInsets.top = 46
        pin(sidebarHostingController.view, to: sidebarController.view)

        let darkDetailTint = DarkDetailTintView(frame: detailController.view.bounds)
        detailController.view.addSubview(darkDetailTint)
        pin(darkDetailTint, to: detailController.view)

        detailController.addChild(detailHostingController)
        detailController.view.addSubview(detailHostingController.view)
        detailHostingController.sizingOptions = []
        pin(detailHostingController.view, to: detailController.view)

        searchField.controlSize = .large
        searchField.font = .systemFont(ofSize: 13)
        // Setting isBordered before isBezeled matches SwiftUI's native search
        // field geometry; reversing the order clears the rounded bezel.
        searchField.isBordered = false
        searchField.isBezeled = true
        searchField.bezelStyle = .roundedBezel
        searchField.drawsBackground = false
        searchField.placeholderString = NSLocalizedString("搜索设置", comment: "Settings search placeholder")
        searchField.delegate = self
        searchField.sendsSearchStringImmediately = true
        root.addSubview(searchField)
        root.searchField = searchField
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        installKeyboardHandler()
    }

    override func viewWillDisappear() {
        removeKeyboardHandler()
        super.viewWillDisappear()
    }

    func controlTextDidChange(_ notification: Notification) {
        navigation.searchQuery = searchField.stringValue
    }

    func makeToolbar() -> NSToolbar {
        let toolbar = NSToolbar(identifier: "SettingsNavigationToolbar")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        return toolbar
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [
            .init("settings.navigation.tracking"),
            backItem.itemIdentifier,
            forwardItem.itemIdentifier,
            .flexibleSpace
        ]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(
        _ toolbar: NSToolbar,
        itemForItemIdentifier identifier: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        if identifier.rawValue == "settings.navigation.tracking" {
            return NSTrackingSeparatorToolbarItem(
                identifier: identifier,
                splitView: innerSplitViewController.splitView,
                dividerIndex: 0
            )
        }
        if identifier == backItem.itemIdentifier { return backItem }
        if identifier == forwardItem.itemIdentifier { return forwardItem }
        return nil
    }

    @objc private func goBack() {
        navigation.goBack()
    }

    @objc private func goForward() {
        navigation.goForward()
    }

    private func configureToolbarItem(
        _ item: NSToolbarItem,
        symbolName: String,
        action: Selector,
        accessibilityDescription: String
    ) {
        let localizedDescription = NSLocalizedString(accessibilityDescription, comment: "Settings navigation toolbar item")
        item.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: localizedDescription)
        item.label = localizedDescription
        item.paletteLabel = localizedDescription
        item.toolTip = localizedDescription
        item.isBordered = true
        item.autovalidates = false
        item.target = self
        item.action = action
    }

    private func installKeyboardHandler() {
        EventDispatcher.shared.registerHandler(
            matching: .keyDown,
            key: "settingsTabNavigation",
            priority: 120
        ) { [weak self] event in
            guard let self else { return event }
            return self.handleKeyEvent(event)
        }
    }

    private func removeKeyboardHandler() {
        EventDispatcher.shared.unregisterHandler("settingsTabNavigation")
    }

    private func handleKeyEvent(_ event: NSEvent) -> NSEvent? {
        guard let window = view.window, event.window === window else {
            return event
        }

        let modifiers = event.modifierFlags.intersection([.command, .control, .option])
        if event.keyCode == KeyCode.tab, modifiers.isEmpty {
            navigation.cycleTab(forward: !event.modifierFlags.contains(.shift))
            return nil
        }

        let editor = window.firstResponder as? NSTextView
        let isEditingSearch = editor?.delegate === searchField
        guard isEditingSearch, navigation.isSearching, modifiers.isEmpty else {
            return event
        }

        switch event.keyCode {
        case KeyCode.downArrow:
            navigation.moveSearchHighlight(by: 1)
            return nil
        case KeyCode.upArrow:
            navigation.moveSearchHighlight(by: -1)
            return nil
        case KeyCode.return, KeyCode.keypadEnter:
            navigation.activateHighlightedResult()
            return nil
        default:
            return event
        }
    }

    private func resignSearchIfEditing() {
        guard let window = view.window,
              let editor = window.firstResponder as? NSTextView,
              editor.delegate === searchField else { return }
        window.makeFirstResponder(nil)
    }

    private func pin(_ child: NSView, to parent: NSView) {
        child.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            child.leadingAnchor.constraint(equalTo: parent.leadingAnchor),
            child.trailingAnchor.constraint(equalTo: parent.trailingAnchor),
            child.topAnchor.constraint(equalTo: parent.topAnchor),
            child.bottomAnchor.constraint(equalTo: parent.bottomAnchor)
        ])
    }
}

@available(macOS 26.0, *)
@MainActor
final class SettingsContentController: NSSplitViewController {
    private let canvasController: SettingsContentCanvasController

    init(navigation: SettingsNavigationState) {
        canvasController = SettingsContentCanvasController(navigation: navigation)
        super.init(nibName: nil, bundle: nil)

        let sidebarItem = NSSplitViewItem(sidebarWithViewController: canvasController)
        sidebarItem.canCollapse = false
        sidebarItem.allowsFullHeightLayout = true
        sidebarItem.automaticallyAdjustsSafeAreaInsets = true
        addSplitViewItem(sidebarItem)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func makeToolbar() -> NSToolbar {
        canvasController.makeToolbar()
    }
}
