// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import ApplicationServices

/// Finds the insertion point of the app in front through the accessibility interface.
///
/// There is no one way that all apps answer. AppKit knows the bounds of a range of characters
/// (`kAXBoundsForRangeParameterizedAttribute`). In web content, also in Electron apps, only the text markers that VoiceOver
/// uses are right. Electron builds what can be asked only after a client asks for it.
nonisolated enum CaretLocator {
    enum Place: Equatable, Sendable {
        /// The insertion point, in AppKit's screen coordinates.
        case caret(CGRect)
        /// A guess inside the text field.
        case field(CGRect)

        var rect: CGRect {
            switch self {
            case .caret(let rect), .field(let rect): rect
            }
        }
    }

    /// An app that hangs must not hold up Deck.
    private static let timeout: Float = 0.25

    /// Where the person types. Nil when the app says nothing at all.
    @concurrent static func locate(in application: pid_t) async -> Place? {
        let app = AXUIElementCreateApplication(application)
        AXUIElementSetMessagingTimeout(app, timeout)
        let first = focusedPlace(in: app)
        if case .caret = first { return first }

        // Web content gets ready for such questions only when the first one comes. Electron has to be told; others refuse that.
        let isElectron = AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue) == .success
        guard isElectron || first == nil else { return first }
        var last = first
        for _ in 0..<4 {
            try? await Task.sleep(for: .milliseconds(80))
            last = focusedPlace(in: app) ?? last
            if case .caret = last { return last }
        }
        return last
    }

    private static func focusedPlace(in app: AXUIElement) -> Place? {
        element(app, kAXFocusedUIElementAttribute).flatMap(place)
    }

    /// The insertion point in a text.
    static func place(in element: AXUIElement) -> Place? {
        AXUIElementSetMessagingTimeout(element, timeout)
        let field = frame(of: element)
        if let caret = CaretGeometry.caret(from: answers(of: element, field: field)) ?? markedCaret(of: element, field: field) {
            return .caret(onScreen(caret))
        }
        guard let field, field.width > 0, field.height > 0 else { return nil }
        return .field(onScreen(CaretGeometry.guess(in: field)))
    }

    // MARK: - Ranges of characters

    private static func answers(of element: AXUIElement, field: CGRect?) -> CaretGeometry.Answers {
        var answers = CaretGeometry.Answers(field: field)
        guard let selection = selection(of: element) else { return answers }
        // Typing goes on at the end of a selection.
        let end = selection.location + selection.length
        answers.caret = bounds(of: CFRange(location: end, length: 0), in: element)
        if end > 0 {
            let before = CFRange(location: end - 1, length: 1)
            answers.previous = bounds(of: before, in: element)
            answers.isAfterLineBreak = string(of: before, in: element)?.first?.isNewline == true
            if answers.isAfterLineBreak { answers.first = bounds(of: CFRange(location: 0, length: 1), in: element) }
        }
        answers.next = bounds(of: CFRange(location: end, length: 1), in: element)
        return answers
    }

    private static func selection(of element: AXUIElement) -> CFRange? {
        var range = CFRange()
        guard let value = value(element, kAXSelectedTextRangeAttribute), AXValueGetValue(value, .cfRange, &range),
              range.location != kCFNotFound, range.location >= 0, range.length >= 0 else { return nil }
        return range
    }

    private static func bounds(of range: CFRange, in element: AXUIElement) -> CGRect? {
        rect(parameterized(element, kAXBoundsForRangeParameterizedAttribute, axValue(range)))
    }

    private static func string(of range: CFRange, in element: AXUIElement) -> String? {
        parameterized(element, kAXStringForRangeParameterizedAttribute, axValue(range)) as? String
    }

    // MARK: - Text markers

    /// The same from the markers of web content. The names are not in the SDK; WebKit and Chromium have them for VoiceOver.
    private static func markedCaret(of element: AXUIElement, field: CGRect?) -> CGRect? {
        guard let range = attribute(element, "AXSelectedTextMarkerRange") else { return nil }
        var answers = CaretGeometry.Answers(caret: rect(parameterized(element, "AXBoundsForTextMarkerRange", range)), field: field)
        if let end = parameterized(element, "AXEndTextMarkerForTextMarkerRange", range),
           let before = parameterized(element, "AXPreviousTextMarkerForTextMarker", end),
           let letter = parameterized(element, "AXTextMarkerRangeForUnorderedTextMarkers", [before, end] as CFArray) {
            answers.previous = rect(parameterized(element, "AXBoundsForTextMarkerRange", letter))
            answers.isAfterLineBreak = (parameterized(element, "AXStringForTextMarkerRange", letter) as? String)?.first?.isNewline == true
        }
        return CaretGeometry.caret(from: answers)
    }

    // MARK: - Elements

    @MainActor
    struct Editor: CursorAssistantEditor {
        var focus: CursorAssistantFocus? {
            guard let application = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return nil }
            let app = AXUIElementCreateApplication(application)
            AXUIElementSetMessagingTimeout(app, timeout)
            let field = AXIsProcessTrusted() ? element(app, kAXFocusedUIElementAttribute) : nil
            if let field { AXUIElementSetMessagingTimeout(field, timeout) }
            let range = field.flatMap(selection).map { NSRange(location: $0.location, length: $0.length) }
            return CursorAssistantFocus(application: application, field: field, selection: range)
        }

        func position(in application: pid_t) async -> CGRect {
            if AXIsProcessTrusted(), let place = await locate(in: application),
               NSScreen.screens.contains(where: { $0.frame.insetBy(dx: -2, dy: -2).contains(place.rect.origin) }) {
                return place.rect
            }
            return CGRect(origin: NSEvent.mouseLocation, size: .zero)
        }

        func text(in range: NSRange, of field: AXUIElement) -> String? {
            string(of: CFRange(location: range.location, length: range.length), in: field)
        }

        func select(_ range: NSRange, in field: AXUIElement) -> Bool {
            var writable = DarwinBoolean(false)
            guard AXUIElementIsAttributeSettable(field, kAXSelectedTextAttribute as CFString, &writable) == .success,
                  writable.boolValue, let value = axValue(CFRange(location: range.location, length: range.length)) else { return false }
            return AXUIElementSetAttributeValue(field, kAXSelectedTextRangeAttribute as CFString, value) == .success
        }

        func clearSelection(in field: AXUIElement) -> Bool {
            AXUIElementSetAttributeValue(field, kAXSelectedTextAttribute as CFString, "" as CFString) == .success
        }
    }

    private static func frame(of element: AXUIElement) -> CGRect? {
        var origin = CGPoint.zero, size = CGSize.zero
        guard let position = value(element, kAXPositionAttribute), AXValueGetValue(position, .cgPoint, &origin),
              let extent = value(element, kAXSizeAttribute), AXValueGetValue(extent, .cgSize, &size) else { return nil }
        return CGRect(origin: origin, size: size)
    }

    private static func onScreen(_ rect: CGRect) -> CGRect {
        CaretGeometry.flipped(rect, mainDisplayHeight: CGDisplayBounds(CGMainDisplayID()).height)
    }

    private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }

    private static func parameterized(_ element: AXUIElement, _ name: String, _ parameter: CFTypeRef?) -> CFTypeRef? {
        var value: CFTypeRef?
        guard let parameter, AXUIElementCopyParameterizedAttributeValue(element, name as CFString, parameter, &value) == .success else { return nil }
        return value
    }

    private static func element(_ element: AXUIElement, _ name: String) -> AXUIElement? {
        guard let value = attribute(element, name), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return unsafeDowncast(value, to: AXUIElement.self)
    }

    private static func value(_ element: AXUIElement, _ name: String) -> AXValue? {
        attribute(element, name).flatMap(value)
    }

    private static func value(_ reference: CFTypeRef) -> AXValue? {
        CFGetTypeID(reference) == AXValueGetTypeID() ? unsafeDowncast(reference, to: AXValue.self) : nil
    }

    private static func axValue(_ range: CFRange) -> AXValue? {
        var range = range
        return AXValueCreate(.cfRange, &range)
    }

    private static func rect(_ reference: CFTypeRef?) -> CGRect? {
        var rect = CGRect.zero
        guard let reference, let value = value(reference), AXValueGetValue(value, .cgRect, &rect) else { return nil }
        return rect
    }
}
