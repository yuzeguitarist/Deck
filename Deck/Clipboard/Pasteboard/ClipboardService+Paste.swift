// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import AudioToolbox

extension ClipboardService {
    struct StegoSnapshot: Sendable {
        let itemType: ClipItemType
        let text: String
        let data: Data
        let filePaths: [String]?
    }

    private struct SmartPasteDecision {
        let forcePlainText: Bool
        /// True when the target app needs rich-text sanitizing such as stripping background colors.
        /// Note: even when true, sanitizedData may not be produced if resolvedData is empty or exceeds the size limit.
        let shouldSanitize: Bool
        let sanitizedData: Data?
    }

    private static let plainTextPasteBundleIds: Set<String> = [
        "com.microsoft.word",
        "com.microsoft.excel",
        "com.microsoft.powerpoint"
    ]

    private static let plainTextPasteKeywords: [String] = [
        "word",
        "excel",
        "powerpoint"
    ]

    private static let sanitizeRichTextBundleIds: Set<String> = [
        "com.apple.textedit",
        "com.apple.notes",
        "com.apple.mail",
        "com.apple.pages"
    ]

    private static let sanitizeRichTextKeywords: [String] = [
        "textedit",
        "notes",
        "mail",
        "pages"
    ]

    private func resolveSmartPurePaste(
        for item: ClipboardItem,
        resolvedData: Data?,
        forcePlainText: Bool
    ) -> SmartPasteDecision {
        if forcePlainText {
            return SmartPasteDecision(forcePlainText: true, shouldSanitize: false, sanitizedData: nil)
        }

        guard DeckUserDefaults.smartPurePaste else {
            return SmartPasteDecision(forcePlainText: false, shouldSanitize: false, sanitizedData: nil)
        }

        guard item.itemType == .richText else {
            return SmartPasteDecision(forcePlainText: false, shouldSanitize: false, sanitizedData: nil)
        }

        let target = targetAppInfo()

        if Self.plainTextPasteBundleIds.contains(target.bundleId) ||
            Self.plainTextPasteKeywords.contains(where: { target.name.contains($0) }) {
            return SmartPasteDecision(forcePlainText: true, shouldSanitize: false, sanitizedData: nil)
        }

        if Self.sanitizeRichTextBundleIds.contains(target.bundleId) ||
            Self.sanitizeRichTextKeywords.contains(where: { target.name.contains($0) }) {
            let sanitized: Data?
            if let data = resolvedData {
                sanitized = sanitizeRichTextData(data, type: item.pasteboardType)
            } else {
                sanitized = nil
            }
            return SmartPasteDecision(forcePlainText: false, shouldSanitize: true, sanitizedData: sanitized)
        }

        return SmartPasteDecision(forcePlainText: false, shouldSanitize: false, sanitizedData: nil)
    }

    private func targetAppInfo() -> (bundleId: String, name: String) {
        let frontmost = NSWorkspace.shared.frontmostApplication
        let app: NSRunningApplication?
        if frontmost?.bundleIdentifier == Bundle.main.bundleIdentifier {
            app = MainWindowController.existing?.preApp ?? frontmost
        } else {
            app = frontmost
        }
        let bundleId = app?.bundleIdentifier?.lowercased() ?? ""
        let name = app?.localizedName?.lowercased() ?? ""
        return (bundleId, name)
    }

    private func sanitizeRichTextData(_ data: Data, type: PasteboardType) -> Data? {
        guard data.count <= Const.maxRichTextSanitizeBytes else { return nil }

        let docType: NSAttributedString.DocumentType = (type == .rtfd) ? .rtfd : .rtf
        guard let attr = try? NSMutableAttributedString(
            data: data,
            options: [.documentType: docType],
            documentAttributes: nil
        ) else {
            return nil
        }

        let range = NSRange(location: 0, length: attr.length)
        attr.removeAttribute(.backgroundColor, range: range)
        return try? attr.data(from: range, documentAttributes: [.documentType: docType])
    }

    private struct PasteboardRestoreSnapshotItem {
        enum Value {
            case data(Data)
            case string(String)
        }

