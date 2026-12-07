// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// IDE context capture and deep linking

import AppKit

nonisolated final class IDEDataCaptureBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Data?

    func store(_ newValue: Data?) {
        lock.lock()
        value = newValue
        lock.unlock()
    }

    func load() -> Data? {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

final class IDEAnchorService {
    static let shared = IDEAnchorService()

    private let sourceType = NSPasteboard.PasteboardType("org.nspasteboard.source")
    let zedMetadataType = NSPasteboard.PasteboardType("zed-metadata")
    private var didPromptAccessibility = false
    var cachedCLIPaths: [String: String] = [:]
    var checkedCLICommands: Set<String> = []
    static let maxZedMetadataBytes = 1 * 1024 * 1024
    static let maxSublimeSessionBytes = 4 * 1024 * 1024
    static let maxSublimeLineScanBytes = 16 * 1024 * 1024

    private let childrenInNavigationOrderAttribute = "AXChildrenInNavigationOrder" as CFString
    private let fileHintAttributes: [CFString] = [
        kAXDocumentAttribute as CFString,
        kAXFilenameAttribute as CFString,
        kAXURLAttribute as CFString
    ]

    private init() {}

    func captureAnchor(pasteboard: NSPasteboard, sourceApp: NSRunningApplication?) -> SourceAnchor? {
        let rawBundleId = pasteboardSourceBundleId(pasteboard) ?? sourceApp?.bundleIdentifier
        guard let rawBundleId else { return nil }
        let bundleId = IDEKind.normalizeBundleId(rawBundleId)
        guard let ide = IDEKind(bundleId: bundleId) else {
            return nil
        }

        if ide == .zed,
           let anchor = captureZedPasteboardAnchor(pasteboard: pasteboard, bundleId: bundleId) {
            return anchor
        }

        guard let targetApp = resolveTargetApplication(bundleId: bundleId, fallback: sourceApp) else {
            return nil
        }

        guard ensureAccessibilityPermission() else {
            return nil
        }

        return captureAnchor(app: targetApp, bundleId: bundleId, ide: ide)
    }

    func open(anchor: SourceAnchor) {
        guard anchor.canOpen else { return }

        switch anchor.ide {
        case .vscode:
            openInVSCode(anchor)
        case .xcode:
            openInXcode(anchor)
        case .jetbrains:
            openInJetBrains(anchor)
        case .sublime:
            openInSublime(anchor)
        case .zed:
            openInZed(anchor)
        }
    }

    // MARK: - AX Sanitizing (internal for tests)

    static func sanitizeAXLine0(_ value: Int?) -> Int? {
        guard let value else { return nil }
        if value == NSNotFound { return nil }
        if value < 0 { return nil }
        return value
    }

    static func sanitizeAXIndex(_ value: Int?) -> Int? {
        guard let value else { return nil }
        if value == NSNotFound { return nil }
        if value < 0 { return nil }
        return value
    }

    static func safeLine1(from line0: Int?) -> Int? {
        guard let line0 = sanitizeAXLine0(line0) else { return nil }
        let (line1, overflow) = line0.addingReportingOverflow(1)
        guard !overflow, line1 > 0 else { return nil }
        return line1
    }

    static func safeColumn1(caretIndex: Int?, lineRangeLocation: Int?) -> Int? {
        guard let caretIndex = sanitizeAXIndex(caretIndex),
              let lineRangeLocation = sanitizeAXIndex(lineRangeLocation) else {
            return nil
        }
        let (diff, overflow1) = caretIndex.subtractingReportingOverflow(lineRangeLocation)
        guard !overflow1, diff >= 0 else { return nil }
        let (column1, overflow2) = diff.addingReportingOverflow(1)
        guard !overflow2, column1 > 0 else { return nil }
        return column1
    }

    private func resolveTargetApplication(bundleId: String, fallback: NSRunningApplication?) -> NSRunningApplication? {
        if let fallback, fallback.bundleIdentifier == bundleId {
            return fallback
        }
        let candidates = NSRunningApplication.runningApplications(withBundleIdentifier: bundleId)
        if let active = candidates.first(where: { $0.isActive }) {
            return active
        }
        return candidates.first
    }

    private func ensureAccessibilityPermission() -> Bool {
        if AXIsProcessTrusted() { return true }
        guard !didPromptAccessibility else { return false }
        let key = "AXTrustedCheckOptionPrompt" as CFString
        let opts: CFDictionary = [key: true] as CFDictionary
        didPromptAccessibility = true
        _ = AXIsProcessTrustedWithOptions(opts)
        return AXIsProcessTrusted()
    }

    private func captureAnchor(app: NSRunningApplication, bundleId: String, ide: IDEKind) -> SourceAnchor? {
        let appElement = AXUIElementCreateApplication(app.processIdentifier)
        let focusedElement = axCopyAXUIElementAttribute(appElement, kAXFocusedUIElementAttribute as CFString)
        let focusedWindow = axCopyAXUIElementAttribute(appElement, kAXFocusedWindowAttribute as CFString)
        let mainWindow = axCopyAXUIElementAttribute(appElement, kAXMainWindowAttribute as CFString)
        let windowList = axCopyAXUIElementArrayAttribute(appElement, kAXWindowsAttribute as CFString) ?? []

        var candidateRoots: [AXUIElement] = []
        if let focusedElement { candidateRoots.append(focusedElement) }
        if let focusedWindow { candidateRoots.append(focusedWindow) }
        if let mainWindow { candidateRoots.append(mainWindow) }
        candidateRoots.append(contentsOf: windowList)

        if ide == .sublime,
           let anchor = captureSublimeSessionAnchor(
            bundleId: bundleId,
            focusedWindow: focusedWindow,
            mainWindow: mainWindow
           ) {
            return anchor
        }

        let filePath = findFilePath(from: candidateRoots, ide: ide)
        guard let filePath else { return nil }

        let editorElement = focusedElement ?? focusedWindow ?? mainWindow ?? candidateRoots.first
        var line0: Int?
        var column1: Int?
        var caretIndex: Int?

        if let editorElement {
            if let rangeValue = axCopyAXValueAttribute(editorElement, kAXSelectedTextRangeAttribute as CFString) {
                var range = CFRange()
                if AXValueGetType(rangeValue) == .cfRange,
                   AXValueGetValue(rangeValue, .cfRange, &range) {
                    caretIndex = Self.sanitizeAXIndex(range.location)
                }
            }

            if let insertionLine = axCopyAttribute(editorElement, kAXInsertionPointLineNumberAttribute as CFString) as? NSNumber {
                line0 = Self.sanitizeAXLine0(insertionLine.intValue)
            }

            if line0 == nil, let caretIndex {
                if let lineNumber = axCopyParameterizedAttribute(
                    editorElement,
                    kAXLineForIndexParameterizedAttribute as CFString,
                    NSNumber(value: caretIndex)
                ) as? NSNumber {
                    line0 = Self.sanitizeAXLine0(lineNumber.intValue)
                }
            }

            if let line0, let caretIndex {
                if let lineRangeValue = axCopyParameterizedAXValue(
                    editorElement,
                    kAXRangeForLineParameterizedAttribute as CFString,
                    NSNumber(value: line0)
                ) {
                    var lineRange = CFRange()
                    if AXValueGetType(lineRangeValue) == .cfRange,
                       AXValueGetValue(lineRangeValue, .cfRange, &lineRange) {
                        column1 = Self.safeColumn1(
                            caretIndex: caretIndex,
                            lineRangeLocation: lineRange.location
                        )
                    }
                }
            }
        }

        let line1 = Self.safeLine1(from: line0)

        return SourceAnchor(
            ide: ide,
            filePath: filePath,
            line: line1,
            column: column1,
            sourceBundleId: bundleId,
            captureMethod: "ax",
            capturedAt: Int64(Date().timeIntervalSince1970),
            openHint: nil
        )
    }

    private func extractFilePath(from element: AXUIElement?) -> String? {
        guard var element else { return nil }
        var depth = 0
        while depth < 6 {
            if let path = extractFilePathCandidate(from: element) {
                return path
            }
            guard let parent = axCopyAXUIElementAttribute(element, kAXParentAttribute as CFString) else {
                break
            }
            element = parent
            depth += 1
        }
        return nil
    }

    private func findFilePath(from elements: [AXUIElement], ide: IDEKind) -> String? {
        guard !elements.isEmpty else { return nil }
        for element in elements {
            if let path = extractFilePath(from: element) {
                return path
            }
        }
        let budget = searchBudget(for: ide)
        for element in elements {
            if let path = searchFilePath(in: element, maxDepth: budget.maxDepth, maxNodes: budget.maxNodes) {
                return path
            }
        }
        return nil
    }

    private func searchBudget(for ide: IDEKind) -> (maxDepth: Int, maxNodes: Int) {
        switch ide {
        case .vscode:
            return (maxDepth: 8, maxNodes: 2000)
        case .sublime:
            return (maxDepth: 6, maxNodes: 800)
        case .zed:
            return (maxDepth: 6, maxNodes: 800)
        case .xcode, .jetbrains:
            return (maxDepth: 4, maxNodes: 200)
        }
    }

    private func searchFilePath(in root: AXUIElement, maxDepth: Int, maxNodes: Int) -> String? {
        // Index-based BFS avoids the O(n) array shifting of `removeFirst()`.
        var queue: [(AXUIElement, Int)] = [(root, 0)]
        var index = 0
        var visited = 0

        while index < queue.count && visited < maxNodes {
            let (element, depth) = queue[index]
            index += 1
            visited += 1

            if let path = extractFilePathCandidate(from: element) {
                return path
            }

            guard depth < maxDepth else { continue }
            let children = axCopyChildElements(from: element)
            if !children.isEmpty {
                for child in children {
                    queue.append((child, depth + 1))
                }
            }
        }
        return nil
    }

    private func extractFilePathCandidate(from element: AXUIElement) -> String? {
        for attribute in fileHintAttributes {
            if let value = axCopyAttribute(element, attribute),
               let path = filePathIfExists(normalizeDocValue(value)) {
                return path
            }
        }

        if let proxy = axCopyAXUIElementAttribute(element, kAXProxyAttribute as CFString) {
            for attribute in fileHintAttributes {
                if let value = axCopyAttribute(proxy, attribute),
                   let path = filePathIfExists(normalizeDocValue(value)) {
                    return path
                }
            }
        }

        if let title = axCopyAttribute(element, kAXTitleAttribute as CFString) as? String,
           let path = extractAbsolutePathFromTitle(title) {
            return path
        }
        if let value = axCopyAttribute(element, kAXValueAttribute as CFString) as? String,
           let path = extractAbsolutePathFromTitle(value) {
            return path
        }

        return nil
    }

    private func normalizeDocValue(_ value: Any) -> String? {
        if let stringValue = value as? String {
            return normalizeDocStringLenient(stringValue)
        }
        if let urlValue = value as? URL {
            if urlValue.isFileURL { return urlValue.path }
            return normalizeDocStringLenient(urlValue.absoluteString)
        }
        if let urlValue = value as? NSURL {
            if urlValue.isFileURL { return urlValue.path }
            return normalizeDocStringLenient(urlValue.absoluteString ?? "")
        }
        return nil
    }

    private func normalizeDocStringLenient(_ doc: String) -> String? {
        let trimmed = doc.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("file://") {
            if let url = URL(string: trimmed) { return url.path }
            let stripped = trimmed.replacingOccurrences(of: "file://", with: "")
            if stripped.hasPrefix("/") { return stripped }
            return nil
        }
        if trimmed.hasPrefix("/") {
            return trimmed
        }
        return nil
    }

    private func extractAbsolutePathFromTitle(_ text: String) -> String? {
        let trimSet = CharacterSet(charactersIn: "\"'()[]{}<>.,;")
        let tokens = text.components(separatedBy: .whitespacesAndNewlines)
        for token in tokens {
            let candidate = token.trimmingCharacters(in: trimSet)
            guard !candidate.isEmpty else { continue }
            if candidate.hasPrefix("file://") {
                if let path = filePathIfExists(normalizeDocStringLenient(candidate)) {
                    return path
                }
            } else if candidate.hasPrefix("/") {
                if let path = filePathIfExists(candidate) {
                    return path
                }
            }
        }
        return nil
    }

    func filePathIfExists(_ path: String?) -> String? {
        guard let path else { return nil }
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleaned = stripLineColumnSuffix(trimmed)
        guard !cleaned.isEmpty, cleaned != "/" else { return nil }
        var isDirectory = ObjCBool(false)
        guard FileManager.default.fileExists(atPath: cleaned, isDirectory: &isDirectory) else {
            return nil
        }
        return isDirectory.boolValue ? nil : cleaned
    }

    private func stripLineColumnSuffix(_ path: String) -> String {
        var cleaned = path
        for _ in 0..<2 {
            guard let colonIndex = cleaned.lastIndex(of: ":") else { break }
            let suffix = cleaned[cleaned.index(after: colonIndex)...]
            guard !suffix.isEmpty, suffix.allSatisfy({ $0.isNumber }) else { break }
            cleaned = String(cleaned[..<colonIndex])
        }
        return cleaned
    }

    private func pasteboardSourceBundleId(_ pasteboard: NSPasteboard) -> String? {
        guard let items = pasteboard.pasteboardItems else { return nil }
        for item in items {
            if let source = item.string(forType: sourceType) {
                return source
            }
        }
        return nil
    }

    func axCopyAttribute(_ element: AXUIElement, _ attribute: CFString) -> CFTypeRef? {
        var value: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(element, attribute, &value)
        return result == .success ? value : nil
    }

    private func axCopyParameterizedAttribute(_ element: AXUIElement, _ attribute: CFString, _ param: CFTypeRef) -> CFTypeRef? {
        var value: CFTypeRef?
        let result = AXUIElementCopyParameterizedAttributeValue(element, attribute, param, &value)
        return result == .success ? value : nil
    }

    private func axCopyAXUIElementAttribute(_ element: AXUIElement, _ attribute: CFString) -> AXUIElement? {
        guard let value = axCopyAttribute(element, attribute),
              CFGetTypeID(value) == AXUIElementGetTypeID() else {
            return nil
        }
        return unsafeDowncast(value, to: AXUIElement.self)
    }

    private func axCopyAXUIElementArrayAttribute(_ element: AXUIElement, _ attribute: CFString) -> [AXUIElement]? {
        guard let value = axCopyAttribute(element, attribute),
              CFGetTypeID(value) == CFArrayGetTypeID() else {
            return nil
        }
        let array = unsafeDowncast(value, to: CFArray.self)
        let count = CFArrayGetCount(array)
        guard count > 0 else { return [] }
        var results: [AXUIElement] = []
        results.reserveCapacity(count)
        for index in 0..<count {
            let item = CFArrayGetValueAtIndex(array, index)
            let value = unsafeBitCast(item, to: CFTypeRef.self)
            guard CFGetTypeID(value) == AXUIElementGetTypeID() else { continue }
            let element = unsafeDowncast(value, to: AXUIElement.self)
            results.append(element)
        }
        return results
    }

    private func axCopyChildElements(from element: AXUIElement) -> [AXUIElement] {
        if let children = axCopyAXUIElementArrayAttribute(element, childrenInNavigationOrderAttribute) {
            return children
        }
        if let children = axCopyAXUIElementArrayAttribute(element, kAXChildrenAttribute as CFString) {
            return children
        }
        if let children = axCopyAXUIElementArrayAttribute(element, kAXContentsAttribute as CFString) {
            return children
        }
        return []
    }

    private func axCopyAXValueAttribute(_ element: AXUIElement, _ attribute: CFString) -> AXValue? {
        guard let value = axCopyAttribute(element, attribute),
              CFGetTypeID(value) == AXValueGetTypeID() else {
            return nil
        }
        return unsafeDowncast(value, to: AXValue.self)
    }

    private func axCopyParameterizedAXValue(_ element: AXUIElement, _ attribute: CFString, _ param: CFTypeRef) -> AXValue? {
        guard let value = axCopyParameterizedAttribute(element, attribute, param),
              CFGetTypeID(value) == AXValueGetTypeID() else {
            return nil
        }
        return unsafeDowncast(value, to: AXValue.self)
    }
}
