// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI

/// The native search field used by the pre-macOS 27 settings shell.
///
/// Keeping the field as an NSSearchField is intentional: the settings window
/// keyboard routing identifies the field editor through its NSSearchField
/// delegate, and the clear button remains supplied by AppKit.
struct LegacySettingsSearchField: NSViewRepresentable {
    typealias NSViewType = NSView

    @Binding var text: String
    let blurRequest: Int

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> NSView {
        let host: NSView & LegacySearchFieldHost
        if #available(macOS 26.0, *) {
            host = LegacyGlassSearchFieldHost()
        } else {
            host = LegacyPlainSearchFieldHost()
        }
        host.searchField.delegate = context.coordinator
        context.coordinator.searchField = host.searchField
        return host
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.parent = self
        guard let host = nsView as? LegacySearchFieldHost else { return }
        let searchField = host.searchField

        if searchField.stringValue != text {
            searchField.stringValue = text
        }

        if context.coordinator.lastBlurRequest != blurRequest {
            context.coordinator.lastBlurRequest = blurRequest
            if let editor = nsView.window?.firstResponder as? NSTextView,
               let editorSearchField = editor.delegate as? NSSearchField,
               editorSearchField === searchField {
                nsView.window?.makeFirstResponder(nil)
            }
        }
    }

    final class Coordinator: NSObject, NSSearchFieldDelegate {
        var parent: LegacySettingsSearchField
        weak var searchField: NSSearchField?
        var lastBlurRequest: Int

        init(_ parent: LegacySettingsSearchField) {
            self.parent = parent
            lastBlurRequest = parent.blurRequest
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let searchField = notification.object as? NSSearchField else { return }
            parent.text = searchField.stringValue
        }
    }
}

private protocol LegacySearchFieldHost: AnyObject {
    var searchField: NSSearchField { get }
}

@MainActor
private func configureLegacySearchField(_ searchField: NSSearchField) {
    searchField.controlSize = .large
    searchField.font = .systemFont(ofSize: 13)
    searchField.focusRingType = .none
    // Setting isBordered before isBezeled matches the native search field
    // geometry; reversing the order clears the rounded bezel.
    searchField.isBordered = false
    searchField.isBezeled = true
    searchField.bezelStyle = .roundedBezel
    searchField.drawsBackground = false
    searchField.placeholderString = NSLocalizedString("搜索设置", comment: "Settings search placeholder")
    searchField.sendsSearchStringImmediately = true
}

private final class LegacyPlainSearchFieldHost: NSView, LegacySearchFieldHost {
    let searchField = NSSearchField(frame: .zero)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configureLegacySearchField(searchField)
        addSubview(searchField)
        searchField.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            searchField.leadingAnchor.constraint(equalTo: leadingAnchor),
            searchField.trailingAnchor.constraint(equalTo: trailingAnchor),
            searchField.topAnchor.constraint(equalTo: topAnchor),
            searchField.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

@available(macOS 26.0, *)
private final class LegacyGlassSearchFieldHost: NSView, LegacySearchFieldHost {
    let searchField: NSSearchField = LegacyGlassSearchControl(frame: .zero)
    private let glass = NSGlassEffectView(frame: .zero)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configureLegacySearchField(searchField)

        let content = NSView(frame: NSRect(x: 0, y: 0, width: 160, height: 28))
        content.addSubview(searchField)
        glass.style = .regular
        glass.cornerRadius = 14
        glass.contentView = content
        addSubview(glass)

