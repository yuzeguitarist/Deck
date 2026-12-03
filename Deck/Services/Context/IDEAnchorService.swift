// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// IDE context capture and deep linking

import AppKit
import ApplicationServices

private nonisolated final class IDEDataCaptureBox: @unchecked Sendable {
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
    private let zedMetadataType = NSPasteboard.PasteboardType("zed-metadata")
    private var didPromptAccessibility = false
    private var cachedCLIPaths: [String: String] = [:]
    private var checkedCLICommands: Set<String> = []
    private static let maxZedMetadataBytes = 1 * 1024 * 1024
    private static let maxSublimeSessionBytes = 4 * 1024 * 1024
    private static let maxSublimeLineScanBytes = 16 * 1024 * 1024

    private struct VSCodeOpenSpec {
        let cliCommand: String?
        let urlScheme: String?
    }

    private static let vscodeOpenSpecs: [String: VSCodeOpenSpec] = [
        "com.microsoft.VSCode": VSCodeOpenSpec(cliCommand: "code", urlScheme: "vscode"),
        "com.microsoft.VSCodeInsiders": VSCodeOpenSpec(cliCommand: "code-insiders", urlScheme: "vscode-insiders"),
        "com.todesktop.230313mzl4w4u92": VSCodeOpenSpec(cliCommand: "cursor", urlScheme: "cursor"),
        "com.anysphere.cursor": VSCodeOpenSpec(cliCommand: "cursor", urlScheme: "cursor"),
        "com.cursor.Cursor": VSCodeOpenSpec(cliCommand: "cursor", urlScheme: "cursor"),
        "com.exafunction.windsurf": VSCodeOpenSpec(cliCommand: "windsurf", urlScheme: "windsurf")
    ]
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

    private func captureSublimeSessionAnchor(
        bundleId: String,
        focusedWindow: AXUIElement?,
        mainWindow: AXUIElement?
    ) -> SourceAnchor? {
        let focusedWindowTitle = sublimeWindowTitle(from: focusedWindow)
            ?? sublimeWindowTitle(from: mainWindow)

        guard let location = Self.loadSublimeSelectedLocation(focusedWindowTitle: focusedWindowTitle),
              let filePath = filePathIfExists(location.filePath) else {
            return nil
        }

        let lineColumn = Self.sublimeLineColumn(filePath: filePath, textPoint: location.textPoint)

        return SourceAnchor(
            ide: .sublime,
            filePath: filePath,
            line: lineColumn?.line,
            column: lineColumn?.column,
            sourceBundleId: bundleId,
            captureMethod: location.windowTitleMatched ? "sublime_session_ax_title" : "sublime_session",
            capturedAt: Int64(Date().timeIntervalSince1970),
            openHint: nil
        )
    }

    private func captureZedPasteboardAnchor(pasteboard: NSPasteboard, bundleId: String) -> SourceAnchor? {
        guard let metadata = zedMetadataString(from: pasteboard),
              let location = Self.parseZedClipboardLocation(metadataString: metadata),
              let filePath = filePathIfExists(location.filePath) else {
            return nil
        }

        return SourceAnchor(
            ide: .zed,
            filePath: filePath,
            line: location.line,
            column: nil,
            sourceBundleId: bundleId,
            captureMethod: "zed_metadata",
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

    private func filePathIfExists(_ path: String?) -> String? {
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

    // MARK: - Zed clipboard metadata capture

    struct ZedClipboardLocation: Equatable {
        let filePath: String
        let line: Int?
    }

    private struct ZedClipboardSelection: Decodable {
        let filePath: String?
        let lineRange: ZedLineRange?

        private enum CodingKeys: String, CodingKey {
            case filePath = "file_path"
            case lineRange = "line_range"
        }
    }

    private struct ZedLineRange: Decodable {
        let start: Int
        let end: Int?

        private enum CodingKeys: String, CodingKey {
            case start
            case end
        }

        init(from decoder: Decoder) throws {
            if let keyed = try? decoder.container(keyedBy: CodingKeys.self) {
                start = try keyed.decode(Int.self, forKey: .start)
                end = try keyed.decodeIfPresent(Int.self, forKey: .end)
                return
            }

            var unkeyed = try decoder.unkeyedContainer()
            start = try unkeyed.decode(Int.self)
            end = try? unkeyed.decode(Int.self)
        }
    }

    static func parseZedClipboardLocation(metadataString: String?) -> ZedClipboardLocation? {
        guard let metadataString,
              let data = metadataString.data(using: .utf8) else {
            return nil
        }

        let decoder = JSONDecoder()
        let selections: [ZedClipboardSelection]
        if let decoded = try? decoder.decode([ZedClipboardSelection].self, from: data) {
            selections = decoded
        } else if let decoded = try? decoder.decode(ZedClipboardSelection.self, from: data) {
            selections = [decoded]
        } else {
            return nil
        }

        for selection in selections {
            guard let filePath = selection.filePath?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !filePath.isEmpty else {
                continue
            }

            let line = selection.lineRange.flatMap { range -> Int? in
                guard range.start >= 0 else { return nil }
                let (line1, overflow) = range.start.addingReportingOverflow(1)
                guard !overflow, line1 > 0 else { return nil }
                return line1
            }

            return ZedClipboardLocation(filePath: filePath, line: line)
        }

        return nil
    }

    private func zedMetadataString(from pasteboard: NSPasteboard) -> String? {
        guard let items = pasteboard.pasteboardItems else { return nil }

        for item in items {
            if let metadata = item.string(forType: zedMetadataType),
               metadata.utf8.count <= Self.maxZedMetadataBytes {
                return metadata
            }

            guard let data = item.data(forType: zedMetadataType),
                  data.count <= Self.maxZedMetadataBytes else {
                continue
            }

            if let metadata = String(data: data, encoding: .utf8) {
                return metadata
            }
        }

        return nil
    }

    // MARK: - Sublime Text session capture

    struct SublimeSessionLocation: Equatable {
        let filePath: String
        let textPoint: Int?
        let windowTitleMatched: Bool
    }

    private struct SublimeSession: Decodable {
        let windows: [SublimeSessionWindow]
    }

    private struct SublimeSessionWindow: Decodable {
        let selectedGroup: Int?
        let groups: [SublimeSessionGroup]

        private enum CodingKeys: String, CodingKey {
            case selectedGroup = "selected_group"
            case groups
        }
    }

    private struct SublimeSessionGroup: Decodable {
        let sheets: [SublimeSessionSheet]
    }

    private struct SublimeSessionSheet: Decodable {
        let file: String?
        let selected: Bool?
        let settings: SublimeSessionSheetSettings?
    }

    private struct SublimeSessionSheetSettings: Decodable {
        let selection: [[Int]]?
    }

    static func parseSublimeSessionLocation(
        data: Data,
        focusedWindowTitle: String?
    ) -> SublimeSessionLocation? {
        guard let session = try? JSONDecoder().decode(SublimeSession.self, from: data) else {
            return nil
        }

        var fallback: SublimeSessionLocation?

        for window in session.windows {
            let selectedGroupIndex = window.selectedGroup ?? 0
            guard window.groups.indices.contains(selectedGroupIndex) else {
                continue
            }

            let selectedGroup = window.groups[selectedGroupIndex]
            let selectedSheets = selectedGroup.sheets.filter { $0.selected == true }
            let sheets = selectedSheets.isEmpty ? selectedGroup.sheets : selectedSheets

            for sheet in sheets {
                guard let rawFile = sheet.file?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !rawFile.isEmpty else {
                    continue
                }

                let textPoint = Self.primarySublimeTextPoint(from: sheet.settings?.selection)
                let titleMatched = Self.sublimeWindowTitle(focusedWindowTitle, matches: rawFile)
                let location = SublimeSessionLocation(
                    filePath: rawFile,
                    textPoint: textPoint,
                    windowTitleMatched: titleMatched
                )

                if titleMatched {
                    return location
                }

                fallback = location
            }
        }

        return fallback
    }

    static func lineColumnForSublimeTextPoint(_ textPoint: Int, in contents: String) -> (line: Int, column: Int)? {
        guard textPoint >= 0 else { return nil }

        var line = 1
        var column = 1
        var consumed = 0
        var previousWasCarriageReturn = false

        for scalar in contents.unicodeScalars {
            guard consumed < textPoint else { break }
            consumed += 1

            if scalar == "\n" {
                if previousWasCarriageReturn {
                    previousWasCarriageReturn = false
                    continue
                }
                line += 1
                column = 1
            } else if scalar == "\r" {
                line += 1
                column = 1
                previousWasCarriageReturn = true
            } else {
                column += 1
                previousWasCarriageReturn = false
            }
        }

        guard consumed == textPoint else { return nil }
        return (line, column)
    }

    private static func primarySublimeTextPoint(from selection: [[Int]]?) -> Int? {
        guard let firstSelection = selection?.first,
              let anchor = firstSelection.first else {
            return nil
        }

        let active = firstSelection.count > 1 ? firstSelection[1] : anchor
        return max(0, min(anchor, active))
    }

    private static func sublimeWindowTitle(_ title: String?, matches filePath: String) -> Bool {
        guard let title = title?.trimmingCharacters(in: .whitespacesAndNewlines),
              !title.isEmpty else {
            return false
        }

        let fileURL = URL(fileURLWithPath: filePath)
        let fileName = fileURL.lastPathComponent
        guard !fileName.isEmpty else { return false }

        if title == fileName || title == filePath {
            return true
        }

        let lowerTitle = title.lowercased()
        return lowerTitle.contains(fileName.lowercased())
            || lowerTitle.contains(filePath.lowercased())
    }

    private func sublimeWindowTitle(from element: AXUIElement?) -> String? {
        guard let element else { return nil }
        return axCopyAttribute(element, kAXTitleAttribute as CFString) as? String
    }

    private static func loadSublimeSelectedLocation(focusedWindowTitle: String?) -> SublimeSessionLocation? {
        for url in sublimeSessionFileURLs() {
            guard let data = boundedDataContents(
                of: url,
                maxBytes: maxSublimeSessionBytes
            ) else {
                continue
            }
            if let location = parseSublimeSessionLocation(
                data: data,
                focusedWindowTitle: focusedWindowTitle
            ) {
                return location
            }
        }
        return nil
    }

    private static func sublimeSessionFileURLs() -> [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let roots = [
            home.appendingPathComponent("Library/Application Support/Sublime Text/Local"),
            home.appendingPathComponent("Library/Application Support/Sublime Text 3/Local")
        ]
        let fileNames = [
            "Auto Save Session.sublime_session",
            "Session.sublime_session"
        ]

        return roots.flatMap { root in
            fileNames.map { root.appendingPathComponent($0) }
        }
    }

    private static func sublimeLineColumn(filePath: String, textPoint: Int?) -> (line: Int, column: Int)? {
        guard let textPoint else { return nil }
        let fileURL = URL(fileURLWithPath: filePath)
        guard let data = boundedDataContents(of: fileURL, maxBytes: maxSublimeLineScanBytes),
              let contents = String(data: data, encoding: .utf8) else {
            return nil
        }
        return lineColumnForSublimeTextPoint(textPoint, in: contents)
    }

    private static func boundedDataContents(of url: URL, maxBytes: Int) -> Data? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let fileSize = attributes[.size] as? NSNumber,
              fileSize.intValue <= maxBytes else {
            return nil
        }
        return try? Data(contentsOf: url, options: [.mappedIfSafe])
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

    private func axCopyAttribute(_ element: AXUIElement, _ attribute: CFString) -> CFTypeRef? {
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

    // MARK: - Open

    private func openInVSCode(_ anchor: SourceAnchor) {
        let target = fileTarget(for: anchor)
        let spec = vscodeOpenSpec(for: anchor.sourceBundleId)
        if let cliCommand = spec.cliCommand, cliPath(for: cliCommand) != nil {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            process.arguments = [cliCommand, "-g", target]
            try? process.run()
            return
        }

        if let scheme = spec.urlScheme {
            let encodedPath = anchor.filePath.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? anchor.filePath
            var urlString = "\(scheme)://file/\(encodedPath)"
            if let line = anchor.line {
                urlString += ":\(line)"
                if let column = anchor.column {
                    urlString += ":\(column)"
                }
            }
            if let url = URL(string: urlString), NSWorkspace.shared.open(url) {
                return
            }
        }

        openFileWithBundleId(anchor)
    }

    private func openInXcode(_ anchor: SourceAnchor) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xed")
        if let line = anchor.line {
            process.arguments = ["-l", "\(line)", anchor.filePath]
        } else {
            process.arguments = [anchor.filePath]
        }
        try? process.run()
    }

    private func openInJetBrains(_ anchor: SourceAnchor) {
        let port = anchor.openHint?.jetbrainsPort ?? 63342
        let encodedPath = anchor.filePath.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? anchor.filePath
        var urlString = "http://localhost:\(port)/api/file/\(encodedPath)"
        if let line = anchor.line {
            urlString += ":\(line)"
        }
        if let url = URL(string: urlString), NSWorkspace.shared.open(url) {
            return
        }

        openFileWithBundleId(anchor)
    }

    private func openInSublime(_ anchor: SourceAnchor) {
        let target = fileTarget(for: anchor)

        if let cliURL = sublimeCLIURL(for: anchor.sourceBundleId) {
            let process = Process()
            process.executableURL = cliURL
            process.arguments = [target]
            try? process.run()
            return
        }

        if cliPath(for: "subl") != nil {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            process.arguments = ["subl", target]
            try? process.run()
            return
        }

        openFileWithBundleId(anchor)
    }

    private func openInZed(_ anchor: SourceAnchor) {
        let target = fileTarget(for: anchor)

        if let cliURL = zedCLIURL(for: anchor.sourceBundleId) {
            let process = Process()
            process.executableURL = cliURL
            process.arguments = [target]
            try? process.run()
            return
        }

        if cliPath(for: "zed") != nil {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            process.arguments = ["zed", target]
            try? process.run()
            return
        }

        let encodedPath = anchor.filePath.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? anchor.filePath
        var urlString = "zed://file\(encodedPath)"
        if let line = anchor.line {
            urlString += ":\(line)"
            if let column = anchor.column {
                urlString += ":\(column)"
            }
        }
        if let url = URL(string: urlString), NSWorkspace.shared.open(url) {
            return
        }

        openFileWithBundleId(anchor)
    }

    private func openFileWithBundleId(_ anchor: SourceAnchor) {
        let fileURL = URL(fileURLWithPath: anchor.filePath)
        if let bundleId = anchor.sourceBundleId,
           let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId) {
            let config = NSWorkspace.OpenConfiguration()
            NSWorkspace.shared.open([fileURL], withApplicationAt: appURL, configuration: config)
        } else {
            NSWorkspace.shared.open(fileURL)
        }
    }

    private func fileTarget(for anchor: SourceAnchor) -> String {
        guard let line = anchor.line else { return anchor.filePath }
        if let column = anchor.column {
            return "\(anchor.filePath):\(line):\(column)"
        }
        return "\(anchor.filePath):\(line)"
    }

    private func vscodeOpenSpec(for bundleId: String?) -> VSCodeOpenSpec {
        if let bundleId {
            return Self.vscodeOpenSpecs[bundleId] ?? VSCodeOpenSpec(cliCommand: nil, urlScheme: nil)
        }
        return VSCodeOpenSpec(cliCommand: "code", urlScheme: "vscode")
    }

    private func sublimeCLIURL(for bundleId: String?) -> URL? {
        var bundleIds: [String] = []
        for candidate in [
            bundleId,
            "com.sublimetext.4",
            "com.sublimehq.Sublime-Text",
            "com.sublimetext.3",
            "com.sublimetext"
        ].compactMap({ $0 }) {
            guard !bundleIds.contains(candidate) else { continue }
            bundleIds.append(candidate)
        }

        for bundleId in bundleIds {
            guard let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId) else {
                continue
            }
            let cliURL = appURL.appendingPathComponent("Contents/SharedSupport/bin/subl")
            if FileManager.default.isExecutableFile(atPath: cliURL.path) {
                return cliURL
            }
        }

        let commonURL = URL(fileURLWithPath: "/Applications/Sublime Text.app/Contents/SharedSupport/bin/subl")
        return FileManager.default.isExecutableFile(atPath: commonURL.path) ? commonURL : nil
    }

    private func zedCLIURL(for bundleId: String?) -> URL? {
        var bundleIds: [String] = []
        for candidate in [
            bundleId,
            "dev.zed.Zed",
            "dev.zed.Zed-Preview",
            "dev.zed.Zed-Nightly",
            "dev.zed.Zed-Dev"
        ].compactMap({ $0 }) {
            guard !bundleIds.contains(candidate) else { continue }
            bundleIds.append(candidate)
        }

        for bundleId in bundleIds {
            guard let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId) else {
                continue
            }
            for executableName in ["cli", "zed"] {
                let cliURL = appURL.appendingPathComponent("Contents/MacOS/\(executableName)")
                if FileManager.default.isExecutableFile(atPath: cliURL.path) {
                    return cliURL
                }
            }
        }

        let commonURLs = [
            "/Applications/Zed.app/Contents/MacOS/cli",
            "/Applications/Zed Preview.app/Contents/MacOS/cli",
            "/Applications/Zed Nightly.app/Contents/MacOS/cli",
            "/Applications/Zed Dev.app/Contents/MacOS/cli"
        ].map { URL(fileURLWithPath: $0) }

        return commonURLs.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    private func cliPath(for command: String) -> String? {
        if checkedCLICommands.contains(command) {
            return cachedCLIPaths[command]
        }
        checkedCLICommands.insert(command)
        let path = which(command)
        cachedCLIPaths[command] = path
        return path
    }

    private nonisolated func which(_ cmd: String) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/which")
        process.arguments = [cmd]

        let pipe = Pipe()
        process.standardOutput = pipe

        let handle = pipe.fileHandleForReading
        let maxCaptureBytes = 64 * 1024  // which output should be tiny; keep a hard cap anyway
        let captured = IDEDataCaptureBox()

        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            var stored = Data()
            while true {
                let chunk = handle.availableData
                if chunk.isEmpty { break }
                if stored.count < maxCaptureBytes {
                    let remaining = maxCaptureBytes - stored.count
                    if remaining > 0 {
                        stored.append(chunk.prefix(remaining))
                    }
                }
                // Drain to EOF.
            }
            captured.store(stored.isEmpty ? nil : stored)
            group.leave()
        }

        guard (try? process.run()) != nil else {
            try? pipe.fileHandleForWriting.close()
            group.wait()
            try? handle.close()
            return nil
        }
        try? pipe.fileHandleForWriting.close()
        process.waitUntilExit()
        group.wait()
        try? handle.close()

        guard process.terminationStatus == 0 else { return nil }
        let output = captured.load().flatMap { String(data: $0, encoding: .utf8) }?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (output?.isEmpty == false) ? output : nil
    }
}
