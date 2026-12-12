// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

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
        let text = "Public fallback \(UUID().uuidString)"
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
        let file = URL(fileURLWithPath: root).appendingPathComponent("fallback-\(UUID().uuidString).txt")
        try Data(text.utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        board.clearContents()
        guard board.writeObjects([file as NSURL]) else { throw BenchError("could not write file URL") }
        try await waitFor("file with stalled bridge") { $0.pasteboardType == .fileURL && $0.searchText.contains(file.lastPathComponent) }

        service.pauseRecording()
        guard service.pollTimer == nil else { throw BenchError("pause left listener running") }
        let paused = "Skipped \(UUID().uuidString)"
        board.clearContents()
        board.setString(paused, forType: .string)
        defaults.set(true, forKey: disabled)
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
        guard items.count == 3, !items.contains(where: { $0.searchText == paused }) else {
            throw BenchError("an item was duplicated or recorded while paused")
        }
        print("MEMOPT_PASTEBOARD_FALLBACK_OK")
        try checkNativeDragExports(text: text, png: png, file: file)
    }

    @MainActor
    private static func checkNativeDragExports(text: String, png: Data, file: URL) throws {
        let image = file.deletingPathExtension().appendingPathExtension("png")
        try png.write(to: image)
        defer { try? FileManager.default.removeItem(at: image) }
        func writers(_ type: NSPasteboard.PasteboardType, _ value: String) -> [NSDraggingItem] {
            let item = ClipboardItem(
                pasteboardType: type, data: Data(value.utf8), previewData: nil, timestamp: Int64(Date().timeIntervalSince1970),
                appPath: "", appName: "", searchText: value, contentLength: value.utf8.count
            )
            return ClipItemNativeDragHelper.makeDraggingItems(for: item, frame: NSRect(x: 0, y: 0, width: 120, height: 100))
        }
        let picture = writers(.fileURL, image.path)
        guard let writer = picture.first?.item as? NSPasteboardItem, writer.data(forType: .png) == png,
              let name = writer.string(forType: .fileURL), let copy = URL(string: name),
              copy != image, copy.lastPathComponent == image.lastPathComponent, try Data(contentsOf: copy) == png else {
            throw BenchError("a native image drag did not preserve the temporary file, name and image bytes")
        }
        let plain = writers(.string, text)
        guard let plainWriter = plain.first?.item as? NSPasteboardItem, plainWriter.string(forType: .string) == text,
              let name = plainWriter.string(forType: .fileURL), let exported = URL(string: name),
              try String(contentsOf: exported, encoding: .utf8) == text else {
            throw BenchError("a native text drag did not offer a file with the original content")
        }
        guard writers(.fileURL, file.path + "\n" + image.path).count == 2 else {
            throw BenchError("a native multi-file drag lost a file")
        }
        print("MEMOPT_NATIVE_DRAG_OK")
    }
}
#endif
