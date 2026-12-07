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