        let representations: [(type: NSPasteboard.PasteboardType, value: Value)]
    }

    func playSound() {
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastSoundPlayUptime >= 0.3 else { return }
        lastSoundPlayUptime = now

        ensureCopySoundLoaded()
        if copySoundID != 0 {
            AudioServicesPlaySystemSound(copySoundID)
        }
    }

    private func capturePasteboardSnapshotForRestore(_ pasteboard: NSPasteboard) -> [PasteboardRestoreSnapshotItem] {
        // Content from another device that is not here yet cannot be kept without waiting for that device.
        guard !isWaitingForUniversalClipboard(pasteboard) else { return [] }
        guard let items = pasteboard.pasteboardItems, !items.isEmpty else { return [] }

        let maxTotalBytes = 32 * 1024 * 1024
        let maxPerTypeBytes = 16 * 1024 * 1024
        var remainingBudget = maxTotalBytes

        var snapshot: [PasteboardRestoreSnapshotItem] = []
        snapshot.reserveCapacity(items.count)

        for item in items {
            var representations: [(NSPasteboard.PasteboardType, PasteboardRestoreSnapshotItem.Value)] = []
            for type in item.types {
                if remainingBudget <= 0 { break }

                let value: PasteboardRestoreSnapshotItem.Value
                let byteCount: Int
                if let data = item.data(forType: type) {
                    value = .data(data)
                    byteCount = data.count
                } else if let string = item.string(forType: type) {
                    value = .string(string)
                    byteCount = string.utf8.count
                } else {
                    continue
                }
                guard byteCount <= maxPerTypeBytes, byteCount <= remainingBudget else { continue }
                representations.append((type, value))
                remainingBudget -= byteCount
            }

            if !representations.isEmpty {
                snapshot.append(PasteboardRestoreSnapshotItem(representations: representations))
            }
        }

        return snapshot
    }

    @discardableResult
    private func restorePasteboardSnapshot(_ snapshot: [PasteboardRestoreSnapshotItem], pasteboard: NSPasteboard) -> Bool {
        guard !snapshot.isEmpty else { return false }

        let items: [NSPasteboardItem] = snapshot.map { itemSnapshot in
            let item = NSPasteboardItem()
            for (type, value) in itemSnapshot.representations {
                switch value {
                case .data(let data): item.setData(data, forType: type)
                case .string(let string): item.setString(string, forType: type)
                }
            }
            return item
        }

        pasteboard.clearContents()
        if pasteboard.writeObjects(items) {
            return true
        }

        for itemSnapshot in snapshot {
            for (type, value) in itemSnapshot.representations {
                let fallback: String?
                switch value {
                case .string(let string):
                    fallback = string
                case .data(let data):
                    let item = NSPasteboardItem()
                    guard item.setData(data, forType: type) else { continue }
                    fallback = item.string(forType: type)
                }
                if let fallback {
                    pasteboard.clearContents()
                    return pasteboard.setString(fallback, forType: .string)
                }
            }
        }
        return false
    }
    
