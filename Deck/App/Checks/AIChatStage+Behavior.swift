// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#if DEBUG
import AppKit

/// What the window has to do, apart from looking right.
extension AIChatStage {
    func behavior() async throws {
        try await growing()
        try await light()
        try await streaming()
        try await symbols()
        try await fields()
        try await typing()
        try await dragging()
        try await placing()
        try await resizing()
        try await composing()
        try await opening()
        try await keys()
        try await attaching()
        try await seeing()
        try await menus()
        try await tipping()
        try await hiding()
        try await managingHistory()
        try await switching()
        try await summarizing()
        try await stopping()
        try await startingWithClip()
        try await longChat()
        try await narrow()
    }

    func expect(_ condition: Bool, _ what: @autoclosure () -> String, line: UInt = #line) throws {
        guard !condition else { return }
        throw AIChatWindowCheck.Failure(description: "line \(line): \(what())")
    }

    /// The frame of a view on the screen.
    private func place(of view: NSView) -> CGRect {
        panel.convertToScreen(view.convert(view.bounds, to: nil))
    }

    // MARK: - Window

    /// The message field stands still while the conversation grows out of it, and folds up again.
    private func growing() async throws {
        startOver()
        AIChatMotion.isReducedInCheck = false
        defer { AIChatMotion.isReducedInCheck = true }
        let field = controller.content.composer
        for isGrowing in [true, false] {
            let before = place(of: field)
            let start = panel.surfaceFrame
            if isGrowing {
                standIn.script = [.text("好的。")]
                write("你好")
                model.submit()
            } else {
                model.startNew()
            }
            var steps = 0
            var height = panel.surfaceFrame.height
            while controller.advance(by: 1.0 / 60), steps < 120 {
                steps += 1
                try expect(place(of: field) == before, "the message field moved from \(before) to \(place(of: field)) in step \(steps)")
                try expect(isGrowing ? panel.surfaceFrame.height >= height : panel.surfaceFrame.height <= height, "the window turned around in step \(steps)")
                try expect(panel.surfaceFrame.minY == start.minY, "the lower edge moved in step \(steps)")
                height = panel.surfaceFrame.height
            }
            try expect(steps > 8 && steps < 40, "growing took \(steps) frames")
            try expect(place(of: field) == before, "the message field ended at \(place(of: field)) instead of \(before)")
            try expect(isGrowing ? panel.surfaceFrame.height > 400 : panel.surfaceFrame.height == AIChatMetrics.barHeight, "the window ended \(panel.surfaceFrame.height) high")
            if isGrowing { try await answered() }
        }
        // Where there is room on its left, the history moves neither the conversation nor the field.
        guard let screen = panel.screen else { throw AIChatWindowCheck.Failure(description: "the window is on no screen") }
        let usual = AIChatPlacement(in: screen.visibleFrame)
        let right = screen.visibleFrame.maxX - AIChatPlacement.margin - usual.size.width / 2
        AIChatPlaces.save(AIChatPlacement(anchor: CGPoint(x: right, y: usual.anchor.y), size: usual.size), on: screen)
        controller.place(on: screen)
        defer {
            AIChatPlaces.save(usual, on: screen)
            controller.place(on: screen)
        }
        try await ask("你好", .text("好的。"))
        let before = place(of: field)
        model.showHistory(true)
        while controller.advance(by: 1.0 / 60) {
            try expect(abs(place(of: field).minX - before.minX) <= 1, "opening the history moved the message field")
        }
        try expect(panel.surfaceFrame.width == AIChatPlacement.barWidth + AIChatPlacement.historyWidth, "the history is not beside the conversation: the window is \(panel.surfaceFrame.width) wide")
        model.showHistory(false)
        while controller.advance(by: 1.0 / 60) {}
        try expect(place(of: field) == before, "closing the history moved the message field")
    }

    /// Nothing in the window is lighter than white, which displays with high dynamic range can show, and the system adds no
    /// shadow with a line around it.
    private func light() async throws {
        try expect(!panel.hasShadow, "the system draws a shadow around that of the glass")
        startOver()
        panel.appearance = NSAppearance(named: .aqua)
        panel.sharingType = .readOnly
        try await settle(1_300)
        for state in ["the bar", "the window"] {
            if let brightness = try await AIChatWindowCheck.brightness(of: panel) {
                // At the edge of a button of glass there may be a trace of it.
                try expect(brightness < 1.08, "\(state) is \(brightness) times as light as white")
            }
            model.showHistory(true)
            try await settle(600)
        }
        model.showHistory(false)
    }

    /// The header moves the window, and nothing else in a conversation does. The bar has no header.
    private func dragging() async throws {
        startOver()
        for (name, point) in [("the edge of the bar", NSPoint(x: 300, y: 6)), ("the room above its buttons", NSPoint(x: 28, y: 51))] {
            try expect(press(point), "the bar cannot be dragged by \(name)")
        }
        try expect(press(NSPoint(x: 200, y: 28), dragging: true), "the bar cannot be dragged by its empty field")
        write("有字的时候")
        try expect(!press(NSPoint(x: 90, y: 28), dragging: true), "selecting in the message field drags the window")
        try expect(controller.content.composer.field.selectedRange().length > 0, "the text in the message field cannot be selected")
        controller.content.composer.field.setText("")
        try await ask("拖动", .text("短。\n\n" + AIChatWindowCheck.answer))
        controller.model.scroller?.page(-1)
        controller.model.scroller?.page(-1)
        try await settle()
        guard let short = texts.first(where: { $0.string.hasPrefix("短。") }) else { throw AIChatWindowCheck.Failure(description: "the answer is not shown") }
        let text = short.convert(short.bounds, to: controller.content)
        let bounds = controller.content.bounds
        let header: [(String, NSPoint)] = [
            ("the header", NSPoint(x: bounds.midX + 170, y: bounds.maxY - 28)),
            ("the chat's name", NSPoint(x: bounds.midX, y: bounds.maxY - 28)),
            ("the top", NSPoint(x: bounds.midX, y: bounds.maxY - 5))
        ]
        for (name, point) in header { try expect(press(point), "the window cannot be dragged by \(name)") }
        let rest: [(String, NSPoint)] = [
            ("beside a short line", NSPoint(x: text.maxX - 40, y: text.maxY - 11)),
            ("the margin", NSPoint(x: 10, y: bounds.midY)),
            ("between a message and its answer", NSPoint(x: text.midX, y: text.maxY + 10)),
            ("the edge of the message field", NSPoint(x: bounds.midX, y: 8)),
            ("beside the message field's buttons", NSPoint(x: bounds.maxX - 190, y: 8)),
            ("text", NSPoint(x: text.minX + 8, y: text.maxY - 11)),
            ("the history button", NSPoint(x: 28, y: bounds.maxY - 28))
        ]
        for (name, point) in rest { try expect(!press(point), "pressing \(name) drags the window") }
        try expect(!press(NSPoint(x: 200, y: 28), dragging: true), "the empty message field drags the window")
        try expect(model.isHistoryShown, "the history button does nothing")
        try await settle()
        try expect(!press(NSPoint(x: 100, y: bounds.midY - 60)), "the empty history drags the window")
        model.showHistory(false)
        try await settle()
        try expect(panel.firstResponder === model.field, "the message field lost the keyboard to \(String(describing: panel.firstResponder))")
    }

