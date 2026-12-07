// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

extension CursorAssistantService {
    private enum AccessibilityAnchorSource: String {
        case caretRange = "caret-range"
        case previousCharacter = "previous-character"
        case nextCharacter = "next-character"
        case focusedElementFrame = "focused-element-frame"
        case focusedWindowFrame = "focused-window-frame"
    }

    private struct AccessibilityTextAnchor {
        let point: NSPoint
        let source: AccessibilityAnchorSource
    }

    private struct CaretPositionContext {
        let anchor: NSPoint
        let focusedElementFrame: NSRect?
        let focusedWindowFrame: NSRect?
        let source: AccessibilityAnchorSource
    }

    func getCursorPosition() -> NSPoint {
        let mouse = NSEvent.mouseLocation

        // Prefer the text insertion point; fall back to the mouse only if every AX approach fails, so the mouse position does not interfere in terminals etc.
        guard let context = getCaretPositionContextFromAccessibility() else {
            return mouse
        }

        if isPointOnAnyScreen(context.anchor),
           isReliableCaretPosition(
               context.anchor,
               focusedElementFrame: context.focusedElementFrame,
               focusedWindowFrame: context.focusedWindowFrame
           ) {
            log.debug("CursorAssistant: Resolved anchor via \(context.source.rawValue) at \(context.anchor)")
            return context.anchor
        }

        if let fallback = fallbackAnchor(from: context.focusedElementFrame),
           isPointOnAnyScreen(fallback) {
            log.debug("CursorAssistant: Recovered off-screen anchor via focused-element-frame at \(fallback)")
            return fallback
        }

        if let fallback = fallbackAnchor(from: context.focusedWindowFrame),
           isPointOnAnyScreen(fallback) {
            log.debug("CursorAssistant: Recovered off-screen anchor via focused-window-frame at \(fallback)")
            return fallback
        }

        return mouse
    }

    private func isPointOnAnyScreen(_ point: NSPoint) -> Bool {
        NSScreen.screens.contains { screen in
            screen.frame.insetBy(dx: -2, dy: -2).contains(point)
        }
    }

    private func isPoint(_ point: NSPoint, inside frame: NSRect?, padding: CGFloat = 24) -> Bool {
        guard let frame else { return false }
        return frame.insetBy(dx: -padding, dy: -padding).contains(point)
    }

    private func isReliableCaretPosition(
        _ point: NSPoint,
        focusedElementFrame: NSRect?,
        focusedWindowFrame: NSRect?
    ) -> Bool {
        if isPoint(point, inside: focusedElementFrame) {
            return true
        }

        if isPoint(point, inside: focusedWindowFrame) {
            return true
        }

        // Some apps do not expose the input area or window frame; keep trusting the insertion point as long as it is still on screen.
        return focusedElementFrame == nil && focusedWindowFrame == nil
    }

    private func fallbackAnchor(from frame: NSRect?) -> NSPoint? {
        guard let frame, frame.width > 0, frame.height > 0 else { return nil }

        // When a terminal does not expose the real insertion point, fall back to the lower-left of the focused input area, as close to the usual input position as possible instead of the mouse.
        let insetX = min(max(frame.width * 0.12, 18), 72)
        let insetY = min(max(frame.height * 0.10, 18), 56)
        return NSPoint(x: frame.minX + insetX, y: frame.minY + insetY)
    }

    private func axUIElement(from value: CFTypeRef?) -> AXUIElement? {
        guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return unsafeDowncast(value, to: AXUIElement.self)
    }

    private func axValue(from value: CFTypeRef?) -> AXValue? {
        guard let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        return unsafeDowncast(value, to: AXValue.self)
    }

    private func getCaretPositionContextFromAccessibility() -> CaretPositionContext? {
        guard AXIsProcessTrusted(),
              let focusedApp = NSWorkspace.shared.frontmostApplication else {
            return nil
        }

        let appElement = AXUIElementCreateApplication(focusedApp.processIdentifier)

        var focusedElementValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appElement, kAXFocusedUIElementAttribute as CFString, &focusedElementValue) == .success,
              let focusedElement = axUIElement(from: focusedElementValue) else {
            return nil
        }

        let focusedElementFrame = getAccessibilityFrame(from: focusedElement)

        var focusedWindowValue: CFTypeRef?
        let focusedWindow: AXUIElement? = {
            guard AXUIElementCopyAttributeValue(appElement, kAXFocusedWindowAttribute as CFString, &focusedWindowValue) == .success else {
                return nil
            }
            return axUIElement(from: focusedWindowValue)
        }()

        let focusedWindowFrame = focusedWindow.flatMap { self.getAccessibilityFrame(from: $0) }

        if let textAnchor = getCaretPosition(from: focusedElement) {
            return CaretPositionContext(
                anchor: textAnchor.point,
                focusedElementFrame: focusedElementFrame,
                focusedWindowFrame: focusedWindowFrame,
                source: textAnchor.source
            )
        }

        if let fallback = fallbackAnchor(from: focusedElementFrame) {
            return CaretPositionContext(
                anchor: fallback,
                focusedElementFrame: focusedElementFrame,
                focusedWindowFrame: focusedWindowFrame,
                source: .focusedElementFrame
            )
        }

        if let fallback = fallbackAnchor(from: focusedWindowFrame) {
            return CaretPositionContext(
                anchor: fallback,
                focusedElementFrame: focusedElementFrame,
                focusedWindowFrame: focusedWindowFrame,
                source: .focusedWindowFrame
            )
        }