    @discardableResult
    func paste(
        _ item: ClipboardItem,
        asPlainText: Bool = false,
        recordInHistory: Bool = true,
        deferBookkeeping: Bool = false
    ) -> Bool {
        let write = recordInHistory ? Diagnostics.begin(.pasteboardWrite) : nil
        // Never paste only the head of a long text whose full version could not be read.
        guard item.isSearchTextComplete else {
            write?.finish(.missingContent)
            log.error("Paste cancelled: the item's full text could not be loaded")
            NSSound.beep()
            return false
        }

        var restoreSnapshot: [PasteboardRestoreSnapshotItem]?
        var writeRevision: Int?
        func beginWrite() {
            guard restoreSnapshot == nil else { return }
            restoreSnapshot = capturePasteboardSnapshotForRestore(pasteboard)
            writeRevision = pasteboard.clearContents()
        }

        func writeData(_ data: Data, forType type: NSPasteboard.PasteboardType) -> Bool {
            beginWrite()
            return pasteboard.setData(data, forType: type)
        }

        func writeText(_ text: String) -> Bool {
            beginWrite()
            return pasteboard.setString(text, forType: .string)
        }

        // A failed read is also a result for this paste, including when a fallback tries the same source.
        var resolvedData: Data??
        func loadResolvedData() -> Data? {
            if let resolvedData { return resolvedData }
            let data = autoreleasepool { item.resolvedData() }
            resolvedData = .some(data)
            return data
        }

        var didWrite = false
        let recognizedText = asPlainText ? item.ocrTextForImage : nil
        if let recognizedText {
            didWrite = writeText(recognizedText)
        } else if item.isUnsupported, let data = loadResolvedData(),
           restoreUnsupportedPasteboard(from: data, beforeWrite: beginWrite) {
            didWrite = true
        } else {
            // Only richText needs target-app smart paste decisions. For everything else we only care about
            // the explicit "asPlainText" flag.
            var smartPaste = SmartPasteDecision(forcePlainText: asPlainText, shouldSanitize: false, sanitizedData: nil)
            if item.itemType == .richText {
                smartPaste = resolveSmartPurePaste(for: item, resolvedData: nil, forcePlainText: asPlainText)
            }

            if !smartPaste.shouldSanitize,
               let archive = item.resolvedRepresentationData(),
               let representations = ClipboardRepresentations.decode(archive) {
                didWrite = representations.write(to: pasteboard, primaryType: item.pasteboardType,
                                                 primaryData: loadResolvedData, asPlainText: smartPaste.forcePlainText,
                                                 beforeWrite: beginWrite)
            }
            let shouldPastePlain = smartPaste.forcePlainText || (item.itemType == .text || item.itemType == .code)

            switch didWrite ? nil : item.itemType {
            case nil:
                break
            case .text, .code, .color, .url:
                if shouldPastePlain {
                    didWrite = writeText(item.searchText)
                } else {
                    if let data = loadResolvedData() {
                        didWrite = writeData(data, forType: item.pasteboardType)
                    } else {
                        // Fallback: avoid losing content when data is unavailable
                        didWrite = writeText(item.searchText)
                    }
                }

            case .richText:
                if shouldPastePlain {
                    didWrite = writeText(item.searchText)
                } else {
                    if smartPaste.shouldSanitize, smartPaste.sanitizedData == nil,
                       let data = loadResolvedData(),
                       let sanitized = sanitizeRichTextData(data, type: item.pasteboardType) {
                        smartPaste = SmartPasteDecision(forcePlainText: false, shouldSanitize: true, sanitizedData: sanitized)
                    }

                    if let sanitized = smartPaste.sanitizedData {
                        didWrite = writeData(sanitized, forType: item.pasteboardType)
                    } else if let data = loadResolvedData() {
                        didWrite = writeData(data, forType: item.pasteboardType)
                    } else {
                        didWrite = writeText(item.searchText)
                    }
                }

            case .image:
                var wroteFileURLs = false
                if item.pasteboardType == .fileURL, let filePaths = item.filePaths {
                    wroteFileURLs = writeFileURLs(filePaths, beforeWrite: beginWrite)
                    didWrite = wroteFileURLs || didWrite
                }

                // If we already have a file URL representation and the inline bytes are huge,
                // skip writing the image bytes to avoid doubling memory usage.
                let estimatedImageBytes: Int = {
                    guard wroteFileURLs,
                          item.pasteboardType == .fileURL,
                          let filePaths = item.filePaths else {
                        return item.contentLength
                    }

                    let sizes = filePaths
                        .map { normalizeFilePath($0) }
                        .compactMap { path -> Int? in
                            guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
                                  let fileSize = attrs[.size] as? NSNumber else { return nil }
                            return fileSize.intValue
                        }
                    return sizes.max() ?? item.contentLength
                }()

                if wroteFileURLs && estimatedImageBytes > Self.maxInlineImagePasteBytes {
                    break
                }

                if let data = loadResolvedData() {
                    didWrite = writeData(data, forType: item.imagePasteboardType) || didWrite
                }

            case .file:
                if let filePaths = item.filePaths, !filePaths.isEmpty {
                    if asPlainText && !item.isFileURLImage {
                        let plainPaths = filePaths.map { normalizeFilePath($0) }.joined(separator: "\n")
                        didWrite = writeText(plainPaths)
                    } else {
                        didWrite = writeFileURLs(filePaths, beforeWrite: beginWrite) || didWrite
                    }
                }
            }
        }

        if didWrite, let writeRevision, markPasteboardWrite(startedAt: writeRevision, transient: !recordInHistory) {
            lastPastedChangeCount = writeRevision
            changeCount = writeRevision
            if recordInHistory && !deferBookkeeping {
                lastPastedItem = item
                lastPastedAsText = recognizedText != nil
                // Only record paste timestamp/recency after the pasteboard write succeeded (CL-01).
                DeckDataStore.shared.recordPaste(item)
                if item.isTemporary && item.tagId != DeckTag.importantTagId {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                        DeckDataStore.shared.deleteItem(item)
                    }
                }
            } else {
                // Zero-leak ephemeral replay or deferred queued staging: do not retain item or delete temporary clips yet.
                lastPastedItem = nil
                lastPastedAsText = false
            }
        } else {
            write?.finish(didWrite ? .clipboardChanged : .writeFailed)
            lastPastedItem = nil
            lastPastedChangeCount = nil
            // Never restore the old snapshot over a newer copy from another app.
            if !didWrite, let restoreSnapshot, let writeRevision, pasteboard.changeCount == writeRevision,
               !restorePasteboardSnapshot(restoreSnapshot, pasteboard: pasteboard) {
                log.error("Paste failed and pasteboard snapshot restore failed")
            }
            return false
        }