    /// Presses at a point of what is seen of the window, moves on if asked to, lets go, and says whether
    /// that moved the window.
    private func press(_ place: NSPoint, dragging: Bool = false) -> Bool {
        let point = controller.content.convert(place, to: nil)
        var hasDragged = false
        panel.onDrag = { _ in hasDragged = true }
        defer { panel.onDrag = nil }
        func event(_ type: NSEvent.EventType, _ location: NSPoint) -> NSEvent? {
            NSEvent.mouseEvent(
                with: type, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 1
            )
        }
        // Text follows the pointer in a loop of its own, which takes what is already waiting.
        let away = NSPoint(x: point.x + 40, y: point.y)
        for next in dragging ? [event(.leftMouseDragged, away), event(.leftMouseUp, away)] : [event(.leftMouseUp, point)] {
            if let next { panel.postEvent(next, atStart: false) }
        }
        if let down = event(.leftMouseDown, point) { panel.sendEvent(down) }
        while let next = panel.nextEvent(matching: [.leftMouseUp, .leftMouseDragged], until: nil, inMode: .default, dequeue: true) { panel.sendEvent(next) }
        return hasDragged
    }

    /// Wherever it is left, the window comes back onto the screen, and it is there the next time.
    private func placing() async throws {
        guard let screen = panel.screen else { throw AIChatWindowCheck.Failure(description: "the window is on no screen") }
        let visible = screen.visibleFrame
        for isConversation in [true, false] {
            if isConversation { try await ask("你好", .text("好的。")) } else { startOver() }
            for corner in [
                NSPoint(x: visible.maxX - 120, y: visible.maxY - 60), NSPoint(x: visible.minX - 400, y: visible.minY - 40),
                NSPoint(x: visible.midX - 200, y: visible.minY + 120)
            ] {
                panel.setFrameOrigin(corner)
                // It waits for the person to let go of the mouse, who may be busy with something else.
                for _ in 0..<60 where panel.screen.map({ !$0.visibleFrame.contains(panel.surfaceFrame) }) ?? true { try await settle(50) }
                repeat { try await settle(200) } while NSEvent.pressedMouseButtons & 1 == 1
                // Left of the first display there may be another one.
                guard let screen = panel.screen else { throw AIChatWindowCheck.Failure(description: "left at \(corner), the window is on no screen") }
                let frame = panel.surfaceFrame
                try expect(screen.visibleFrame.contains(frame), "\(frame) is not on the screen \(screen.visibleFrame)")
                panel.orderOut(nil)
                controller.place(on: screen)
                panel.orderFrontRegardless()
                try expect(panel.surfaceFrame == frame, "left at \(frame), the window came back at \(panel.surfaceFrame)")
            }
        }
    }