        glass.translatesAutoresizingMaskIntoConstraints = false
        content.translatesAutoresizingMaskIntoConstraints = false
        searchField.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            glass.leadingAnchor.constraint(equalTo: leadingAnchor),
            glass.trailingAnchor.constraint(equalTo: trailingAnchor),
            glass.topAnchor.constraint(equalTo: topAnchor),
            glass.bottomAnchor.constraint(equalTo: bottomAnchor),
            glass.heightAnchor.constraint(equalToConstant: 28),
            content.leadingAnchor.constraint(equalTo: glass.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: glass.trailingAnchor),
            content.topAnchor.constraint(equalTo: glass.topAnchor),
            content.bottomAnchor.constraint(equalTo: glass.bottomAnchor),
            searchField.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            searchField.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            searchField.topAnchor.constraint(equalTo: content.topAnchor),
            searchField.bottomAnchor.constraint(equalTo: content.bottomAnchor)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

/// Prevents the legacy NavigationSplitView sidebar from being collapsed or
/// resized away. It only changes the split item containing this bridge and
/// leaves the split view's existing delegate untouched.
struct LegacySidebarSplitViewGuard: NSViewRepresentable {
    func makeNSView(context: Context) -> LegacySidebarSplitViewGuardView {
        LegacySidebarSplitViewGuardView()
    }

    func updateNSView(_ nsView: LegacySidebarSplitViewGuardView, context: Context) {}
}

final class LegacySidebarSplitViewGuardView: NSView {
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        enforceSidebarItem()
    }

    override func layout() {
        super.layout()
        enforceSidebarItem()
    }

    private func enforceSidebarItem() {
        guard window != nil else { return }

        var currentView: NSView? = self
        while let view = currentView {
            if let splitView = view as? NSSplitView,
               let splitViewController = splitView.delegate as? NSSplitViewController {
                configureSidebarItem(in: splitViewController)
                return
            }
            currentView = view.superview
        }
    }

    private func configureSidebarItem(in splitViewController: NSSplitViewController) {
        guard let sidebarItem = splitViewController.splitViewItems.first(where: {
            self.isDescendant(of: $0.viewController.view)
        }) else { return }

        (window as? LegacySettingsWindow)?.keepSidebarExpanded(sidebarItem)

        let width = SettingsMetrics.sidebarWidth
        if sidebarItem.canCollapse {
            sidebarItem.canCollapse = false
        }
        if sidebarItem.isCollapsed {
            sidebarItem.isCollapsed = false
        }
        if sidebarItem.minimumThickness != width {
            sidebarItem.minimumThickness = width
        }
        if sidebarItem.maximumThickness != width {
            sidebarItem.maximumThickness = width
        }
    }

}

/// Register the floating search bar with the native sidebar so AppKit can blur
/// scrolling content behind it, including the area below the titlebar.
@available(macOS 26.0, *)
final class LegacySettingsSearchAccessory: NSSplitViewItemAccessoryViewController {
    init() {
        super.init(nibName: nil, bundle: nil)
        automaticallyAppliesContentInsets = false
        if #available(macOS 26.1, *) {
            preferredScrollEdgeEffectStyle = .soft
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func loadView() {
        let hostingView = NSHostingView(rootView: LegacySettingsSearchBar().environmentObject(SettingsNavigationState.shared))
        hostingView.sizingOptions = []
        hostingView.frame = NSRect(x: 0, y: 0, width: SettingsMetrics.sidebarWidth, height: 46)
        view = hostingView
        view.heightAnchor.constraint(equalToConstant: 46).isActive = true
    }
}

/// The pre-macOS 27 sidebar search placement.
struct LegacySettingsSidebar: View {
    var body: some View {
        GeometryReader { geometry in
            let contentTop = geometry.frame(in: .global).minY
            let sidebar = SettingsSidebar()
                .environment(\.legacySidebarBlurRange, (contentTop - 23)...(contentTop + 9))
                .scrollIndicators(.never)
                .background {
                    LegacySidebarSplitViewGuard()
                }

            if #available(macOS 26.0, *) {
                sidebar
            } else {
                sidebar
                    .safeAreaInset(edge: .top, spacing: 0) {
                        LegacySettingsSearchBar()
                    }
            }
        }
    }
}

private struct LegacySettingsSearchBar: View {
    @EnvironmentObject private var navigation: SettingsNavigationState

    var body: some View {
        LegacySettingsSearchField(
            text: $navigation.searchQuery,
            blurRequest: navigation.searchBlurRequest
        )
        .frame(height: 28)
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
    }
}
