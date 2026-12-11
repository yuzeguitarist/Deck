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

    private static let titleTrimSet = CharacterSet(charactersIn: "\"'()[]{}<>.,;")
    private nonisolated static let offMainChildrenInNavigationOrderAttributeName = "AXChildrenInNavigationOrder"
    private nonisolated static let offMainFileHintAttributeNames: [String] = [
        kAXDocumentAttribute,
        kAXFilenameAttribute,
        kAXURLAttribute
    ]
    private nonisolated static let offMainTitleTrimSet = CharacterSet(charactersIn: "\"'()[]{}<>.,;")

    static func resolveIDE(
        sourceBundleId: String?,
        fallbackAppBundleId: String?
    ) -> (bundleId: String, ide: IDEKind)? {
        guard let rawBundleId = sourceBundleId ?? fallbackAppBundleId else { return nil }
        let bundleId = IDEKind.normalizeBundleId(rawBundleId)
        guard let ide = IDEKind(bundleId: bundleId) else { return nil }
        return (bundleId, ide)
    }

    /// Runs Accessibility (AXUIElement) IDE anchor capture off `@MainActor` so cross-process
    /// AX Mach IPCs never stall the main thread during clipboard capture.
    nonisolated static func captureAXAnchorOffMain(
        pid: pid_t,
        bundleId: String,
        ide: IDEKind
    ) -> SourceAnchor? {
        guard AXIsProcessTrusted() else { return nil }
        let appElement = AXUIElementCreateApplication(pid)
        let focusedElement = offMainCopyAXElement(appElement, kAXFocusedUIElementAttribute as CFString)
        let focusedWindow = offMainCopyAXElement(appElement, kAXFocusedWindowAttribute as CFString)

        // Probe focused element and focused window first before querying mainWindow / all windows.
        var filePath = offMainExtractFilePath(from: focusedElement)
            ?? offMainExtractFilePath(from: focusedWindow)

        var mainWindow: AXUIElement?
        if filePath == nil {
            mainWindow = offMainCopyAXElement(appElement, kAXMainWindowAttribute as CFString)
            filePath = offMainExtractFilePath(from: mainWindow)
        }

        if filePath == nil {
            let budget = offMainSearchBudget(for: ide)
            let primaryRoots = [focusedElement, focusedWindow, mainWindow].compactMap { $0 }
            for root in primaryRoots {
                if let found = offMainSearchFilePath(in: root, maxDepth: budget.maxDepth, maxNodes: budget.maxNodes) {
                    filePath = found
                    break
                }
            }
            if filePath == nil,
               let windowList = offMainCopyAXElementArray(appElement, kAXWindowsAttribute as CFString),
               !windowList.isEmpty {
                for window in windowList.prefix(3) {
                    if let found = offMainExtractFilePath(from: window) {
                        filePath = found
                        break
                    }
                }
            }
        }

        guard let filePath else { return nil }

        let editorElement = focusedElement ?? focusedWindow ?? mainWindow
        var line0: Int?
        var column1: Int?
        var caretIndex: Int?

        if let editorElement {
            if let rangeValue = offMainCopyAXValue(editorElement, kAXSelectedTextRangeAttribute as CFString) {
                var range = CFRange()
                if AXValueGetType(rangeValue) == .cfRange,
                   AXValueGetValue(rangeValue, .cfRange, &range) {
                    caretIndex = sanitizeAXIndex(range.location)
                }
            }
            if let insertionLine = offMainCopyAttribute(editorElement, kAXInsertionPointLineNumberAttribute as CFString) as? NSNumber {
                line0 = sanitizeAXLine0(insertionLine.intValue)
            }
            if line0 == nil, let caretIndex,
               let lineNumber = offMainCopyParameterizedAttribute(
                   editorElement,
                   kAXLineForIndexParameterizedAttribute as CFString,
                   NSNumber(value: caretIndex)
               ) as? NSNumber {
                line0 = sanitizeAXLine0(lineNumber.intValue)
            }
            if let line0, let caretIndex,
               let lineRangeValue = offMainCopyParameterizedAXValue(
                   editorElement,
                   kAXRangeForLineParameterizedAttribute as CFString,
                   NSNumber(value: line0)
               ) {
                var lineRange = CFRange()
                if AXValueGetType(lineRangeValue) == .cfRange,
                   AXValueGetValue(lineRangeValue, .cfRange, &lineRange) {
                    column1 = safeColumn1(caretIndex: caretIndex, lineRangeLocation: lineRange.location)
                }
            }
        }

        return SourceAnchor(
            ide: ide,
            filePath: filePath,
            line: safeLine1(from: line0),
            column: column1,
            sourceBundleId: bundleId,
            captureMethod: "ax",
            capturedAt: Int64(Date().timeIntervalSince1970),
            openHint: nil
        )
    }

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

    nonisolated static func sanitizeAXLine0(_ value: Int?) -> Int? {
        guard let value else { return nil }
        if value == NSNotFound { return nil }
        if value < 0 { return nil }
        return value
    }

    nonisolated static func sanitizeAXIndex(_ value: Int?) -> Int? {
        guard let value else { return nil }
        if value == NSNotFound { return nil }
        if value < 0 { return nil }
        return value
    }

    nonisolated static func safeLine1(from line0: Int?) -> Int? {
        guard let line0 = sanitizeAXLine0(line0) else { return nil }
        let (line1, overflow) = line0.addingReportingOverflow(1)
        guard !overflow, line1 > 0 else { return nil }
        return line1
    }

    nonisolated static func safeColumn1(caretIndex: Int?, lineRangeLocation: Int?) -> Int? {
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

        if ide == .sublime,
           let anchor = captureSublimeSessionAnchor(
            bundleId: bundleId,
            focusedWindow: focusedWindow,
            mainWindow: mainWindow
           ) {
            return anchor
        }

        var candidateRoots: [AXUIElement] = []
        if let focusedElement { candidateRoots.append(focusedElement) }
        if let focusedWindow { candidateRoots.append(focusedWindow) }
        if let mainWindow { candidateRoots.append(mainWindow) }

        var filePath = findFilePath(from: candidateRoots, ide: ide)
        if filePath == nil,
           let windowList = axCopyAXUIElementArrayAttribute(appElement, kAXWindowsAttribute as CFString),
           !windowList.isEmpty {
            filePath = findFilePath(from: Array(windowList.prefix(3)), ide: ide)
        }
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
        Self.offMainSearchBudget(for: ide)
    }

    private nonisolated static func offMainSearchBudget(for ide: IDEKind) -> (maxDepth: Int, maxNodes: Int) {
        switch ide {
        case .vscode:
            return (maxDepth: 6, maxNodes: 120)
        case .sublime:
            return (maxDepth: 5, maxNodes: 100)
        case .zed:
            return (maxDepth: 5, maxNodes: 100)
        case .xcode, .jetbrains:
            return (maxDepth: 4, maxNodes: 80)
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
        let tokens = text.components(separatedBy: .whitespacesAndNewlines)
        for token in tokens {
            let candidate = token.trimmingCharacters(in: Self.titleTrimSet)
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

    // MARK: - Off-Main AX Helpers

    private nonisolated static func offMainExtractFilePath(from element: AXUIElement?) -> String? {
        guard var current = element else { return nil }
        var depth = 0
        while depth < 6 {
            if let path = offMainExtractFilePathCandidate(from: current) {
                return path
            }
            guard let parent = offMainCopyAXElement(current, kAXParentAttribute as CFString) else { break }
            current = parent
            depth += 1
        }
        return nil
    }

    private nonisolated static func offMainSearchFilePath(
        in root: AXUIElement,
        maxDepth: Int,
        maxNodes: Int
    ) -> String? {
        var queue: [(AXUIElement, Int)] = [(root, 0)]
        var index = 0
        var visited = 0

        while index < queue.count && visited < maxNodes {
            let (element, depth) = queue[index]
            index += 1
            visited += 1

            if let path = offMainExtractFilePathCandidate(from: element) {
                return path
            }

            guard depth < maxDepth else { continue }
            let children = offMainCopyChildElements(from: element)
            if !children.isEmpty {
                for child in children {
                    queue.append((child, depth + 1))
                }
            }
        }
        return nil
    }

    private nonisolated static func offMainExtractFilePathCandidate(from element: AXUIElement) -> String? {
        for attributeName in offMainFileHintAttributeNames {
            if let value = offMainCopyAttribute(element, attributeName as CFString),
               let path = offMainFilePathIfExists(offMainNormalizeDocValue(value)) {
                return path
            }
        }

        if let proxy = offMainCopyAXElement(element, kAXProxyAttribute as CFString) {
            for attributeName in offMainFileHintAttributeNames {
                if let value = offMainCopyAttribute(proxy, attributeName as CFString),
                   let path = offMainFilePathIfExists(offMainNormalizeDocValue(value)) {
                    return path
                }
            }
        }

        if let title = offMainCopyAttribute(element, kAXTitleAttribute as CFString) as? String,
           let path = offMainExtractAbsolutePathFromTitle(title) {
            return path
        }
        if let value = offMainCopyAttribute(element, kAXValueAttribute as CFString) as? String,
           let path = offMainExtractAbsolutePathFromTitle(value) {
            return path
        }
        return nil
    }

    private nonisolated static func offMainNormalizeDocValue(_ value: Any) -> String? {
        if let stringValue = value as? String {
            return offMainNormalizeDocString(stringValue)
        }
        if let urlValue = value as? URL {
            return urlValue.isFileURL ? urlValue.path : offMainNormalizeDocString(urlValue.absoluteString)
        }
        if let urlValue = value as? NSURL {
            return urlValue.isFileURL ? urlValue.path : offMainNormalizeDocString(urlValue.absoluteString ?? "")
        }
        return nil
    }

    private nonisolated static func offMainNormalizeDocString(_ doc: String) -> String? {
        let trimmed = doc.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("file://") {
            if let url = URL(string: trimmed) { return url.path }
            let stripped = trimmed.replacingOccurrences(of: "file://", with: "")
            return stripped.hasPrefix("/") ? stripped : nil
        }
        return trimmed.hasPrefix("/") ? trimmed : nil
    }

    private nonisolated static func offMainExtractAbsolutePathFromTitle(_ text: String) -> String? {
        for token in text.components(separatedBy: .whitespacesAndNewlines) {
            let candidate = token.trimmingCharacters(in: offMainTitleTrimSet)
            guard !candidate.isEmpty else { continue }
            if candidate.hasPrefix("file://") {
                if let path = offMainFilePathIfExists(offMainNormalizeDocString(candidate)) { return path }
            } else if candidate.hasPrefix("/") {
                if let path = offMainFilePathIfExists(candidate) { return path }
            }
        }
        return nil
    }

    private nonisolated static func offMainFilePathIfExists(_ path: String?) -> String? {
        guard let path else { return nil }
        var cleaned = path.trimmingCharacters(in: .whitespacesAndNewlines)
        for _ in 0..<2 {
            guard let colonIndex = cleaned.lastIndex(of: ":") else { break }
            let suffix = cleaned[cleaned.index(after: colonIndex)...]
            guard !suffix.isEmpty, suffix.allSatisfy({ $0.isNumber }) else { break }
            cleaned = String(cleaned[..<colonIndex])
        }
        guard !cleaned.isEmpty, cleaned != "/" else { return nil }
        var isDirectory = ObjCBool(false)
        guard FileManager.default.fileExists(atPath: cleaned, isDirectory: &isDirectory) else { return nil }
        return isDirectory.boolValue ? nil : cleaned
    }

    private nonisolated static func offMainCopyAttribute(_ element: AXUIElement, _ attribute: CFString) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, attribute, &value) == .success ? value : nil
    }

    private nonisolated static func offMainCopyParameterizedAttribute(_ element: AXUIElement, _ attribute: CFString, _ param: CFTypeRef) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyParameterizedAttributeValue(element, attribute, param, &value) == .success ? value : nil
    }

    private nonisolated static func offMainCopyAXElement(_ element: AXUIElement, _ attribute: CFString) -> AXUIElement? {
        guard let value = offMainCopyAttribute(element, attribute),
              CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return unsafeDowncast(value, to: AXUIElement.self)
    }

    private nonisolated static func offMainCopyAXElementArray(_ element: AXUIElement, _ attribute: CFString) -> [AXUIElement]? {
        guard let value = offMainCopyAttribute(element, attribute),
              CFGetTypeID(value) == CFArrayGetTypeID() else { return nil }
        let array = unsafeDowncast(value, to: CFArray.self)
        let count = CFArrayGetCount(array)
        guard count > 0 else { return [] }
        var results: [AXUIElement] = []
        results.reserveCapacity(count)
        for index in 0..<count {
            let item = CFArrayGetValueAtIndex(array, index)
            let cfValue = unsafeBitCast(item, to: CFTypeRef.self)
            guard CFGetTypeID(cfValue) == AXUIElementGetTypeID() else { continue }
            results.append(unsafeDowncast(cfValue, to: AXUIElement.self))
        }
        return results
    }

    private nonisolated static func offMainCopyChildElements(from element: AXUIElement) -> [AXUIElement] {
        if let children = offMainCopyAXElementArray(element, offMainChildrenInNavigationOrderAttributeName as CFString) { return children }
        if let children = offMainCopyAXElementArray(element, kAXChildrenAttribute as CFString) { return children }
        if let children = offMainCopyAXElementArray(element, kAXContentsAttribute as CFString) { return children }
        return []
    }

    private nonisolated static func offMainCopyAXValue(_ element: AXUIElement, _ attribute: CFString) -> AXValue? {
        guard let value = offMainCopyAttribute(element, attribute),
              CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        return unsafeDowncast(value, to: AXValue.self)
    }

    private nonisolated static func offMainCopyParameterizedAXValue(_ element: AXUIElement, _ attribute: CFString, _ param: CFTypeRef) -> AXValue? {
        guard let value = offMainCopyParameterizedAttribute(element, attribute, param),
              CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        return unsafeDowncast(value, to: AXValue.self)
    }
}