    /// The conversation follows the edge that is pulled and has that size the next time.
    private func resizing() async throws {
        guard let screen = panel.screen else { return }
        startOver()
        AIChatPlaces.save(AIChatPlacement(in: screen.visibleFrame), on: screen)
        controller.place(on: screen)
        let edges = controller.content.edges
        let corner = CGPoint(x: 8, y: 8)
        try expect(edges.edges(at: corner) == nil, "the bar can be resized")
        try await ask("你好", .text(AIChatWindowCheck.answer))
        try expect(edges.edges(at: corner) == [.left, .bottom], "the conversation cannot be resized")
        let before = panel.surfaceFrame
        for step in 1...12 {
            edges.onPull?([.right, .top], CGSize(width: CGFloat(step) * 13, height: -CGFloat(step) * 9))
            let field = place(of: controller.content.composer)
            try expect(abs(field.midX - panel.surfaceFrame.midX) <= 1 && field.width == AIChatPlacement.barWidth, "the message field is at \(field) in \(panel.surfaceFrame)")
            guard let text = texts.last else { continue }
            let column = place(of: text)
            try expect(column.minX > panel.surfaceFrame.minX && column.maxX < panel.surfaceFrame.maxX, "text is at \(column) in \(panel.surfaceFrame)")
        }
        edges.onPull?([.right, .top], nil)
        // Comes whenever a display gets lighter or darker, too.
        NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: NSApp)
        try await settle()
        let after = panel.surfaceFrame
        try expect(abs(after.width - before.width - 156) <= 2 && abs(after.height - before.height + 108) <= 1, "pulled to \(after.size), the window was \(before.size)")
        try await pictures("resized")
        controller.place(on: screen)
        try expect(panel.surfaceFrame == after, "the new size was forgotten: \(panel.surfaceFrame) instead of \(after)")
        AIChatPlaces.save(AIChatPlacement(in: screen.visibleFrame), on: screen)
        controller.place(on: screen)
    }

    /// The smallest window holds everything.
    private func narrow() async throws {
        guard let screen = panel.screen else { return }
        startOver()
        let word = String(repeating: "https://example.com/a-very-long-address/", count: 6)
        try await ask(word, .text(AIChatWindowCheck.codeAnswer + "\n\n" + word))
        let place = AIChatPlacement(in: screen.visibleFrame)
        AIChatPlaces.save(AIChatPlacement(anchor: place.anchor, size: AIChatPlacement.minimumSize), on: screen)
        controller.place(on: screen)
        try await settle()
        try expect(panel.surfaceFrame.size == AIChatPlacement.minimumSize, "the smallest window is \(panel.surfaceFrame.size)")
        try await pictures("smallest")
        for text in texts where !(text is AIChatCodeTextView || text is AIChatTableTextView) {
            let frame = text.convert(text.bounds, to: controller.content)
            try expect(frame.minX >= 0 && frame.maxX <= panel.surfaceFrame.width, "text reaches from \(frame.minX) to \(frame.maxX) in a window \(panel.surfaceFrame.width) wide")
            guard let layoutManager = text.layoutManager, let container = text.textContainer else { continue }
            let needed = ceil(layoutManager.usedRect(for: container).maxY)
            try expect(abs(frame.height - needed) <= 1, "“\(text.string.suffix(20))” is \(frame.height) high and needs \(needed)")
        }
        standIn.script = [.call(AIToolCall(tool: "write_clipboard", parameters: ["text": .string(word)])), .text("完成了。")]
        write("记下来")
        model.submit()
        for _ in 0..<300 where model.thread.approvals.isEmpty { try await settle(10) }
        try await settle()
        try await pictures("smallest-approval")
        model.confirm(.allow)
        try await answered()
        AIChatPlaces.save(place, on: screen)
        controller.place(on: screen)
    }

    // MARK: - Text

    /// Marks of Markdown never show, at no point of an answer.
    private func streaming() async throws {
        startOver()
        for source in [AIChatWindowCheck.answer, AIChatWindowCheck.codeAnswer] {
            var pieces: [AIChatWindowCheck.StandInModel.Step] = []
            var rest = Substring(source)
            while !rest.isEmpty {
                pieces.append(.text(String(rest.prefix(7))))
                pieces.append(.pause(4))
                rest = rest.dropFirst(7)
            }
            standIn.script = pieces
            write("写")
            model.submit()
            var looks = 0
            while model.thread.isAnswering {
                try await settle(12)
                looks += 1
                try checkMarks()
            }
            try await settle()
            try checkMarks()
            try expect(looks > 20, "the answer was looked at only \(looks) times")
            for view in texts where view is AIChatCodeTextView {
                let widest = view.string.split(separator: "\n").map { ($0 as NSString).size(withAttributes: [.font: NSFont.monospacedSystemFont(ofSize: 12.5, weight: .regular)]).width }.max() ?? 0
                try expect(view.frame.width < max(widest, 624) + 60, "code with lines up to \(widest) is \(view.frame.width) wide")
            }
        }
        try await following()
    }

    /// A conversation that grows stays at its end until the person turns away from it.
    private func following() async throws {
        let paragraphs = (1...12).map { "第 \($0) 段，说的是同一件事。" }.joined(separator: "\n\n")
        standIn.script = [.text(paragraphs), .hold, .text("\n\n" + paragraphs), .hold, .text("\n\n结束。")]
        write("多写一点")
        let first = try await submitAndWaitForHold()
        try await settle(900)
        guard let scroller = model.scroller, let scrollView = scroller.scrollView, let content = scrollView.documentView else {
            throw AIChatWindowCheck.Failure(description: "the conversation does not scroll")
        }
        func distance() -> CGFloat { content.frame.height - scrollView.contentView.bounds.maxY }
        try expect(abs(distance()) < 1, "the end is \(distance()) points away while it is written")
        scroller.page(-1)
        let position = scrollView.contentView.bounds.minY
        try standIn.goOn(first)
        let second = try await standIn.waitForHold(after: first)
        try await settle(900)
        try expect(scrollView.contentView.bounds.minY == position, "the conversation moved away under the person's eyes")
        try expect(scroller.isAway, "there is no way back to the end")
        try await pictures("away-from-end")
        scroller.scrollToEnd()
        try standIn.goOn(second)
        try await answered()
        try expect(abs(distance()) < 1, "after coming back the end is \(distance()) points away")
        try expect(!scroller.isAway, "the way back is still offered at the end")
        try expect(scrollView.verticalScroller is AIChatScrollBar, "the conversation has another scroll bar than the message field")
    }

    private func checkMarks() throws {
        for view in texts where !(view is AIChatCodeTextView) {
            for mark in ["**", "`", "](", "# ", "> ", "[x]", "[ ]", "---", "|"] where view.string.contains(mark) {
                throw AIChatWindowCheck.Failure(description: "“\(mark)” shows in “\(view.string.suffix(60))”")
            }
        }
    }

    /// An input method that is still composing neither sends nor loses anything.
    private func composing() async throws {
        startOver()
        let field = controller.content.composer.field
        let everywhere = NSRange(location: NSNotFound, length: 0)
        field.setMarkedText("ni hao", selectedRange: NSRange(location: 6, length: 0), replacementRange: everywhere)
        try expect(field.hasMarkedText() && model.hasText, "the field does not see what is being composed")
        field.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        try expect(model.thread.isEmpty, "Return sent a message that was still being composed")
        try expect(field.string.contains("ni hao"), "Return lost what was being composed")
        field.setText("")
        field.setMarkedText("ni hao", selectedRange: NSRange(location: 6, length: 0), replacementRange: everywhere)
        field.insertText("你好", replacementRange: everywhere)
        try expect(field.string == "你好" && !field.hasMarkedText(), "the field has “\(field.string)” instead of 你好")
        standIn.script = [.text("你好，有什么事？")]
        field.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        try expect(model.thread.lastMessage?.message.content.text == "你好", "Return did not send the message")
        try expect(field.string.isEmpty && !model.canSend, "the message is still in the field")
        try await answered()
        // Up in the empty field takes the last message back.
        field.doCommand(by: #selector(NSResponder.moveUp(_:)))
        try expect(model.edited != nil && field.string == "你好", "up does not edit the last message")
        field.insertText("，再见", replacementRange: everywhere)
        standIn.script = [.text("再见。")]
        field.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        try await answered()
        try expect(model.thread.items.count == 2 && model.thread.lastMessage?.message.content.text == "你好，再见", "the edited message did not take the place of the first")
        try expect(model.thread.conversation?.messages.count == 2, "the chat kept \(model.thread.conversation?.messages.count ?? 0) messages")
        try expect(model.edited == nil, "the message is still being edited")
    }

    private func keys() async throws {
        startOver()
        try await ask("你好", .text("好的。"))
        try expect(press("s", [.command, .control]) && model.isHistoryShown, "⌃⌘S does not show the history")
        try expect(press("f") && model.isHistoryShown, "⌘F does not search")
        try await settle()
        try expect((panel.firstResponder as? NSText)?.delegate === model.searchField, "⌘F leaves the keyboard with \(String(describing: panel.firstResponder))")
        model.leaveSearch()
        try expect(panel.firstResponder === model.field, "leaving the search does not bring the keyboard back")
        try expect(press("s", [.command, .control]) && !model.isHistoryShown, "⌃⌘S does not hide the history")

        standIn.script = [.text("一"), .hold]
        write("再来")
        _ = try await submitAndWaitForHold()
        try await settle()
        try expect(press("."), "⌘. is not taken")
        try await answered()
        try expect(model.thread.lastAnswer?.state == .interrupted, "⌘. does not stop the answer")
        standIn.script = [.text("二")]
        try expect(press("r"), "⌘R is not taken")
        try await answered()
        try expect(model.thread.lastAnswer?.text == "二", "⌘R does not answer again")

        for (modifiers, isAllowed, staysAllowed) in [([.command], true, false), ([.command, .option], true, true)] as [(NSEvent.ModifierFlags, Bool, Bool)] {
            for isSecond in [false, true] {
                standIn.script = [.call(AIToolCall(tool: "write_clipboard", parameters: ["text": .string("check \(isSecond) \(staysAllowed)")])), .text("好")]
                write("写入")
                model.submit()
                try await settle(400)
                let isAsked = !model.thread.approvals.isEmpty
                try expect(isAsked == !(isSecond && staysAllowed), isAsked ? "it asks again after ⌥⌘↩" : "it does not ask")
                if isAsked { try expect(press("\r", modifiers), "Return is not taken") }
                try await answered()
                guard case .tool(let call)? = model.thread.lastAnswer?.parts.first else { throw AIChatWindowCheck.Failure(description: "no tool is shown") }
                try expect((AIToolPresentation(call).state == .done) == isAllowed, "the answer to the question did not arrive")
            }
        }
        standIn.script = [.call(AIToolCall(tool: "create_nothing", parameters: [:])), .text("好")]
        try expect(press("n") && model.thread.isEmpty, "⌘N does not start a new chat")
        standIn.script = [.call(AIToolCall(tool: "write_clipboard", parameters: ["text": .string("no")])), .text("好")]
        write("写入")
        model.submit()
        try await settle(400)
        controller.content.composer.field.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        try await answered()
        guard case .tool(let call)? = model.thread.lastAnswer?.parts.first else { throw AIChatWindowCheck.Failure(description: "no tool is shown") }
        try expect(AIToolPresentation(call).state == .denied && panel.isVisible, "Escape does not say no to a question")
    }

    /// Presses a key with the command key.
    private func press(_ key: String, _ modifiers: NSEvent.ModifierFlags = .command) -> Bool {
        guard let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
            context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: 0
        ) else { return false }
        return panel.performKeyEquivalent(with: event)
    }

    /// The symbols below an answer are there with all of their area, down to the lower edge.
    private func symbols() async throws {
        startOver()
        try await ask("你好", .text("第一次。"))
        guard let text = texts.last(where: { $0.string == "第一次。" }) else { throw AIChatWindowCheck.Failure(description: "the answer is not shown") }
        let frame = text.convert(text.bounds, to: controller.content)
        standIn.script = [.text("第二次。")]
        // The fourth one answers again.
        click(NSPoint(x: frame.minX - 7 + 30 * 3 + 14, y: frame.minY - 8 - 28 + 3))
        try await settle()
        try await answered()
        try expect(model.thread.lastAnswer?.text == "第二次。", "the lower part of a symbol below an answer cannot be clicked")
    }

    /// Nothing moves the buttons of the message field, and its caret is never cut or blue.
    private func fields() async throws {
        let composer = controller.content.composer
        func buttons() -> CGRect? { composer.subviews.first { $0 is AIChatHostingView<AIChatComposerButtons> }.map(place) }
        startOver()
        let before = buttons()
        for (what, change) in [
            ("a long text", { self.write(String(repeating: "很长的一段话。", count: 30)) }),
            ("something attached", { self.model.attach(AIMessageAttachment.text("附件")) }),
            ("the field being emptied", { composer.field.setText("") })
        ] as [(String, () -> Void)] {
            change()
            try expect(buttons() == before, "\(what) moves the buttons from \(String(describing: before)) to \(String(describing: buttons()))")
            try await settle(60)
            try expect(buttons() == before, "\(what) moves the buttons")
        }
        model.attachments.forEach(model.remove)
        try await ask("你好", .text("好的。"))
        let resting = buttons()
        model.editLast()
        try expect(buttons() == resting, "editing a message moves the buttons")
        model.cancelEditing()

        guard let scrollView = composer.field.enclosingScrollView else { return }
        let caret = composer.field.firstRect(forCharacterRange: NSRange(location: 0, length: 0), actualRange: nil)
        try expect(caret.minX - place(of: scrollView).minX >= 2, "the caret of an empty field is cut off at its left")
        startOver()
        // The way to the history lies where the text would be if there were one.
        let clock = NSPoint(x: composer.frame.maxX - AIChatMetrics.buttonInset - AIChatMetrics.buttonSize * 1.5 - 8 - composer.layoutOfText.modelWidth, y: 28)
        let hit = controller.content.hitTest(controller.content.convert(clock, to: controller.content.superview))
        try expect(!(hit is AIChatField), "the empty message field covers the way to the history")
        click(clock)
        try await settle()
        try expect(model.isHistoryShown, "the way to the history does nothing")
        model.showHistory(false)
        startOver()
        model.search()
        try await settle()
        guard let editor = panel.firstResponder as? NSTextView else { throw AIChatWindowCheck.Failure(description: "the search has no caret") }
        try expect(editor.insertionPointColor == AIChatColors.ink, "the caret of the search is \(String(describing: editor.insertionPointColor))")
        guard let chat = model.history.visibleChats.first else { throw AIChatWindowCheck.Failure(description: "the history is empty") }
        model.history.renamed = chat.id
        try await settle()
        guard let name = panel.firstResponder as? NSTextView else { throw AIChatWindowCheck.Failure(description: "a chat that is renamed has no caret") }
        let color = name.insertionPointColor?.usingColorSpace(.sRGB)
        try expect(color.map { abs($0.redComponent - $0.blueComponent) < 0.02 } ?? false, "the caret of a name is \(String(describing: name.insertionPointColor))")
        model.history.renamed = nil
        model.showHistory(false)
    }

    /// A field that gets another line grows there: nothing in it jumps, and the text is never outside of it.
    private func typing() async throws {
        startOver()
        AIChatMotion.isReducedInCheck = false
        defer { AIChatMotion.isReducedInCheck = true }
        let composer = controller.content.composer
        let field = composer.field
        func firstLine() -> CGPoint {
            let line = field.convert(NSRect(x: AIChatField.caretRoom, y: field.textTop, width: 1, height: AIChatField.line), to: nil)
            return panel.convertPoint(toScreen: CGPoint(x: line.minX, y: line.maxY))
        }
        write("你好，世界")
        composer.layoutSubtreeIfNeeded()
        if let layoutManager = field.layoutManager, let container = field.textContainer {
            layoutManager.ensureLayout(for: container)
            try expect(layoutManager.usedRect(for: container).height == AIChatField.line, "a few words need \(layoutManager.usedRect(for: container).size)")
        }
        field.setText("")
        for isConversation in [false, true] {
            if isConversation {
                standIn.script = [.text("好的。")]
                write("你好")
                model.submit()
                try await answered()
                while controller.advance(by: 1.0 / 60) {}
            }
            for (what, change) in [
                ("a second line", { self.write(String(repeating: "写很多字", count: 12)) }),
                ("a third line", { self.write("\n再来一行") }),
                ("something attached", { self.model.attach(AIMessageAttachment.text("附件")) }),
                ("one line again", {
                    self.model.attachments.forEach(self.model.remove)
                    field.setText("写字")
                })
            ] as [(String, () -> Void)] {
                let before = (text: firstLine(), height: composer.frame.height, frame: panel.surfaceFrame)
                change()
                var (steps, last) = (0, before.text)
                while controller.advance(by: 1.0 / 60), steps < 60 {
                    steps += 1
                    let now = firstLine()
                    try expect(abs(now.x - last.x) < 14 && abs(now.y - last.y) < 22, "with \(what) the text jumps from \(last) to \(now)")
                    try expect(place(of: composer).maxY - now.y >= 8, "with \(what) the text is \(place(of: composer).maxY - now.y) below the edge")
                    try expect(isConversation ? panel.surfaceFrame == before.frame : panel.surfaceFrame.height == composer.frame.height, "with \(what) the window is \(panel.surfaceFrame)")
                    last = now
                }
                try expect(steps > 4 && steps < 30, "\(what) took \(steps) frames")
                try expect(composer.frame.height == composer.layoutOfText.height && composer.frame.height != before.height, "with \(what) the field is \(composer.frame.height) high")
            }
        }
        // More than has room is scrolled, and the line that is written stays clear of the edge.
        write("\n" + (1...40).map { "第 \($0) 行" }.joined(separator: "\n"))
        while controller.advance(by: 1.0 / 60) {}
        try await settle(60)
        guard let clip = field.enclosingScrollView?.contentView else { return }
        try expect(abs(field.frame.height - clip.bounds.maxY) < 1, "the line that is written is \(field.frame.height - clip.bounds.maxY) away")
        field.setSelectedRange(NSRange(location: 0, length: 0))
        field.scrollRangeToVisible(field.selectedRange())
        try expect(clip.bounds.minY == 0, "the first line stays \(clip.bounds.minY) above the edge")
        try await removing()
        field.setText("")
        while controller.advance(by: 1.0 / 60) {}
        try await swinging()
    }

    /// What is attached comes and goes above the text: the lines stay where they are, and those that
    /// were scrolled away do not come out in its place.
    private func removing() async throws {
        let composer = controller.content.composer
        guard let clip = composer.field.enclosingScrollView?.superview,
              let extras = composer.subviews.first(where: { $0 is AIChatHostingView<AIChatComposerExtras> }) else { return }
        composer.field.setSelectedRange(NSRange(location: (composer.field.string as NSString).length, length: 0))
        composer.field.scrollRangeToVisible(composer.field.selectedRange())
        func line() -> CGFloat { panel.convertToScreen(composer.field.convert(NSRect(x: 0, y: composer.field.textTop, width: 1, height: 1), to: nil)).maxY }
        for (what, change) in [
            ("attaching", { self.model.attach(AIMessageAttachment.text("附件")) }),
            ("removing", { self.model.attachments.forEach(self.model.remove) })
        ] as [(String, () -> Void)] {
            let before = line()
            change()
            var steps = 0
            while controller.advance(by: 1.0 / 60), steps < 60 {
                steps += 1
                try expect(abs(line() - before) <= 1, "\(what) moves the text by \(line() - before)")
                let overlap = place(of: clip).maxY - place(of: extras).minY
                try expect(extras.isHidden || overlap <= 2 + (1 - extras.alphaValue) * 20, "\(what) leaves the text \(overlap) over what is attached, which is seen by \(extras.alphaValue)")
            }
            try expect(steps > 4, "\(what) took \(steps) frames")
        }
    }

    /// What a tool returned unrolls below its line, which stays under the pointer, and rolls up again.
    private func opening() async throws {
        startOver()
        AIChatMotion.isReducedInCheck = false
        defer { AIChatMotion.isReducedInCheck = true }
        let output = AIJSONValue.object(["ok": .bool(true), "text": .string((1...40).map { "opened \($0)" }.joined(separator: "\n"))])
        // The answer nearly fills the window, so that the line of the tool is in sight at the end of the conversation.
        guard let visible = panel.screen?.visibleFrame else { return }
        let paragraphs = Int((AIChatPlacement(in: visible).size.height - 190) / 32)
        standIn.script = [.call(AIToolCall(tool: "read_clipboard", parameters: [:], result: output)), .text(String(repeating: "一行回答。\n\n", count: paragraphs))]
        write("打开工具")
        model.submit()
        try await answered()
        try await settle(600)
        guard let bubble = texts.last(where: { $0.string == "打开工具" }) else { throw AIChatWindowCheck.Failure(description: "the message is not shown") }
        func opened() -> NSView? { texts.last { $0.string.contains("opened 40") } }
        let end = place(of: bubble)
        // At the end of the conversation, and with all the room there is below the line.
        for hasRoom in [false, true] {
            if hasRoom {
                model.scroller?.page(-1)
                try await settle(300)
            }
            let before = place(of: bubble)
            for isOpening in [true, false] {
                var last = place(of: bubble).minY
                try await openTool(after: "打开工具")
                for _ in 0..<30 {
                    let now = place(of: bubble).minY
                    try expect(isOpening ? now >= last - 1 : now <= last + 1, "the line goes back and forth: \(last) → \(now)")
                    last = now
                    try await settle(16)
                }
                if isOpening {
                    guard let opened = opened() else { throw AIChatWindowCheck.Failure(description: "the tool does not open") }
                    let visible = opened.visibleRect.height
                    try expect(visible > 180, "only \(visible) of what was opened is in sight")
                    if hasRoom { try expect(abs(last - before.minY) <= 1, "the line moved by \(last - before.minY)") }
                } else {
                    try expect(opened() == nil, "what was closed is still there")
                    try expect(abs(last - before.minY) <= 1, "closed, the line is \(last - before.minY) away")
                }
            }
        }
        model.scrollToEnd()
        try await settle(600)
        try expect(abs(place(of: bubble).minY - end.minY) <= 1, "the end is not where it was")
    }

    /// The attachments are pushed sideways and come back by themselves, in one go.
    private func swinging() async throws {
        startOver()
        model.attach(AIMessageAttachment.text("附件"))
        while controller.advance(by: 1.0 / 60) {}
        try await settle(100)
        guard let row = attachmentRow else { throw AIChatWindowCheck.Failure(description: "there is no row of attachments") }
        let pushed = await push(by: [4, 14, 30, 46, 40, 26], resting: 150).value
        try expect(pushed > 70, "pushed and held, the attachments are \(pushed) away")
        try await settle(1_200)
        try expect(row.slide.offset == 0 && !row.slide.isSwinging, "let go, the attachments stay \(row.slide.offset) away")
        // More than fits is not squeezed: it goes on beyond the edge, and what came last is in sight.
        for number in 1...5 { model.attach(AIMessageAttachment.text("第 \(number) 个附件，名字长到放不下那么多")) }
        while controller.advance(by: 1.0 / 60) {}
        try await settle(1_200)
        try expect(row.slide.limit > 400 && row.slide.offset == row.slide.limit, "six attachments go on for \(row.slide.limit), and \(row.slide.offset) of that is out of sight")
        model.attachments.dropFirst(2).forEach(model.remove)
        try await settle(1_200)
        try expect(row.slide.offset == 0 && row.slide.limit == 0, "two attachments leave a gap of \(row.slide.offset)")
        model.attachments.forEach(model.remove)
        while controller.advance(by: 1.0 / 60) {}
    }

    // MARK: - What goes with a message

    /// Menus open in their own window, take the pointer and the keys, and go away when they were used.
    private func menus() async throws {
        startOver()
        let buttons = controller.content.composer.frame
        guard let visible = panel.screen?.visibleFrame else { return }
        try finding()
        try await openMenu(NSPoint(x: buttons.minX + 28, y: 28))
        guard let first = AIChatMenu.last?.levels.first else { throw AIChatWindowCheck.Failure(description: "the add button opens nothing") }
        try expect(visible.contains(first.frame), "the menu is at \(first.frame) on a screen of \(visible)")
        // The second entry shows the history.
        press(line: 1, of: first)
        try await settle(400)
        try expect(model.isHistoryShown, "choosing an entry of the menu does nothing")
        try expect(panel.childWindows?.isEmpty ?? true, "the menu stays after it was used")
        model.showHistory(false)
        try await settle(400)
        try await submenus(visible)
    }

    /// What is behind an entry is found like everything else, under its own name and that of the entry.
    private func finding() throws {
        var chosen = ""
        let menu = SettingsMenuModel(entries: [
            .item("Opus", isChecked: true) { chosen = "Opus" }, .item("Sonnet") { chosen = "Sonnet" },
            .submenu("More", searchName: "Claude", .entries { [.item("Opus") {}, .item("Sonnet") {}, .item("Haiku") { chosen = "Haiku" }] }),
            .separator,
            .submenu("Cursor", .entries { [.item("Gemini Flash") {}] }),
            .submenu("Gemini", .entries { [.note("About them"), .item("Pro") { chosen = "Gemini Pro" }, .item("Sonnet") { chosen = "Gemini Sonnet" }] })
        ])
        func found(_ query: String) -> [String] {
            menu.query = query
            return menu.visibleIndices.map { [menu.entries[$0].title, menu.entries[$0].value].compactMap { $0 }.joined(separator: " – ") }
        }
        try expect(found("") == ["Opus", "Sonnet", "More", "", "Cursor", "Gemini"], "a menu shows \(found(""))")
        try expect(found("gemini") == ["Pro – Gemini", "Sonnet – Gemini", "Gemini Flash – Cursor"], "“gemini” finds \(found("gemini"))")
        try expect(found("gemini pro") == ["Pro – Gemini"], "“gemini pro” finds \(found("gemini pro"))")
        try expect(found("sonnet") == ["Sonnet", "Sonnet – Gemini"], "“sonnet” finds \(found("sonnet"))")
        try expect(found("claude") == ["Haiku – Claude"], "“claude” finds \(found("claude"))")
        menu.query = "pro gem"
        menu.choose(menu.highlighted ?? 0)
        try expect(chosen == "Gemini Pro", "choosing what was found chose “\(chosen)”")
    }

    /// Every symbol says what it is for, on the screen and clear of itself.
    private func tipping() async throws {
        startOver()
        try await ask("你好", .text("好的。"))
        guard let visible = panel.screen?.visibleFrame else { return }
        let places = tips
        try expect(places.count >= 9, "only \(places.compactMap(\.tip?.title)) have tips")
        for place in places {
            AIChatTips.shared.rest(at: place)
            for _ in 0..<150 where AIChatTips.shared.window == nil { try await settle(20) }
            guard let window = AIChatTips.shared.window else { throw AIChatWindowCheck.Failure(description: "“\(place.tip?.title ?? "")” says nothing") }
            let frame = window.frame.insetBy(dx: AIChatMetrics.shadowInset, dy: AIChatMetrics.shadowInset)
            let button = self.place(of: place)
            let isAside = abs(frame.midX - button.midX) > 1 && frame.minX > visible.minX + 8 && frame.maxX < visible.maxX - 8
            try expect(visible.contains(frame) && !frame.intersects(button) && !isAside, "the tip “\(place.tip?.title ?? "")” is at \(frame), its button at \(button)")
        }
        AIChatTips.shared.leave(places[places.count - 1])
        try expect(AIChatTips.shared.window == nil && panel.childWindows?.isEmpty ?? true, "a tip stays after the pointer has left")
        try await openMenu(NSPoint(x: controller.content.composer.frame.minX + 28, y: 28))
        AIChatTips.shared.rest(at: places[0])
        try await settle(800)
        try expect(AIChatTips.shared.window == nil, "a tip covers an open menu")
        AIChatTips.shared.leave(places[0])
        AIChatMenu.last?.close()
        try await settle(300)
    }

    private func press(line: CGFloat, of menu: AIChatMenuLevel) {
        let inset = AIChatMetrics.shadowInset
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = NSEvent.mouseEvent(
                with: type, location: NSPoint(x: inset + 60, y: inset + menu.frame.height - SettingsMenuMetrics.padding - SettingsMenuMetrics.rowHeight * (line + 0.5)),
                modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: menu.window.windowNumber, context: nil, eventNumber: 0,
                clickCount: 1, pressure: 1
            )
            if let event { menu.window.sendEvent(event) }
        }
    }

    /// Resting on an entry opens what belongs to it, and crossing others on the way there does not close it.
    private func submenus(_ visible: CGRect) async throws {
        try await openMenu(NSPoint(x: controller.content.composer.frame.maxX - 90, y: 28))
        guard let menu = AIChatMenu.last, menu.isOpen, let models = menu.levels.first, let entries = models.model?.entries,
              let effort = entries.firstIndex(where: { $0.submenu != nil }), let permissions = entries.lastIndex(where: { $0.submenu != nil }) else {
            throw AIChatWindowCheck.Failure(description: "the model button opens nothing")
        }
        var pointer = CGPoint(x: models.frame.midX, y: models.frame.minY + 45)
        menu.pointer = { pointer }
        models.model?.pointerEntered(effort)
        try await settle(300)
        guard menu.levels.count == 2 else { throw AIChatWindowCheck.Failure(description: "resting on an entry opens nothing") }
        let efforts = menu.levels[1]
        try expect(!efforts.frame.intersects(models.frame), "the submenu covers its menu")
        try expect(visible.contains(efforts.frame), "the submenu is at \(efforts.frame) on a screen of \(visible)")
        try await pictures("effort-menu")
        // Over to the middle of the submenu, across another entry.
        let goal = CGPoint(x: efforts.frame.midX, y: efforts.frame.midY)
        pointer = CGPoint(x: pointer.x + (goal.x - pointer.x) / 5, y: pointer.y + (goal.y - pointer.y) / 5)
        models.model?.pointerEntered(permissions)
        pointer = goal
        try await settle(400)
        try expect(
            menu.levels.count == 2 && menu.levels[1] === efforts,
            "the submenu at \(efforts.frame) closes while the pointer is on its way to it from the menu at \(models.frame), which leaves \(menu.levels.count) open"
        )
        // Straight down, the entry below is meant.
        pointer = CGPoint(x: models.frame.midX, y: models.frame.minY + 45)
        models.model?.pointerEntered(effort)
        pointer.y -= 30
        models.model?.pointerEntered(permissions)
        try await settle(300)
        try expect(menu.levels.count == 2 && menu.levels[1] !== efforts, "resting on another entry leaves the submenu of the first open")
        try await pictures("permission-menu")
        press(line: 1, of: models)
        try await settle(400)
        try expect(AIAccountStore.shared.selection.model == "opus" && !menu.isOpen, "choosing a model chose \(AIAccountStore.shared.selection.model)")
        AIAccountStore.shared.select(AIModelChoice(provider: .claude, model: "opus", effort: "high"))
    }

    private func attaching() async throws {
        startOver()
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("deck-chat-check"))
        defer { pasteboard.releaseGlobally() }
        func take(_ objects: [NSPasteboardWriting]) -> Bool {
            pasteboard.clearContents()
            pasteboard.writeObjects(objects)
            return model.take(from: pasteboard)
        }
        try expect(!take(["一小段文字" as NSString]) && model.attachments.isEmpty, "a short text is attached instead of written")
        try expect(take([String(repeating: "一长段文字。", count: 600) as NSString]) && model.attachments.count == 1, "a long text is not attached")
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("deck-chat-check.txt")
        try "文件里的文字".write(to: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: file) }
        try expect(take([file as NSURL]) && model.attachments.count == 2, "a file is not attached")
        // A message that is sent too early waits for what is still being read.
        standIn.script = [.text("收到。")]
        model.submit()
        try await settle(500)
        try await answered()
        try expect(model.thread.lastMessage?.message.content.attachments.count == 2, "the message went without its attachments")
        try expect(model.attachments.isEmpty, "the attachments are still in the field")
    }

    /// A model that can see gets the picture. One that cannot gets the text in it, also when that only turns out on the way.
    private func seeing() async throws {
        startOver()
        let accounts = AIAccountStore.shared
        let chosen = accounts.selection
        defer { accounts.select(chosen) }
        func look(_ steps: AIChatWindowCheck.StandInModel.Step...) async throws {
            let pasteboard = NSPasteboard(name: NSPasteboard.Name("deck-chat-check"))
            defer { pasteboard.releaseGlobally() }
            pasteboard.clearContents()
            pasteboard.setData(try AIChatWindowCheck.samplePicture(), forType: .png)
            try expect(model.take(from: pasteboard) && model.attachments.count == 1, "a pasted picture is not attached")
            standIn.script = steps
            model.submit()
            try await settle(200)
            // The first text that Vision looks for after a start can take long.
            for _ in 0..<1_200 where model.thread.isAnswering || !model.attachments.isEmpty { try await settle(50) }
        }
        try await look(.text("一张发票。"))
        guard let chat = model.thread.conversation, let picture = chat.messages.first?.content.attachments.first?.picture else {
            throw AIChatWindowCheck.Failure(description: "the picture is not in the chat")
        }
        try expect(standIn.received.last?.seenPictures.first == picture, "the model did not get the picture")
        try expect(standIn.received.last?.serializedTextForProvider().isEmpty == true, "the model got text with it")
        try expect(chat.title == "一张发票。", "a chat that begins with a picture is called “\(chat.title)”")
        let saved = await AIConversationStore.shared.data(of: picture, in: chat.id)
        try expect(saved != nil, "the picture was not saved")
        try await pictures("picture")

        accounts.select(AIModelChoice(provider: .claude, model: "haiku", effort: ""))
        try await look(.refusePictures, .text("合计 1,280 欧元。"))
        let text = standIn.received.filter { $0.role == .user }.map { $0.serializedTextForProvider() }.joined(separator: "\n")
        try expect(model.thread.failure == nil && model.thread.lastAnswer?.text == "合计 1,280 欧元。", "a model that cannot see did not answer: \(model.thread.failure?.text ?? model.thread.lastAnswer?.text ?? "nothing")")
        if try AIChatWindowCheck.canReadPictures() {
            try expect(text.components(separatedBy: "Invoice 2026-114").count == 3, "it did not get the text in both pictures: \(text)")
        }
        // Vision rejects pictures of one or two pixels.
        let found = await AIMessageAttachment.text(in: try AIChatWindowCheck.samplePicture(size: CGSize(width: 1, height: 1)))
        try expect(found.isEmpty, "a picture of one pixel says “\(found)”")
        try expect(!AIModelLimits.seesPictures(.claude, model: "haiku") && AIModelLimits.seesPictures(.claude, model: "opus"), "Deck forgot that it cannot see")

        let folder = AIConversationStore.shared.url(of: picture, in: chat.id).deletingLastPathComponent()
        try await AIService.shared.deleteConversation(id: chat.id)
        try expect(!FileManager.default.fileExists(atPath: folder.path), "the pictures stay after their chat was deleted")
        startOver()
    }

    // MARK: - Chats

    /// A hidden window finishes its answer and shows it when it comes back. Later it starts afresh.
    private func hiding() async throws {
        startOver()
        standIn.script = [.hold, .text("写完了。")]
        write("慢慢写")
        let first = try await submitAndWaitForHold()
        try await settle()
        let thread = model.thread
        controller.hide()
        try await settle(400)
        try expect(!panel.isVisible, "the window is still there")
        try standIn.goOn(first)
        try await answered()
        show()
        try expect(model.thread === thread && thread.lastAnswer?.text == "写完了。", "the answer was lost while the window was hidden")
        controller.hide()
        try await settle(400)
        controller.prepareToShow(at: Date(timeIntervalSinceNow: 60 * 60))
        try expect(model.thread.isEmpty, "an hour later the old chat is still there")
        show()
        // A question brings the window back, and leaves the keyboard where it is.
        standIn.script = [.hold, .call(AIToolCall(tool: "write_clipboard", parameters: ["text": .string("hidden")])), .text("好")]
        write("写入")
        let approval = try await submitAndWaitForHold()
        try await settle()
        controller.hide()
        try await settle(400)
        try standIn.goOn(approval)
        try await settle(500)
        try expect(panel.isVisible && !model.thread.approvals.isEmpty, "a question is asked where nobody sees it")
        model.confirm(.allow)
        try await answered()
        startOver()
        // A new chat does not stop the answer of the one before it.
        standIn.script = [.hold, .text("写完了。")]
        write("慢慢写")
        let newChat = try await submitAndWaitForHold()
        try await settle()
        let left = model.thread
        model.startNew()
        try standIn.goOn(newChat)
        for _ in 0..<200 where left.isAnswering { try await settle(10) }
        try expect(left.lastAnswer?.text == "写完了。", "the answer stopped when another chat was opened")
    }

    /// Chats are found, opened, named and deleted with the keyboard, and a deleted one comes back.
    private func managingHistory() async throws {
        startOver()
        for question in ["第一个问题", "第二个问题", "第三个问题"] {
            model.startNew()
            try await ask(question, .text("好的。"))
        }
        model.search()
        try await settle(500)
        let history = model.history
        try expect(history.visibleChats.prefix(3).map(\.title) == ["第三个问题", "第二个问题", "第一个问题"], "the history shows \(history.visibleChats.prefix(3).map(\.title))")
        guard let search = panel.firstResponder as? NSTextView else { throw AIChatWindowCheck.Failure(description: "the search has no keyboard") }
        search.insertText("第二个", replacementRange: NSRange(location: NSNotFound, length: 0))
        try await settle(500)
        try expect(history.visibleChats.map(\.title) == ["第二个问题"], "the search finds \(history.visibleChats.map(\.title))")
        search.doCommand(by: #selector(NSResponder.moveDown(_:)))
        search.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        try await settle()
        try expect(model.thread.lastMessage?.message.content.text == "第二个问题", "Return does not open the chat that was found")
        try expect(panel.firstResponder === model.field, "the keyboard does not go to the message field of the chat that was opened")
        model.history.query = ""
        try await settle(500)
        try await leavingSearch()

        guard let chat = history.visibleChats.first(where: { $0.title == "第一个问题" }) else { throw AIChatWindowCheck.Failure(description: "a chat is missing") }
        history.renamed = chat.id
        try await settle(400)
        guard let name = panel.firstResponder as? NSTextView, name !== model.field else { throw AIChatWindowCheck.Failure(description: "a chat's name cannot be written") }
        name.selectAll(nil)
        name.insertText("改过的名字", replacementRange: NSRange(location: NSNotFound, length: 0))
        name.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        try await settle(600)
        try expect(history.visibleChats.contains { $0.id == chat.id && $0.title == "改过的名字" }, "the chat kept its old name")

        history.highlighted = chat.id
        model.deleteHighlighted()
        try expect(!history.visibleChats.contains { $0.id == chat.id } && history.highlighted != nil, "the deleted chat is still shown")
        history.undoDeleting()
        try expect(history.visibleChats.contains { $0.id == chat.id }, "the deleted chat does not come back")
        model.delete(chat)
        history.finishDeleting()
        try await settle(500)
        let found = await AIService.shared.listConversations(query: "改过的名字", cursor: nil, limit: 5)
        try expect(found.items.isEmpty, "the deleted chat is still saved")
        model.showHistory(false)
    }

    /// The search has the keyboard until something else is pressed, whatever that is.
    private func leavingSearch() async throws {
        let bounds = controller.content.bounds
        func isSearching() -> Bool { (panel.firstResponder as? NSText)?.delegate === model.searchField }
        for (what, point) in [
            ("the empty history", NSPoint(x: 100, y: bounds.midY - 80)), ("the empty conversation", NSPoint(x: bounds.maxX - 60, y: bounds.midY)),
            ("the header", NSPoint(x: bounds.maxX - 200, y: bounds.maxY - 28))
        ] {
            model.search()
            try await settle()
            try expect(isSearching(), "the search has no keyboard")
            // Its symbol belongs to it.
            _ = press(NSPoint(x: 24, y: bounds.maxY - 28))
            try await settle()
            try expect(isSearching(), "pressing the symbol of the search ends it")
            _ = press(point)
            try await settle(100)
            try expect(panel.firstResponder === model.field, "pressing \(what) leaves the keyboard with \(String(describing: panel.firstResponder))")
        }
    }

    /// A chat with hundreds of messages opens at once, at its end, and all of it can be reached.
    private func longChat() async throws {
        var chat = AIConversation(provider: .claude, model: "opus")
        chat.title = "很长的对话"
        for index in 1...200 {
            chat.messages.append(.user(text: "问题 \(index)"))
            chat.messages.append(.assistant(text: "回答 \(index)\n\n" + AIChatWindowCheck.answer))
        }
        try await AIService.shared.conversationStore.saveConversation(chat)
        let page = await AIService.shared.listConversations(query: "很长的对话", cursor: nil, limit: 5)
        guard let summary = page.items.first else { throw AIChatWindowCheck.Failure(description: "the long chat was not saved") }
        let start = ContinuousClock.now
        model.open(summary)
        for _ in 0..<400 where !texts.contains(where: { $0.string.contains("回答 200") }) { try await settle(5) }
        let time = ContinuousClock.now - start
        print("CHAT_LONG_OPENED \(time)")
        try expect(time < .seconds(2), "a long chat takes \(time) to open")
        try await settle()
        guard let scroller = model.scroller, let scrollView = scroller.scrollView, let content = scrollView.documentView else { return }
        try expect(abs(content.frame.height - scrollView.contentView.bounds.maxY) < 1, "a long chat does not open at its end")
        for _ in 0..<2_000 where !texts.contains(where: { $0.string == "问题 1" }) {
            scroller.page(-1)
            try await settle(4)
        }
        try expect(texts.contains { $0.string == "问题 1" }, "the beginning of a long chat cannot be reached")
    }
}
#endif
