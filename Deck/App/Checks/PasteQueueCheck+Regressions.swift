// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#if DEBUG
import AppKit

extension PasteQueueCheck {
    static func pasteStackRoundTwoRegressions(layoutVKeyCode: Int) async throws {
        // 9a. Panel Queue order toggle must not overwrite saved Paste Stack order; empty upgrade applies saved order.
        let savedOrder = DeckUserDefaults.pasteStackOrder
        defer { DeckUserDefaults.pasteStackOrder = savedOrder }
        DeckUserDefaults.pasteStackOrder = .newestFirst
        queue.closeQueue(style: .immediate)
        queue.toggleQueueMode()
        expect(queue.order == .oldestFirst, "Panel Queue Mode should start oldestFirst")
        queue.toggleOrder()
        expect(queue.order == .newestFirst, "Panel Queue Mode order toggle did not flip active queue")
        queue.toggleOrder()
        expect(queue.order == .oldestFirst, "Panel Queue Mode second order toggle did not flip back")
        expect(DeckUserDefaults.pasteStackOrder == .newestFirst, "Panel Queue Mode order toggle overwrote Paste Stack preference")

        // Empty Panel Queue upgraded via Collect Copies must adopt saved `.newestFirst`.
        queue.setCollectingCopies(true)
        expect(queue.order == .newestFirst, "Upgrading an empty Panel Queue did not apply saved pasteStackOrder")
        queue.closeQueue(style: .immediate)

        // Populated Panel Queue upgraded via Collect Copies must preserve its current `.oldestFirst` order.
        queue.toggleQueueMode()
        queue.addToQueue(makeTextItem("Keep FIFO order"))
        queue.setCollectingCopies(true)
        expect(queue.order == .oldestFirst, "Upgrading a populated Panel Queue overwrote its active order")
        queue.closeQueue(style: .immediate)

        // 9b. Plain-text paste of an image without OCR text must retain the row and avoid staging image data.
        DeckUserDefaults.pasteStackOrder = .oldestFirst
        queue.startPasteStackFromMenuBar()
        let plainPB = ClipboardService.shared.pasteboard
        plainPB.clearContents()
        plainPB.setString("baseline-text", forType: .string)
        queue.handlePasteStackCapture(PasteStackCaptureEvent(item: makeImageItem(), isEphemeral: false, changeCount: 300))
        expect(queue.entries.count == 1, "Image item did not enqueue for plain-text guard check")
        queue.pasteNext(asPlainTextOverride: true)
        expect(queue.entries.count == 1, "Plain-text paste popped an image with no OCR text")
        expect(plainPB.data(forType: .png) == nil, "Plain-text paste staged PNG bytes for an image without OCR text")
        queue.closeQueue(style: .immediate)

        // 9c. File plain-text paste consistency between single-file and multi-file batch paste.
        let fileA = makeFileItem("file:///tmp/DeckReportA.pdf")
        let fileB = makeFileItem("file:///tmp/DeckReportB.pdf")
        expect(ClipboardService.shared.paste(fileA, asPlainText: true, recordInHistory: false), "Single file plain-text paste failed")
        expect(plainPB.string(forType: .string) == "/tmp/DeckReportA.pdf", "Single file plain-text paste did not write normalized path")
        let plainGroups = ClipboardService.shared.groupsForPaste([fileA, fileB], asPlainText: true)
        expect(plainGroups.count == 1 && plainGroups[0].count == 2, "Plain-text groupsForPaste split two plain-text files")
        expect(ClipboardService.shared.write([fileA, fileB], asPlainText: true), "Multi-file plain-text write failed")
        expect(
            plainPB.string(forType: .string) == "/tmp/DeckReportA.pdf\n/tmp/DeckReportB.pdf",
            "Multi-file plain-text write did not match single-file normalized path format"
        )

        // A manual paste must not silently drop private formats from a mixed selection.
        let privateType = NSPasteboard.PasteboardType("app.deckclip.test.private")
        let payload = Data([1, 2, 3])
        plainPB.clearContents()
        plainPB.setData(payload, forType: privateType)
        let service = ClipboardService.shared
        let privateItem = service.makeUnsupportedItem(pasteboard: plainPB, sourceApp: nil, fallbackTypes: [])
        let mixed = [makeTextItem("Text"), privateItem]
        let beforeMixed = plainPB.changeCount
        expect(!service.write(mixed), "Mixed paste silently omitted a private format")
        expect(plainPB.changeCount == beforeMixed, "Rejected mixed paste replaced the clipboard")
        expect(service.write(mixed, skippingUnsupported: true), "Mixed copy rejected the supported text")
        expect(plainPB.string(forType: .string) == "Text", "Mixed copy lost the supported text")
        let groups = service.groupsForPaste(mixed, asPlainText: false)
        expect(groups.count == 2 && groups.allSatisfy { service.write($0) }, "Separate paste groups failed")
        expect(plainPB.data(forType: privateType) == payload, "Single-item paste lost the private format")

        // 9d. Deferred staging preserves temporary clips when delivery aborts (single + Paste All).
        let tempTextSingle = "Temp single abort \(UUID().uuidString)"
        let tempSingle = ClipboardItem(
            pasteboardType: .string,
            data: Data(tempTextSingle.utf8),
            previewData: nil,
            timestamp: Int64(Date().timeIntervalSince1970),
            appPath: "",
            appName: "Notes",
            searchText: tempTextSingle,
            contentLength: tempTextSingle.count,
            isTemporary: true,
            itemType: .text
        )
        let tempTextAll = "Temp paste-all abort \(UUID().uuidString)"
        let tempAll = ClipboardItem(
            pasteboardType: .string,
            data: Data(tempTextAll.utf8),
            previewData: nil,
            timestamp: Int64(Date().timeIntervalSince1970),
            appPath: "",
            appName: "Notes",
            searchText: tempTextAll,
            contentLength: tempTextAll.count,
            isTemporary: true,
            itemType: .text
        )
        DeckDataStore.shared.insertItem(tempSingle)
        DeckDataStore.shared.insertItem(tempAll)
        try await settle()
        let persistedBefore = await DeckSQLManager.shared.fetchAll(limit: 50)
        guard let storedSingle = persistedBefore.first(where: { $0.searchText == tempTextSingle }),
              let storedAll = persistedBefore.first(where: { $0.searchText == tempTextAll }) else {
            throw Failure(description: "Temporary test clips did not persist into DeckSQLManager")
        }
        expect(
            ClipboardService.shared.paste(storedSingle, asPlainText: false, recordInHistory: true, deferBookkeeping: true),
            "Deferred single paste staging failed"
        )
        expect(
            ClipboardService.shared.pasteJoinedPlainText(tempTextAll, items: [storedAll], recordInHistory: true, deferBookkeeping: true),
            "Deferred Paste All staging failed"
        )
        try await Task.sleep(for: .milliseconds(200))
        let persistedAfterDeferred = await DeckSQLManager.shared.fetchAll(limit: 50)
        expect(
            persistedAfterDeferred.contains(where: { $0.searchText == tempTextSingle }),
            "Deferred single paste deleted temporary clip before delivery commit"
        )
        expect(
            persistedAfterDeferred.contains(where: { $0.searchText == tempTextAll }),
            "Deferred Paste All deleted temporary clip before delivery commit"
        )
        ClipboardService.shared.commitQueuedPasteBookkeeping(
            for: storedSingle,
            pastedAsRecognizedText: false,
            recordInHistory: true,
            expectedChangeCount: nil
        )
        ClipboardService.shared.commitQueuedPasteAllBookkeeping(for: [storedAll], recordInHistory: true)
        try await Task.sleep(for: .milliseconds(250))
        let persistedAfterCommit = await DeckSQLManager.shared.fetchAll(limit: 50)
        expect(
            !persistedAfterCommit.contains(where: { $0.searchText == tempTextSingle }),
            "Committed single paste did not delete temporary clip"
        )
        expect(
            !persistedAfterCommit.contains(where: { $0.searchText == tempTextAll }),
            "Committed Paste All did not delete temporary clip"
        )

        // 9e. Cancelling a pending AppleScript settle via closeQueue releases appleScriptPasteInFlightCount.
        queue.startPasteStackFromMenuBar()
        queue.appleScriptPasteInFlightCount = 1
        queue.hasPendingAppleScriptSettle = true
        queue.closeQueue(style: .immediate)
        expect(queue.appleScriptPasteInFlightCount == 0, "closeQueue leaked appleScriptPasteInFlightCount")
        expect(!queue.hasPendingAppleScriptSettle, "closeQueue left hasPendingAppleScriptSettle set")

        // 9f. Concealed password-manager marker is vetoed from normal Paste Stack capture even when ignoreSensitiveContent is off.
        let savedIgnoreSensitive = DeckUserDefaults.ignoreSensitiveContent
        DeckUserDefaults.ignoreSensitiveContent = false
        defer { DeckUserDefaults.ignoreSensitiveContent = savedIgnoreSensitive }
        queue.startPasteStackFromMenuBar()
        let secretPB = ClipboardService.shared.pasteboard
        secretPB.clearContents()
        secretPB.setString("top-secret-password-\(UUID().uuidString)", forType: .string)
        secretPB.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        await ClipboardService.shared.checkForChanges()
        try await settle()
        expect(queue.entries.isEmpty, "Concealed marker entered Paste Stack when ignoreSensitiveContent was off")
        expect(queue.footerToast == .skippedPrivate, "Concealed marker veto did not surface skippedPrivate toast")
        queue.closeQueue(style: .immediate)

        // 9g. Auto-repeat of a consumed final Cmd+V survives Deck's own synthetic keyDown/keyUp until physical keyUp.
        queue.startPasteStackFromMenuBar()
        queue.handlePasteStackCapture(PasteStackCaptureEvent(item: makeTextItem("Final repeat test"), isEphemeral: false, changeCount: 350))
        let firstConsumed = sendKeyEvent(code: layoutVKeyCode, flags: .maskCommand, isAutorepeat: false)
        expect(firstConsumed, "Final Cmd+V keyDown was not consumed")
        let syntheticDownPassed = !sendSyntheticKeyEvent(code: layoutVKeyCode, flags: .maskCommand, keyDown: true)
        let syntheticUpPassed = !sendSyntheticKeyEvent(code: layoutVKeyCode, flags: .maskCommand, keyDown: false)
        expect(syntheticDownPassed && syntheticUpPassed, "Deck synthetic V keyDown/keyUp should pass through untouched")
        try await settle()
        let repeatAfterSyntheticRelease = sendKeyEvent(code: layoutVKeyCode, flags: .maskCommand, isAutorepeat: true)
        expect(repeatAfterSyntheticRelease, "Auto-repeat of held final Cmd+V leaked after Deck synthetic keyUp")
        _ = sendKeyUpEvent(code: layoutVKeyCode, flags: .maskCommand)
        try await settle()
        let freshAfterRelease = sendKeyEvent(code: layoutVKeyCode, flags: .maskCommand, isAutorepeat: false)
        expect(!freshAfterRelease, "Fresh Cmd+V after physical keyUp should pass through natively once stack is empty")
        queue.closeQueue(style: .immediate)
        try await settle()

        // 9h. Queued single-item paste ahead of Paste All drains in FIFO order so mixed stack becomes eligible,
        // while fresh single-row requests submitted behind Paste All are rejected.
        DeckUserDefaults.pasteStackOrder = .oldestFirst
        queue.startPasteStackFromMenuBar()
        queue.handlePasteStackCapture(PasteStackCaptureEvent(item: makeImageItem(), isEphemeral: false, changeCount: 360))
        queue.handlePasteStackCapture(PasteStackCaptureEvent(item: makeTextItem("Batch Line 1"), isEphemeral: false, changeCount: 361))
        queue.handlePasteStackCapture(PasteStackCaptureEvent(item: makeTextItem("Batch Line 2"), isEphemeral: false, changeCount: 362))
        expect(!queue.canPasteAllText, "Mixed stack with leading image should not yet offer Paste All")
        queue.isPasteDeliveryInFlight = true
        queue.pasteNext()
        expect(queue.canPasteAllText, "Queued single-item paste of leading image should make remaining text rows eligible for Paste All")
        queue.pasteAllTextItems()
        expect(queue.hasPendingPasteAll, "Paste All was not queued behind single-item image request")
        let pendingCountAfterPasteAll = queue.pendingPasteRequests.count
        if let lastID = queue.entries.last?.id {
            queue.pasteEntry(id: lastID)
        }
        expect(queue.pendingPasteRequests.count == pendingCountAfterPasteAll, "Fresh single-row request was admitted behind pending Paste All")
        queue.isPasteDeliveryInFlight = false
        queue.drainNextPendingPasteRequest()
        try await settle()
        expect(!queue.isQueueMode && queue.entries.isEmpty, "Draining queued image paste followed by Paste All did not complete the stack")
        expect(
            ClipboardService.shared.pasteboard.string(forType: .string) == "Batch Line 1\nBatch Line 2",
            "Paste All after drained image paste did not write expected joined text"
        )
        queue.closeQueue(style: .immediate)
        try await settle()
    }

    private static func sendSyntheticKeyEvent(code: Int, flags: CGEventFlags, keyDown: Bool) -> Bool {
        guard let event = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(code), keyDown: keyDown),
              let proxy = CGEventTapProxy(bitPattern: 1) else { return false }
        event.flags = flags
        DeckSyntheticKeyboardEvent.mark(event)
        let passed = PasteQueueService.handleEventTapCallback(
            proxy: proxy,
            type: keyDown ? .keyDown : .keyUp,
            event: event,
            refcon: Unmanaged.passUnretained(queue).toOpaque()
        )
        return passed == nil
    }

    private static func sendKeyUpEvent(code: Int, flags: CGEventFlags) -> Bool {
        guard let event = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(code), keyDown: false),
              let proxy = CGEventTapProxy(bitPattern: 1) else { return false }
        event.flags = flags
        event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
        let passed = PasteQueueService.handleEventTapCallback(
            proxy: proxy,
            type: .keyUp,
            event: event,
            refcon: Unmanaged.passUnretained(queue).toOpaque()
        )
        return passed == nil
    }
}
#endif