        return nil
    }

    private func getSelectedTextRange(from element: AXUIElement) -> CFRange? {
        var selectedRange: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &selectedRange) == .success,
              let selectedRangeValue = axValue(from: selectedRange) else {
            return nil
        }

        var range = CFRange()
        guard AXValueGetValue(selectedRangeValue, .cfRange, &range),
              range.location != kCFNotFound,
              range.location >= 0,
              range.length >= 0 else {
            return nil
        }

        return range
    }

    private func getBoundsForRange(_ range: CFRange, in element: AXUIElement) -> CGRect? {
        var mutableRange = range
        guard let rangeValue = AXValueCreate(.cfRange, &mutableRange) else {
            return nil
        }

        var bounds: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(
            element,
            kAXBoundsForRangeParameterizedAttribute as CFString,
            rangeValue,
            &bounds
        ) == .success,
              let boundsValue = axValue(from: bounds) else {
            return nil
        }

        var rect = CGRect.zero
        guard AXValueGetValue(boundsValue, .cgRect, &rect) else {
            return nil
        }

        return rect
    }

    private func textAnchor(
        for range: CFRange,
        in element: AXUIElement,
        source: AccessibilityAnchorSource,
        useTrailingEdge: Bool
    ) -> AccessibilityTextAnchor? {
        guard let rect = getBoundsForRange(range, in: element) else {
            return nil
        }

        let convertedRect = convertAccessibilityRectToScreenCoordinates(rect)
        let x = useTrailingEdge ? convertedRect.maxX : convertedRect.minX
        return AccessibilityTextAnchor(
            point: NSPoint(x: x, y: convertedRect.minY),
            source: source
        )
    }

    private func getCaretPosition(from element: AXUIElement) -> AccessibilityTextAnchor? {
        guard let selectedRange = getSelectedTextRange(from: element) else {
            return nil
        }

        if let anchor = textAnchor(
            for: selectedRange,
            in: element,
            source: .caretRange,
            useTrailingEdge: selectedRange.length > 0
        ) {
            return anchor
        }

        // Many apps return kAXErrorNoValue for a zero-length insertion point; derive the caret position from the adjacent character rect instead.
        guard selectedRange.length == 0 else {
            return nil
        }

        if selectedRange.location > 0,
           let anchor = textAnchor(
               for: CFRange(location: selectedRange.location - 1, length: 1),
               in: element,
               source: .previousCharacter,
               useTrailingEdge: true
           ) {
            return anchor
        }

        if let anchor = textAnchor(
            for: CFRange(location: selectedRange.location, length: 1),
            in: element,
            source: .nextCharacter,
            useTrailingEdge: false
        ) {
            return anchor
        }

        return nil
    }

    private func getAccessibilityFrame(from element: AXUIElement) -> NSRect? {
        guard let positionValue = copyAXValueAttribute(from: element, attribute: kAXPositionAttribute as CFString),
              let sizeValue = copyAXValueAttribute(from: element, attribute: kAXSizeAttribute as CFString) else {
            return nil
        }

        var position = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(positionValue, .cgPoint, &position),
              AXValueGetValue(sizeValue, .cgSize, &size) else {
            return nil
        }

        return convertAccessibilityRectToScreenCoordinates(CGRect(origin: position, size: size))
    }

    private func copyAXValueAttribute(from element: AXUIElement, attribute: CFString) -> AXValue? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &value) == .success else {
            return nil
        }
        return axValue(from: value)
    }

    private func convertAccessibilityRectToScreenCoordinates(_ rect: CGRect) -> NSRect {
        let screenMaxY = NSScreen.screens.map { $0.frame.maxY }.max() ?? 0
        return NSRect(
            x: rect.origin.x,
            y: screenMaxY - rect.origin.y - rect.height,
            width: rect.width,
            height: rect.height
        )
    }

    // MARK: - Screen Context Reading

    /// Reads the text before the cursor (for on-screen context detection)
    /// - Parameter length: number of characters to read (5-10 recommended)
    /// - Returns: the text before the cursor, or nil on failure
    func readTextBeforeCursor(length: Int = 10) -> String? {
        guard AXIsProcessTrusted() else { return nil }
        guard let focusedApp = NSWorkspace.shared.frontmostApplication else { return nil }

        let appElement = AXUIElementCreateApplication(focusedApp.processIdentifier)

        var focusedElement: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appElement, kAXFocusedUIElementAttribute as CFString, &focusedElement) == .success,
              let element = axUIElement(from: focusedElement) else {
            return nil
        }

        var selectedRangeValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &selectedRangeValue) == .success,
              let selectedRangeValue = axValue(from: selectedRangeValue) else {
            return nil
        }

        var selectedRange = CFRange()
        guard AXValueGetValue(selectedRangeValue, .cfRange, &selectedRange) else {
            return nil
        }

        let start = max(0, selectedRange.location - length)
        let readLength = selectedRange.location - start
        guard readLength > 0 else { return nil }

        var readRange = CFRange(location: start, length: readLength)
        guard let rangeValue = AXValueCreate(.cfRange, &readRange) else {
            return nil
        }

        var textValue: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(
            element,
            kAXStringForRangeParameterizedAttribute as CFString,
            rangeValue,
            &textValue
        ) == .success else {
            return nil
        }

        return textValue as? String
    }
}