        write?.finish()
        return true
    }

    /// The revision returned by clearContents belongs to this copy. A later sample may belong to another app.
    func markPasteboardWrite(startedAt revision: Int, transient: Bool = false) -> Bool {
        guard pasteboard.changeCount == revision else { return false }
        _ = pasteboard.setData(Data([1]), forType: deckPasteboardType)
        if transient {
            _ = pasteboard.setData(Data(), forType: transientPasteboardType)
        }
        return pasteboard.changeCount == revision
    }

    /// Writes newline-joined plain text for Paste Stack's "Paste All", honoring ephemeral privacy boundaries.
    @discardableResult
    func pasteJoinedPlainText(
        _ text: String,
        items: [ClipboardItem],
        recordInHistory: Bool,
        deferBookkeeping: Bool = false
    ) -> Bool {
        let write = recordInHistory ? Diagnostics.begin(.pasteboardWrite) : nil
        guard items.allSatisfy(\.isSearchTextComplete) else {
            write?.finish(.missingContent)
            log.error("Paste All cancelled: the full text of an item could not be loaded")
            NSSound.beep()
            return false
        }
        let restoreSnapshot = capturePasteboardSnapshotForRestore(pasteboard)
        let writeRevision = pasteboard.clearContents()
        let written = pasteboard.setString(text, forType: .string)
        guard written, markPasteboardWrite(startedAt: writeRevision, transient: !recordInHistory) else {
            write?.finish(written ? .clipboardChanged : .writeFailed)
            if pasteboard.changeCount == writeRevision, !restoreSnapshot.isEmpty {
                _ = restorePasteboardSnapshot(restoreSnapshot, pasteboard: pasteboard)
            }
            return false
        }

        lastPastedItem = nil
        lastPastedAsText = false
        lastPastedChangeCount = writeRevision
        changeCount = writeRevision

        if recordInHistory && !deferBookkeeping {
            commitQueuedPasteAllBookkeeping(for: items, recordInHistory: true)
        }
        write?.finish()
        return true
    }

    /// Commits recency and temporary-clip deletion for a deferred single-item queued paste once delivery dispatches.
    func commitQueuedPasteBookkeeping(
        for item: ClipboardItem,
        pastedAsRecognizedText: Bool,
        recordInHistory: Bool,
        expectedChangeCount: Int?
    ) {
        guard recordInHistory else { return }
        if let expectedChangeCount, pasteboard.changeCount == expectedChangeCount {
            lastPastedItem = item
            lastPastedAsText = pastedAsRecognizedText
        }
        DeckDataStore.shared.recordPaste(item)
        if item.isTemporary && item.tagId != DeckTag.importantTagId {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                DeckDataStore.shared.deleteItem(item)
            }
        }
    }

    /// Commits recency and temporary-clip deletion for a deferred Paste All once delivery dispatches.
    func commitQueuedPasteAllBookkeeping(for items: [ClipboardItem], recordInHistory: Bool) {
        guard recordInHistory else { return }
        items.forEach(DeckDataStore.shared.recordPaste)
        let temporary = items.filter { $0.isTemporary && $0.tagId != DeckTag.importantTagId }
        if !temporary.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                temporary.forEach { DeckDataStore.shared.deleteItem($0) }
            }
        }
    }

    /// Splits items where an app has to take them separately: texts, files with images, and content that only its own
    /// app can read. Neighbors of one kind stay together.
    func groupsForPaste(_ items: [ClipboardItem], asPlainText: Bool) -> [[ClipboardItem]] {
        func holdsFiles(_ item: ClipboardItem) -> Bool {
            if item.itemType == .file {
                guard !item.isFileURLImage else {
                    return !asPlainText || item.ocrTextForImage == nil
                }
                guard let filePaths = item.filePaths, !filePaths.isEmpty else { return true }
                return !asPlainText
            }
            guard item.itemType == .image else { return false }
            return !asPlainText || item.ocrTextForImage == nil
        }
        return items.reduce(into: []) { groups, item in
            if let last = groups.last?.last, !last.isUnsupported, !item.isUnsupported, holdsFiles(last) == holdsFiles(item) {
                groups[groups.count - 1].append(item)
            } else {
                groups.append([item])
            }
        }
    }

    /// Writes several items at once: their texts as one, a line break between them, and their files and images
    /// as files. As plain text, an image is its recognized text and non-image files become newline-joined paths.
    func write(_ items: [ClipboardItem], asPlainText: Bool = false) -> Bool {
        if items.count == 1 { return paste(items[0], asPlainText: asPlainText) }
        let write = Diagnostics.begin(.pasteboardWrite)
        guard items.allSatisfy(\.isSearchTextComplete) else {
            write?.finish(.missingContent)
            log.error("Paste cancelled: the full text of an item could not be loaded")
            NSSound.beep()
            return false
        }

        let text = NSMutableAttributedString()
        var files: [URL] = []
        var isRich = false
        for item in items where !item.isUnsupported {
            let part: NSAttributedString
            if asPlainText, let recognized = item.ocrTextForImage {
                part = NSAttributedString(string: recognized)
            } else if asPlainText, item.itemType == .file, !item.isFileURLImage,
                      let filePaths = item.filePaths, !filePaths.isEmpty {
                part = NSAttributedString(string: filePaths.map { normalizeFilePath($0) }.joined(separator: "\n"))
            } else if item.itemType == .image || item.itemType == .file {
                files += item.filesForPaste()
                continue
            } else if item.itemType == .richText,
                      !resolveSmartPurePaste(for: item, resolvedData: nil, forcePlainText: asPlainText).forcePlainText,
                      let data = item.resolvedData(), let rich = NSAttributedString(with: data, type: item.pasteboardType) {
                part = rich
                isRich = true
            } else {
                part = NSAttributedString(string: item.searchText)
            }
            if text.length > 0 { text.append(NSAttributedString(string: "\n")) }
            text.append(part)
        }

        var objects: [NSPasteboardWriting] = files.map { $0 as NSURL }
        if text.length > 0 {
            let entry = NSPasteboardItem()
            entry.setString(text.string, forType: .string)
            if isRich, let rtf = text.rtf(from: NSRange(location: 0, length: text.length)) {
                entry.setData(rtf, forType: .rtf)
            }
            objects.insert(entry, at: 0)
        }
        guard !objects.isEmpty else {
            write?.finish(.missingContent)
            NSSound.beep()
            return false
        }

        let restoreSnapshot = capturePasteboardSnapshotForRestore(pasteboard)
        pasteboard.clearContents()
        guard pasteboard.writeObjects(objects) else {
            write?.finish(.writeFailed)
            restorePasteboardSnapshot(restoreSnapshot, pasteboard: pasteboard)
            return false
        }
        _ = pasteboard.setData(Data([1]), forType: deckPasteboardType)
        lastPastedItem = nil
        lastPastedChangeCount = pasteboard.changeCount
        items.forEach(DeckDataStore.shared.recordPaste)
        let temporary = items.filter { $0.isTemporary && $0.tagId != DeckTag.importantTagId }
        if !temporary.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                temporary.forEach { DeckDataStore.shared.deleteItem($0) }
            }
        }
        write?.finish()
        return true
    }

    private func normalizeFilePath(_ raw: String) -> String {
        guard raw.hasPrefix("file://") else { return raw }
        if let url = URL(string: raw) { return url.path }
        let spaceEscaped = raw.replacingOccurrences(of: " ", with: "%20")
        if let url = URL(string: spaceEscaped) { return url.path }
        let stripped = raw.replacingOccurrences(of: "file://", with: "")
        return stripped.removingPercentEncoding ?? stripped
    }

    private func writeFileURLs(_ filePaths: [String], beforeWrite: () -> Void) -> Bool {
        let validURLs = filePaths
            .map { normalizeFilePath($0) }
            .filter { FileManager.default.fileExists(atPath: $0) }
            .map { URL(fileURLWithPath: $0) }

        guard !validURLs.isEmpty else { return false }

        beforeWrite()
        var didWrite = pasteboard.writeObjects(validURLs as [NSURL])
        let filenamesType = NSPasteboard.PasteboardType("NSFilenamesPboardType")
        _ = pasteboard.setPropertyList(validURLs.map(\.path), forType: filenamesType)

        if !didWrite {
            let items = validURLs.map { url -> NSPasteboardItem in
                let item = NSPasteboardItem()
                item.setString(url.absoluteString, forType: .fileURL)
                return item
            }
            didWrite = pasteboard.writeObjects(items)
        }

        if !didWrite {
            let urlStrings = validURLs.map { $0.absoluteString }.joined(separator: "\n")
            if let data = urlStrings.data(using: .utf8) {
                didWrite = pasteboard.setData(data, forType: .fileURL)
            }
        }

        return didWrite
    }

    enum SimulatedPasteShortcut {
        case commandV
        case controlV

        var eventFlags: CGEventFlags {
            switch self {
            case .commandV: return .maskCommand
            case .controlV: return .maskControl
            }
        }

        var appleScriptModifier: String {
            switch self {
            case .commandV: return "command"
            case .controlV: return "control"
            }
        }
    }

    /// Writes `text` to the configured pasteboard transactionally: captures a size-bounded snapshot
    /// respecting Universal Clipboard quarantine and restores it if `setString` fails.
    func writeStringTransactionally(_ text: String) -> Bool {
        let pasteboard = self.pasteboard
        let restoreSnapshot = capturePasteboardSnapshotForRestore(pasteboard)
        pasteboard.clearContents()
        if pasteboard.setString(text, forType: .string) {
            return true
        }
        if !restoreSnapshot.isEmpty, !restorePasteboardSnapshot(restoreSnapshot, pasteboard: pasteboard) {
            log.error("Transformed paste failed and pasteboard snapshot restore failed")
        }
        return false
    }

    /// Waits up to `PasteDeliveryGuardCore.maxModifierReleaseWaitMilliseconds` for any physically held
    /// modifiers (such as Shift from Shift+Enter OCR paste) that conflict with the paste shortcut to clear.
    func waitForConflictingModifiersToClear(
        for item: ClipboardItem? = nil,
        targetApplication: NSRunningApplication? = nil
    ) async {
        let shortcut = simulatedPasteShortcut(
            for: item ?? lastPastedItem,
            targetApplication: targetApplication ?? NSWorkspace.shared.frontmostApplication
        )
        let relevantMask: UInt64 =
            CGEventFlags.maskShift.rawValue
            | CGEventFlags.maskControl.rawValue
            | CGEventFlags.maskAlternate.rawValue
            | CGEventFlags.maskCommand.rawValue
        let desiredFlags = shortcut.eventFlags.rawValue
        let pollStep = PasteDeliveryGuardCore.modifierReleasePollMilliseconds
        var elapsed = 0
        while true {
            let hardwareFlags = CGEventSource.flagsState(.hidSystemState).rawValue
            let conflicting = PasteDeliveryGuardCore.conflictingHeldModifiers(
                currentHardwareFlags: hardwareFlags,
                desiredShortcutFlags: desiredFlags,
                relevantModifierMask: relevantMask
            )
            guard PasteDeliveryGuardCore.shouldWaitForModifierRelease(
                conflictingFlags: conflicting,
                elapsedMilliseconds: elapsed
            ) else {
                return
            }
            try? await Task.sleep(for: .milliseconds(pollStep))
            elapsed += pollStep
        }
    }

    func simulatePaste(item: ClipboardItem? = nil, targetApplication: NSRunningApplication? = nil) {
        let shortcutPost = Diagnostics.begin(.pasteShortcut)
        guard PastePermission.current == .granted else {
            shortcutPost?.finish(.permissionDenied)
            return
        }
        if let targetApplication {
            guard !targetApplication.isTerminated,
                  targetApplication.isActive,
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == targetApplication.processIdentifier else {
                shortcutPost?.finish(.targetChanged)
                NSSound.beep()
                return
            }
        }
        
        let shortcut = simulatedPasteShortcut(
            for: item ?? lastPastedItem,
            targetApplication: targetApplication ?? NSWorkspace.shared.frontmostApplication
        )
        let source = CGEventSource(stateID: .privateState)
        source?.localEventsSuppressionInterval = 0.0

        guard let source else {
            if let targetApplication,
               NSWorkspace.shared.frontmostApplication?.processIdentifier != targetApplication.processIdentifier {
                shortcutPost?.finish(.targetChanged)
                NSSound.beep()
                return
            }
            let posted = runAppleScriptPaste(shortcut: shortcut)
            shortcutPost?.finish(posted ? .success : .failed)
            return
        }
        let vKeyCode = CGKeyCode(KeyCode.virtualKeyCode(
            forASCIILetter: "v",
            modifierKeyState: shortcut == .commandV ? KeyCode.commandModifierKeyState : 0,
            fallback: KeyCode.v
        ))
        guard let keyDown = CGEvent(keyboardEventSource: source, virtualKey: vKeyCode, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: vKeyCode, keyDown: false) else {
            if let targetApplication,
               NSWorkspace.shared.frontmostApplication?.processIdentifier != targetApplication.processIdentifier {
                shortcutPost?.finish(.targetChanged)
                NSSound.beep()
                return
            }
            let posted = runAppleScriptPaste(shortcut: shortcut)
            shortcutPost?.finish(posted ? .success : .failed)
            return
        }

        keyDown.flags = shortcut.eventFlags
        keyUp.flags = shortcut.eventFlags
        DeckSyntheticKeyboardEvent.mark(keyDown)
        DeckSyntheticKeyboardEvent.mark(keyUp)

        // Final focus check immediately before posting Cmd+V to minimize focus-stealing race windows (CL-02).
        if let targetApplication,
           targetApplication.isTerminated
            || !targetApplication.isActive
            || NSWorkspace.shared.frontmostApplication?.processIdentifier != targetApplication.processIdentifier {
            shortcutPost?.finish(.targetChanged)
            NSSound.beep()
            return
        }

        keyDown.post(tap: .cgSessionEventTap)
        let keyUpDelay = TimeInterval(PasteDeliveryGuardCore.keyDownToKeyUpDelayMilliseconds) / 1000.0
        DispatchQueue.main.asyncAfter(deadline: .now() + keyUpDelay) {
            keyUp.post(tap: .cgSessionEventTap)
            shortcutPost?.finish()
        }
    }

    func resolvedSimulatedPasteShortcut(
        for item: ClipboardItem?,
        asPlainText: Bool = false,
        targetApplication: NSRunningApplication? = nil
    ) -> SimulatedPasteShortcut {
        guard let item, !asPlainText,
              item.itemType == .image || item.isFileURLImage,
              let resolvedApp = targetApplication ?? NSWorkspace.shared.frontmostApplication,
              shouldUseControlVForClaudeImagePaste(targetApplication: resolvedApp) else {
            return .commandV
        }
        return .controlV
    }

    private func simulatedPasteShortcut(
        for item: ClipboardItem?,
        targetApplication: NSRunningApplication?
    ) -> SimulatedPasteShortcut {
        resolvedSimulatedPasteShortcut(
            for: item,
            asPlainText: lastPastedAsText,
            targetApplication: targetApplication
        )
    }

    private func shouldUseControlVForClaudeImagePaste(targetApplication: NSRunningApplication) -> Bool {
        guard let bundleIdentifier = targetApplication.bundleIdentifier?.lowercased(),
              Self.controlVClaudeImagePasteBundleIdentifiers.contains(bundleIdentifier),
              let windowTitle = getActiveWindowTitle(for: targetApplication) else {
            return false
        }

        // Claude Code handles image insertion through its terminal TUI Ctrl+V binding.
        // The visible terminal title is not stable enough to require the literal
        // phrase "Claude Code": Ghostty can show titles such as
        // "user · 0a1b2c3d-4e5f-67".  Keep the literal phrase as a fast path,
        // then resolve UUID-like title prefixes against Claude Code's own
        // session-env directory.
        return Self.isClaudeCodeImagePasteWindowTitle(windowTitle.lowercased())
            || isClaudeCodeSessionTitle(windowTitle)
    }

    private static func isClaudeCodeImagePasteWindowTitle(_ windowTitle: String) -> Bool {
        let normalized = windowTitle
            .replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "-", with: " ")
        return normalized.contains("claude code")
    }

    private func isClaudeCodeSessionTitle(_ windowTitle: String) -> Bool {
        let normalizedTitle = windowTitle.lowercased()
        let range = NSRange(normalizedTitle.startIndex..<normalizedTitle.endIndex, in: normalizedTitle)
        let matches = Self.claudeSessionIDPrefixRegex.matches(in: normalizedTitle, range: range)
        guard !matches.isEmpty else { return false }

        let knownSessionIDs = claudeCodeSessionIDs()
        guard !knownSessionIDs.isEmpty else { return false }

        let nsTitle = normalizedTitle as NSString
        for match in matches {
            let prefix = nsTitle.substring(with: match.range)
            guard prefix.count >= 13 else { continue }
            if knownSessionIDs.contains(where: { $0.hasPrefix(prefix) }) {
                return true
            }
        }

        return false
    }

    private func claudeCodeSessionIDs() -> [String] {
        let now = CFAbsoluteTimeGetCurrent()
        if let cached = claudeSessionIDCache,
           (now - cached.timestamp) < 2.0 {
            return cached.ids
        }

        let sessionEnvDir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".claude", isDirectory: true)
            .appendingPathComponent("session-env", isDirectory: true)

        let ids = (try? FileManager.default.contentsOfDirectory(
            at: sessionEnvDir,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ))?
            .filter { url in
                (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
            }
            .map { $0.lastPathComponent.lowercased() }
            .filter(Self.isClaudeCodeSessionID) ?? []

        claudeSessionIDCache = (timestamp: now, ids: ids)
        return ids
    }

    private static func isClaudeCodeSessionID(_ value: String) -> Bool {
        let range = NSRange(value.startIndex..<value.endIndex, in: value)
        return claudeSessionIDRegex.firstMatch(in: value, range: range)?.range == range
    }

    private func runAppleScriptPaste(shortcut: SimulatedPasteShortcut = .commandV) -> Bool {
        let script = "tell application \"System Events\" to keystroke \"v\" using \(shortcut.appleScriptModifier) down"
        var error: NSDictionary?
        guard let appleScript = NSAppleScript(source: script) else { return false }
        _ = appleScript.executeAndReturnError(&error)
        if let error { log.warn("AppleScript paste failed: \(error)") }
        return error == nil
    }
}
