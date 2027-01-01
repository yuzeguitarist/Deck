// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#if DEBUG
import AppKit

extension MemOptBenchmark {
    /// Exercise the running listener. No manual capture or panel interaction is allowed.
    @MainActor
    static func checkPasteboardFallback(manager: DeckSQLManager) async throws {
        let service = ClipboardService.shared
        let board = service.pasteboard
        let environment = ProcessInfo.processInfo.environment
        guard let domain = Bundle.main.bundleIdentifier, domain != "com.yuzeguitar.Deck",
              let root = MemOptIsolation.storageRoot, board.name != .general,
              environment["DECK_MEMOPT_PASTEBOARD"] == board.name.rawValue,
              environment["CFFIXED_USER_HOME"] != nil else {
            throw BenchError("pasteboard fallback check requires a separate bundle ID, storage, home and pasteboard")
        }
        let defaults = UserDefaults.standard
        let disabled = "DeckPrivatePasteboardEventsDisabled"
        let original = defaults.persistentDomain(forName: domain)
        defer {
            service.stopListening()
            defaults.setPersistentDomain(original ?? [:], forName: domain)
            CFPreferencesAppSynchronize(domain as CFString)
            board.releaseGlobally()
        }
        DeckUserDefaults.soundEnabled = false
        DeckUserDefaults.isPaused = false
        service.changeCount = board.changeCount

        func waitFor(_ description: String, matching: (ClipboardItem) -> Bool) async throws {
            for _ in 0..<120 {
                try await Task.sleep(for: .milliseconds(100))
                let rows = await manager.fetchListPage(limit: 10, cursor: nil)
                let items = await manager.preparePresentationItems(rows) ?? []
                if items.contains(where: matching) { return }
            }
            throw BenchError("listener did not persist \(description)")
        }

        // Even a connection which opens successfully can silently stop delivering events.
        defaults.set(false, forKey: disabled)
        service.startListening()
        let connected = service.privatePasteboardEventBridge != nil
        service.privatePasteboardEventBridge?.eventHandler = nil
        print("FALLBACK_BRIDGE_CONNECTED \(connected)")
        guard service.pollTimer != nil, !connected || service.privatePasteboardEventMode == .probing else {
            throw BenchError("public polling was disabled before a validated event")
        }
        // Random digit sequences can trigger the sensitive-content filter.
        let text = "Public fallback note"
        board.clearContents()
        guard board.setString(text, forType: .string) else { throw BenchError("could not write text") }
        try await waitFor("text with silent bridge") { $0.searchText == text }

        // Simulate delivery stopping after the first validated change.
        if connected {
            service.validatePrivatePasteboardEventBridgeIfNeeded(transportName: "isolated test")
            guard service.privatePasteboardEventMode == .eventDriven, service.pollTimer != nil else {
                throw BenchError("validated connection lost its public watchdog")
            }
        }
        let file = URL(fileURLWithPath: root).appendingPathComponent("fallback-note.txt")
        try Data(text.utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        board.clearContents()
        guard board.writeObjects([file as NSURL]) else { throw BenchError("could not write file URL") }
        try await waitFor("file with stalled bridge") { $0.pasteboardType == .fileURL && $0.searchText.contains(file.lastPathComponent) }

        // A locked display is not system sleep. A running Mac can receive copies.
        service.suspendPrivatePasteboardBridgeForSystemTransition(reason: "isolated display sleep")
        guard service.pollTimer != nil, service.privatePasteboardEventBridge == nil else {
            throw BenchError("display sleep disabled public clipboard capture on an awake Mac")
        }
        let behindLock = "Screen off note"
        board.clearContents()
        board.setString(behindLock, forType: .string)
        try await waitFor("copy while display asleep") { $0.searchText == behindLock }

        service.suspendPrivatePasteboardBridgeForSystemTransition(reason: "isolated system sleep", systemSleep: true)
        service.resumePrivatePasteboardBridgeAfterSystemTransition(reason: "early display wake")
        guard service.pollTimer == nil else { throw BenchError("a display event rearmed the timer during system sleep") }
        defaults.set(true, forKey: disabled)
        let atWake = "Wake note"
        board.clearContents()
        board.setString(atWake, forType: .string)
        service.resumePrivatePasteboardBridgeAfterSystemTransition(reason: "isolated wake", systemWake: true)
        try await waitFor("copy pending at wake") { $0.searchText == atWake }
        service.pauseRecording()
        guard service.pollTimer == nil else { throw BenchError("pause left listener running") }
        let paused = "Skipped note"
        board.clearContents()
        board.setString(paused, forType: .string)
        service.resumeRecording()
        guard service.pollTimer != nil, service.privatePasteboardEventBridge == nil else {
            throw BenchError("resume failed with private events disabled")
        }
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 16, pixelsHigh: 16,
                                            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else {
            throw BenchError("could not allocate bitmap")
        }
        bitmap.setColor(.red, atX: 1, y: 1)
        board.clearContents()
        guard let png = bitmap.representation(using: .png, properties: [:]),
              board.setData(png, forType: .png) else { throw BenchError("could not write PNG") }
        try await waitFor("image without private API") { $0.itemType == .image }
        let items = await manager.preparePresentationItems(await manager.fetchListPage(limit: 10, cursor: nil)) ?? []
        guard items.count == 5, !items.contains(where: { $0.searchText == paused }) else {
            throw BenchError("an item was duplicated or recorded while paused")
        }
        if connected {
            defaults.set(false, forKey: disabled)
            try await checkEveryCopyIsRecorded(service: service)
        }
        print("MEMOPT_PASTEBOARD_FALLBACK_OK")
        try checkNativeDragExports(text: text, png: png, file: file)
        service.stopListening()
        try await checkScriptClipboard(manager: manager, service: service) { output in
            try await waitFor("Smart Rule output") { $0.searchText == output }
        }
    }

    /// Copies follow each other faster than the watchdog looks, so only the events of pboard can report them all.
    @MainActor
    private static func checkEveryCopyIsRecorded(service: ClipboardService) async throws {
        var recorded: [String] = []
        let observer = NotificationCenter.default.addObserver(forName: .clipboardItemSaved, object: nil, queue: nil) { note in
            guard let text = (note.object as? ClipboardItem)?.searchText else { return }
            MainActor.assumeIsolated { recorded.append(text) }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        service.stopListening()
        service.startListening()
        func copy(_ text: String) async throws {
            // Other apps clear the pasteboard and write to it in two steps, which pboard reports one by one.
            service.pasteboard.clearContents()
            try await Task.sleep(for: .milliseconds(5))
            service.pasteboard.setString(text, forType: .string)
            try await Task.sleep(for: .milliseconds(400))
        }
        try await copy("Event note")
        guard service.privatePasteboardEventMode == .eventDriven else {
            print("FALLBACK_NO_EVENTS")
            return
        }
        recorded.removeAll()
        let copies = ["First note", "Second note", "Third note", "Filler note", "First note", "Second note", "Third note"]
        for text in copies { try await copy(text) }
        guard recorded == copies else { throw BenchError("recorded \(recorded) of the copies \(copies)") }
    }

    @MainActor
    private static func checkNativeDragExports(text: String, png: Data, file: URL) throws {
        let image = file.deletingPathExtension().appendingPathExtension("png")
        try png.write(to: image)
        defer { try? FileManager.default.removeItem(at: image) }
        func writers(_ type: NSPasteboard.PasteboardType, _ value: String) -> [any NSPasteboardWriting] {
            let item = ClipboardItem(
                pasteboardType: type, data: Data(value.utf8), previewData: nil, timestamp: Int64(Date().timeIntervalSince1970),
                appPath: "", appName: "", searchText: value, contentLength: value.utf8.count
            )
            return ClipItemNativeDragHelper.makeWriters(for: item)
        }
        let picture = writers(.fileURL, image.path)
        guard let writer = picture.first as? NSPasteboardItem, writer.data(forType: .png) == png,
              let name = writer.string(forType: .fileURL), let copy = URL(string: name),
              copy != image, copy.lastPathComponent == image.lastPathComponent, try Data(contentsOf: copy) == png else {
            throw BenchError("a native image drag did not preserve the temporary file, name and image bytes")
        }
        let plain = writers(.string, text)
        guard let plainWriter = plain.first as? NSPasteboardItem, plainWriter.string(forType: .string) == text,
              let name = plainWriter.string(forType: .fileURL), let exported = URL(string: name),
              try String(contentsOf: exported, encoding: .utf8) == text else {
            throw BenchError("a native text drag did not offer a file with the original content")
        }
        guard writers(.fileURL, file.path + "\n" + image.path).count == 2 else {
            throw BenchError("a native multi-file drag lost a file")
        }
        let longText = String(repeating: "text ", count: 15_000)
        let deferred = ClipboardItem(
            pasteboardType: .string, data: Data(), previewData: nil, timestamp: Int64(Date().timeIntervalSince1970),
            appPath: "", appName: "", searchText: longText, contentLength: longText.utf8.count
        )
        deferred.deferLongSearchText { nil }
        guard deferred.completeSearchText == nil else { throw BenchError("failed to simulate an unreadable long text") }
        guard ClipItemNativeDragHelper.makeWriters(for: deferred).isEmpty else {
            throw BenchError("a native drag exported only the prefix of an unreadable long text")
        }
        print("MEMOPT_NATIVE_DRAG_OK")
    }
}
#endif
