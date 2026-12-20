// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#if DEBUG
import AppKit

/// The chat window behind the desktop, and what takes it from one state to the next.
@MainActor
final class AIChatStage {
    let standIn: AIChatWindowCheck.StandInModel
    let folder: URL?
    let controller = AIChatWindowController(panel: AIChatWindowCheck.StagePanel.init)
    var model: AIChatModel { controller.model }
    var panel: AIChatWindowCheck.StagePanel { controller.panel as! AIChatWindowCheck.StagePanel }
    private var count = 0

    init(standIn: AIChatWindowCheck.StandInModel, folder: URL?) {
        self.standIn = standIn
        self.folder = folder
    }

    func everything() async throws {
        AIChatMotion.isReducedInCheck = true
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
        // Wherever the person goes meanwhile: a window on another space is not drawn.
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        show()
        try await pictures("bar")
        switch ProcessInfo.processInfo.environment["DECK_MEMOPT_RUN"] {
        case "behavior": return try await behavior()
        case "disclosure": return try await checkToolResults()
        case "measure": return try await measure()
        case "look": return try await look()
        case "film": return try await film()
        default: break
        }
        try await writing()
        try await answers()
        try await tools()
        try await checkToolResults()
        try await approvals()
        try await endings()
        try await history()
        try await sizesAndStyles()
        try await behavior()
    }

    /// A few pictures that show what the window is made of.
    private func look() async throws {
        for question in ["把这段话翻译成英文", "正则表达式怎么匹配邮箱", "周末去哪里玩", "比较三款显示器"] {
            try await ask(question, .text("好的。"))
            model.startNew()
        }
        try await ask("季度总结怎么写", .text(AIChatWindowCheck.answer + "\n\n" + AIChatWindowCheck.codeAnswer))
        model.scroller?.page(-1)
        try await settle()
        let backdrops = [AIChatWindowCheck.Backdrop.light, .white, .grey, .dark]
        try await pictures("conversation", over: backdrops)
        model.scroller?.page(1)
        try await settle()
        scrollViews.forEach { $0.flashScrollers() }
        model.scroller?.scrollView?.verticalScroller?.alphaValue = 1
        model.scroller?.scrollView?.flashScrollers()
        try await pictures("code", over: [.white])
        scrollViews.forEach { $0.flashScrollers() }
        try await pictures("code-dark", over: [.dark])
        model.scroller?.page(-1)
        model.showHistory(true)
        try await settle(600)
        try await pictures("history", over: backdrops)
        model.showHistory(false)
        startOver()
        try await pictures("bar", over: backdrops)
        write("一行字")
        try await pictures("short-text", over: backdrops)
        write(String(repeating: "很长的一段话，写了很多行。", count: 60))
        try await settle()
        controller.content.composer.field.enclosingScrollView?.flashScrollers()
        try await pictures("long-text", over: backdrops)
        model.attach(AIMessageAttachment.text("2026 年第三季度，续费收入增长 12%，新用户 3,400 人。"))
        try await settle()
        try await pictures("attachment", over: backdrops)
    }

    /// Films what moves, to look at frame by frame.
    private func film() async throws {
        guard let folder, let visible = panel.screen?.visibleFrame else { return }
        AIChatMotion.isReducedInCheck = false
        panel.appearance = NSAppearance(named: .aqua)
        panel.sharingType = .readOnly
        for question in ["把这段话翻译成英文", "正则表达式怎么匹配邮箱", "周末去哪里玩", "比较三款显示器"] {
            standIn.script = [.text("好的。")]
            write(question)
            model.submit()
            try await answered()
            model.startNew()
            try await settle(600)
        }
        var area = panel.surfaceFrame.insetBy(dx: -290, dy: -60).union(panel.surfaceFrame.offsetBy(dx: 0, dy: 640)).intersection(visible)
        var backdrop = AIChatWindowCheck.Backdrop.light
        func film(_ name: String, for seconds: Double = 0.9, _ action: () -> Void) async throws {
            try await AIChatWindowCheck.film(of: panel, in: area, over: backdrop, for: seconds, to: folder.appendingPathComponent(name), action)
            try await settle(300)
        }
        panel.alphaValue = 0
        try await film("0-open", for: 0.6) { self.controller.fadeIn() }
        standIn.script = [.text(AIChatWindowCheck.answer)]
        write("季度总结怎么写")
        try await film("1-grow") { self.model.submit() }
        try await answered()
        try await film("2-history-opens") { self.model.showHistory(true) }
        if let chat = model.history.visibleChats.dropFirst(2).first { try await film("2b-deleted", for: 0.6) { self.model.delete(chat) } }
        if let chat = model.history.visibleChats.first(where: { $0.title == "比较三款显示器" }), let shown = model.history.visibleChats.first(where: { $0.id == model.shownChat }) {
            try await film("2c-switch-short", for: 0.5) { self.model.open(chat) }
            try await film("2d-switch-long", for: 0.5) { self.model.open(shown) }
        }
        try await film("3-history-closes") { self.model.showHistory(false) }
        standIn.script = [.call(AIToolCall(tool: "write_clipboard", parameters: ["text": .string("发票抬头：某某科技有限公司")])), .text("完成了。")]
        write("记下来")
        try await film("3b-question") { self.model.submit() }
        model.confirm(.allow)
        try await answered()
        let guide = AIJSONValue.object(["ok": .bool(true), "content": .string((1...40).map { "Line \($0) of the guide" }.joined(separator: "\n"))])
        standIn.script = [.call(AIToolCall(tool: "read_skill_detail", parameters: ["skill_id": .string("smart-rule-writer")], result: guide)), .text(AIChatWindowCheck.answer)]
        write("你能创建一个规则吗？")
        model.submit()
        try await answered()
        model.scroller?.page(-0.5)
        try await settle()
        for name in ["3c-tool-opens", "3d-tool-closes"] {
            try await film(name, for: 0.6) { Task { try? await self.openTool(after: "你能创建一个规则吗？") } }
        }
        try await film("4-fold") { self.model.startNew() }
        try await film("5-history-from-bar") { self.model.showHistory(true) }
        model.showHistory(false)
        try await settle(600)

        // A window that nearly fills the screen folds up.
        guard let screen = panel.screen else { return }
        backdrop = .grey
        AIChatPlaces.save(AIChatPlacement(anchor: CGPoint(x: visible.midX + 118, y: visible.minY + 40), size: CGSize(width: visible.width - 400, height: visible.height - 160)), on: screen)
        controller.place(on: screen)
        area = visible
        try await film("6-large-opens") { self.model.showHistory(true) }
        try await film("7-large-folds") { self.model.showHistory(false) }
        area = panel.surfaceFrame.insetBy(dx: -60, dy: -60).union(panel.surfaceFrame.offsetBy(dx: 0, dy: 320)).intersection(visible)
        write(String(repeating: "写很多字", count: 7))
        try await film("8-second-line", for: 0.6) { self.write("写很多字") }
        try await film("9-third-line", for: 0.6) { self.write("\n再来一行") }
        try await film("10-one-line", for: 0.6) { self.controller.content.composer.field.setText("写很多字") }
        try await film("11-attachment", for: 0.6) { self.model.attach(AIMessageAttachment.text("2026 年第三季度，续费收入增长 12%，新用户 3,400 人。")) }
        try await film("12-swing", for: 1.2) { self.push(by: [4, 14, 30, 46, 40, 26]) }
        try await film("13-without", for: 0.6) { self.model.attachments.forEach(self.model.remove) }
        write(String(repeating: "很长的一段话，写了很多行。", count: 60))
        try await settle(600)
        try await film("14-attachment-long", for: 0.6) { self.model.attach(AIMessageAttachment.text("2026 年第三季度，续费收入增长 12%，新用户 3,400 人。")) }
        try await film("15-without-long", for: 0.6) { self.model.attachments.forEach(self.model.remove) }
        controller.content.composer.field.setText("三个附件")
        for text in ["第一个附件", "第二个附件的名字长一些", "第三个"] { model.attach(AIMessageAttachment.text(text)) }
        try await settle(600)
        try await film("16-one-of-three", for: 0.6) { self.model.remove(self.model.attachments[0]) }
        AIChatPlaces.save(AIChatPlacement(in: visible), on: screen)
    }

    /// The row of attachments in the message field.
    var attachmentRow: AIChatSliding? {
        func find(in view: NSView) -> AIChatSliding? { view as? AIChatSliding ?? view.subviews.lazy.compactMap(find).first }
        return find(in: controller.content.composer)
    }

    /// Pushes the attachments to the left with two fingers, one step in every frame, rests for some milliseconds and lets go.
    /// Returns how far they were away before that.
    @discardableResult
    func push(by steps: [Double], resting: Int = 0) -> Task<CGFloat, Never> {
        func event(_ distance: Double, _ phase: CGScrollPhase) -> NSEvent? {
            let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: 0, wheel2: Int32(-distance), wheel3: 0)
            event?.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
            event?.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(phase.rawValue))
            event?.timestamp = CGEventTimestamp(ProcessInfo.processInfo.systemUptime * 1_000_000_000)
            return event.flatMap(NSEvent.init)
        }
        // To whatever is under the pointer, which hands it on.
        guard let row = attachmentRow, let parent = controller.content.superview,
              let target = controller.content.hitTest(parent.convert(NSPoint(x: row.bounds.minX + 60, y: row.bounds.midY), from: row)) else { return Task { 0 } }
        return Task { @MainActor in
            for (index, step) in steps.enumerated() {
                if let event = event(step, index == 0 ? .began : .changed) { target.scrollWheel(with: event) }
                // The window is laid out anew for many reasons, also while the fingers are there.
                row.needsLayout = true
                try? await Task.sleep(for: .milliseconds(16))
            }
            if resting > 0 { try? await Task.sleep(for: .milliseconds(resting)) }
            let offset = row.slide.offset
            if let event = event(0, .ended) { target.scrollWheel(with: event) }
            return offset
        }
    }

    private func writing() async throws {
        write("帮我写一份季度总结")
        try await pictures("short-text")
        controller.content.composer.field.setText("")
        write("帮我把这个季度的工作写成一份总结，先列结果，再说明原因，最后写下个季度的计划。\n语气平实一些，不要超过五百字。\n\n数据在附件里：")
        try await pictures("long-text")
        model.attach(AIMessageAttachment.text("2026 年第三季度，续费收入增长 12%，新用户 3,400 人。"))
        let bill = FileManager.default.temporaryDirectory.appendingPathComponent("发票.png")
        try AIChatWindowCheck.samplePicture().write(to: bill)
        model.attach([bill, URL(fileURLWithPath: "/System/Library/CoreServices/SystemVersion.plist"), URL(fileURLWithPath: "/System/Library")])
        try await settle(600)
        try? FileManager.default.removeItem(at: bill)
        try await pictures("attachments")
    }

    private func answers() async throws {
        standIn.script = [.hold, .text(String(AIChatWindowCheck.answer.prefix(220))), .hold, .text(String(AIChatWindowCheck.answer.dropFirst(220)))]
        model.remove(model.attachments[3])
        let first = try await submitAndWaitForHold()
        try await settle()
        try await pictures("waiting")
        try standIn.goOn(first)
        let second = try await standIn.waitForHold(after: first)
        try await settle(900)
        try await pictures("streaming")
        try standIn.goOn(second)
        try await answered()
        try expect(model.thread.lastAnswer?.state == .complete && model.thread.lastAnswer?.text == AIChatWindowCheck.answer, "the streaming answer did not finish with its full text")
        try await pictures("markdown")
        try await ask("写个脚本整理剪贴板里的链接", .text(AIChatWindowCheck.codeAnswer))
        try await pictures("code-and-table")
        let lines = (1...30).map { "第 \($0) 行，来自一封很长的邮件。" }.joined(separator: "\n")
        try await ask(lines, .text("这封邮件一共三十行，说的是同一件事。"))
        try await pictures("long-message")
    }

    private func tools() async throws {
        let found = AIJSONValue.object(["ok": .bool(true), "count": .number(2), "items": .array([
            .object(["id": .number(41), "text": .string("Invoice 2026-114, 1,280.00 EUR"), "app": .string("Mail")]),
            .object(["id": .number(38), "text": .string("发票抬头：某某科技有限公司"), "app": .string("Notes")])
        ])])
        let failed = AIJSONValue.object(["ok": .bool(false), "error": .string("The server did not answer.")])
        try await ask(
            "找一下最近的发票",
            .call(AIToolCall(tool: "search_clipboard", parameters: ["query": .string("发票")], result: found)),
            .call(AIToolCall(tool: "web_fetch", parameters: ["url": .string("https://example.com/vat")], result: failed)),
            .text("找到两条和发票有关的记录，金额是 **1,280.00 欧元**。网页没有打开，税率我没能核对。")
        )
        try await pictures("tools")
        try await openTool(after: "找一下最近的发票")
        try await pictures("tool-opened")

        model.attach([URL(fileURLWithPath: "/usr/share/zoneinfo")])
        try await settle(600)
        try await pictures("folder")
        let code = """
            const { entries } = await tools.look_in_folder({ path: "Europe" });
            const { item_id } = await tools.write_clipboard({ text: entries.map(it => it.path).join("\\n"), title: "欧洲时区" });
            return `${entries.length} 个时区，存为 ${item_id}`;
            """
        DeckUserDefaults.aiPermissionMode = .auto
        try await ask("把欧洲的时区存成一条", .call(AIToolCall(tool: AIToolService.scriptTool, parameters: ["code": .string(code)])), .text("存好了，标题是「欧洲时区」。"))
        DeckUserDefaults.aiPermissionMode = .ask
        try await openTool(after: "把欧洲的时区存成一条")
        try await pictures("script")
    }

    /// Opens the first line of the answer, which is under the bubble.
    func openTool(after message: String, wait: Bool = true) async throws {
        guard let bubble = texts.last(where: { $0.string == message }) else { throw AIChatWindowCheck.Failure(description: "the message is not shown") }
        let frame = bubble.convert(bubble.bounds, to: nil)
        click(NSPoint(x: controller.content.composer.frame.minX + 80, y: controller.content.convert(frame.origin, from: nil).y - 9 - AIChatMetrics.itemSpacing - 12))
        if wait { try await settle() }
    }

    func checkToolResults() async throws {
        let acknowledged = AIToolCall(tool: "clipboard_stats", parameters: [:], result: .object(["ok": .bool(true)]))
        try expect(AIChatToolView.text(of: acknowledged).contains("true"), "an acknowledgement expanded to a blank line")
        AIChatMotion.isReducedInCheck = false
        defer { AIChatMotion.isReducedInCheck = true }
        let question = "Show the results"
        let marker = "First visible line"
        for lines in [3, 560] {
            model.startNew()
            let result = AIJSONValue.object(["content": .string(marker + String(repeating: "\nAnother line in the guide", count: lines))])
            let call = AIToolCall(tool: "read_skill_detail", parameters: ["skill_id": .string("guide")], result: result)
            try await ask(question, .call(call), .text("Done"))
            for attempt in 1...3 {
                let start = ContinuousClock.now
                try await openTool(after: question, wait: false)
                var displayed = false
                for _ in 0..<40 {
                    try await settle(16)
                    if let text = texts.first(where: { $0.string.contains(marker) }), text.visibleRect.height > 8,
                       text.layer?.sublayers?.contains(where: { $0.contents != nil && !$0.isHidden && $0.frame.intersects(text.visibleRect) }) == true {
                        displayed = true
                        break
                    }
                }
                let elapsed = (ContinuousClock.now - start) / .milliseconds(1)
                print("TOOL_DISCLOSURE lines=\(lines) open=\(attempt) visible=\(displayed) ms=\(Int(elapsed))")
                try expect(displayed && elapsed < 500, "an expanded tool result stayed blank")
                if attempt == 1 { try await pictures("result-\(lines)", over: [.dark]) }
                try await settle()
                try await openTool(after: question)
            }
        }
    }

    private func approvals() async throws {
        let item = AIChatPasteboard.clip("旧的会议纪要：周三的会改到周五下午三点")
        let id = await DeckSQLManager.shared.insert(item: item, scheduleSemanticEmbedding: false)
        let plugin = AIToolCall(tool: "generate_script_plugin", parameters: [
            "plugin_id": .string("tidy-links"), "plugin_name": .string("Tidy links"),
            "manifest_json": .string(#"{"id":"tidy-links","name":"Tidy links","version":"1.0.0","main":"index.js","permissions":{"network":false}}"#),
            "script_code": .string("function transform(input) {\n  const links = input.split('\\n');\n  return links.map(link => link.trim()).join('\\n');\n}")
        ])
        let patch = """
        *** Begin Patch
        *** Update File: index.js
        @@
         function transform(input) {
           const links = input.split('\\n');
        -  return links.map(link => link.trim()).join('\\n');
        +  const tidy = links.map(link => link.trim()).filter(Boolean);
        +  return [...new Set(tidy)].join('\\n');
         }
        *** End Patch
        """
        let rule = AIToolCall(tool: "generate_smart_rule", parameters: [
            "rule_name": .string("发票归档"),
            "conditions": .array([.object(["type": .string("content_contains"), "text": .string("发票")])]),
            "actions": .array([.object(["type": .string("add_tag"), "value": .string("财务")]), .object(["type": .string("auto_delete"), "minutes": .number(43_200)])])
        ])
        let calls: [(String, AIToolCall)] = [
            ("write", AIToolCall(tool: "write_clipboard", parameters: ["text": .string("发票抬头：某某科技有限公司\n税号：91310000MA1K000000")])),
            ("plugin", plugin),
            ("diff", AIToolCall(tool: "modify_script_plugin", parameters: ["plugin_id": .string("tidy-links"), "patch": .string(patch)])),
            ("rule", rule),
            ("deletion", AIToolCall(tool: "delete_clipboard", parameters: ["item_id": .number(Double(id))]))
        ]
        for (name, call) in calls {
            standIn.script = [.text("好的，我来处理。"), .call(call), .text("完成了。")]
            write("请处理一下")
            model.submit()
            for _ in 0..<300 where model.thread.approvals.isEmpty { try await settle(10) }
            guard let asked = model.thread.approvals.first else {
                throw AIChatWindowCheck.Failure(description: "nothing was asked before \(call.tool): \(model.thread.lastAnswer?.parts as Any)")
            }
            guard AIToolApprovalPreview(asked.call).lines.contains(where: { $0.kind != .label && !$0.text.isEmpty }) else {
                throw AIChatWindowCheck.Failure(description: "the question before \(call.tool) does not say what it is about")
            }
            try await settle()
            try await pictures("approval-" + name)
            model.confirm(.allow)
            try await answered()
        }
    }

    private func endings() async throws {
        try await ask("继续", .text("先说结论：这个季度"), .fail(AIProviderError.httpStatus(429, "rate limited")))
        try await pictures("error")
        model.startNew()
        try await ask("你好", .fail(AIProviderError.httpStatus(401, "unauthorized")))
        try await pictures("account-error")
        model.startNew()
        standIn.script = [.text("这件事要分成三个部分来看，第一部分是"), .hold]
        write("讲讲这件事")
        _ = try await submitAndWaitForHold()
        try await settle(600)
        model.thread.stop()
        try await answered()
        try await pictures("stopped")
        write("")
        model.editLast()
        try await settle()
        try await pictures("editing")
        model.cancelEditing()
    }

    private func history() async throws {
        for question in ["把这段话翻译成英文", "Summarize the release notes", "正则表达式怎么匹配邮箱", "周末去哪里玩"] {
            model.startNew()
            try await ask(question, .text("好的。"))
        }
        model.showHistory(true)
        try await settle(600)
        try await pictures("history")
        model.history.query = "英文"
        try await settle(600)
        try await pictures("history-search")
        model.history.query = ""
        try await settle(600)
        if let chat = model.history.visibleChats.dropFirst(2).first { model.delete(chat) }
        try await settle()
        try await pictures("history-undo")
        model.showHistory(false)
    }

    private func sizesAndStyles() async throws {
        try await settle(400)
        try await rest(on: NSLocalizedString("编辑", comment: "Edit"))
        try await pictures("tip-in-conversation")
        AIChatTips.shared.hide()
        controller.surface.isGlass = false
        try await pictures("reduced-transparency")
        model.startNew()
        try await pictures("reduced-transparency-bar")
        controller.surface.isGlass = true
        model.startNew()
        try await settle()
        let buttons = controller.content.composer.frame
        try await rest(on: NSLocalizedString("历史对话", comment: "AI chat: show the list of chats"))
        try await pictures("tip")
        AIChatTips.shared.hide()
        for (name, button) in [("add-menu", NSPoint(x: buttons.minX + 28, y: 28)), ("model-menu", NSPoint(x: buttons.maxX - 90, y: 28))] {
            try await openMenu(button)
            try await pictures(name)
            AIChatMenu.last?.close()
            try await settle(400)
        }
        try await accountsMenu()
    }

    /// A menu with several accounts, and what a search finds that is behind them.
    private func accountsMenu() async throws {
        func models(_ names: String...) -> SettingsMenuEntry.Submenu { .entries { names.map { .item($0) {} } } }
        let entries: [SettingsMenuEntry] = [
            .item("Claude Fable") {}, .item("Claude Opus", isChecked: true) {}, .item("Claude Sonnet") {}, .item("Claude Haiku") {}, .separator,
            .submenu("Cursor", models("Auto", "Composer 2", "Claude Sonnet 5", "Gemini 3.5 Pro", "GPT-5.5")),
            .submenu("Gemini", models("Gemini 3.5 Pro", "Gemini 3.5 Flash", "Gemini Neo")),
            .item("管理账户…") {}, .separator, .submenu("思考强度", value: "高", models("自动", "低", "中", "高")), .submenu("操作权限", value: "自动", models("每次询问", "自动"))
        ]
        AIChatMenu.last?.toggle(entries, isTrailing: true)
        try await settle(400)
        try await pictures("accounts-menu")
        AIChatMenu.last?.levels.first?.model?.query = "gemini"
        try await settle()
        try await pictures("accounts-menu-search")
        AIChatMenu.last?.close()
        try await settle(400)
    }

    /// Presses a button until its menu is there. It closes when the person goes to another space, as it should.
    func openMenu(_ button: NSPoint) async throws {
        for _ in 0..<5 where AIChatMenu.last?.isOpen != true {
            click(button)
            try await settle(400)
        }
    }

    // MARK: - Steps

    func show() {
        controller.prepareToShow()
        // Not whatever app the person is using.
        model.targetApp = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first
        panel.alphaValue = 1
        // The person's pointer may be over the place where the window hides.
        panel.ignoresMouseEvents = true
        panel.orderFrontRegardless()
        model.focusField()
    }

    func startOver() {
        controller.content.composer.field.setText("")
        model.startNew()
    }

    func write(_ text: String) {
        controller.content.composer.field.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
    }

    func settle(_ milliseconds: Int = 250) async throws {
        try await Task.sleep(for: .milliseconds(milliseconds))
    }

    func submitAndWaitForHold(line: Int = #line) async throws -> Int {
        let before = standIn.holdCount
        model.submit()
        return try await standIn.waitForHold(after: before, line: line)
    }

    func answered(function: String = #function, line: Int = #line) async throws {
        for _ in 0..<400 where model.thread.isAnswering { try await Task.sleep(for: .milliseconds(10)) }
        guard !model.thread.isAnswering else {
            let state = "model paused = \(standIn.isHolding), pending approvals = \(model.thread.approvals.count)"
            throw AIChatWindowCheck.Failure(description: "the answer did not end in \(function) at line \(line) (\(state))")
        }
        try await settle()
    }

    func ask(_ question: String, _ script: AIChatWindowCheck.StandInModel.Step..., function: String = #function, line: Int = #line) async throws {
        try await ask(question, script, function: function, line: line)
    }

    func ask(_ question: String, _ script: [AIChatWindowCheck.StandInModel.Step], function: String = #function, line: Int = #line) async throws {
        standIn.script = script
        write(question)
        model.submit()
        try await answered(function: function, line: line)
    }

    /// Code and tables that are too wide for the conversation.
    private var scrollViews: [NSScrollView] {
        texts.compactMap { $0 is AIChatCodeTextView || $0 is AIChatTableTextView ? $0.enclosingScrollView : nil }
    }

    /// The texts of the conversation, from top to bottom.
    var texts: [AIChatTextView] {
        func find(in view: NSView) -> [AIChatTextView] {
            (view as? AIChatTextView).map { [$0] } ?? view.subviews.flatMap(find)
        }
        return find(in: controller.content).filter { $0.window != nil }.sorted { $0.convert(NSPoint.zero, to: nil).y > $1.convert(NSPoint.zero, to: nil).y }
    }

    /// The places of the window that have a tip.
    var tips: [AIChatTipPlace] {
        func find(in view: NSView) -> [AIChatTipPlace] { (view as? AIChatTipPlace).map { [$0] } ?? view.subviews.flatMap(find) }
        return find(in: controller.content).filter { $0.tip != nil && !$0.isHiddenOrHasHiddenAncestor }
    }

    /// Lets the pointer rest on a place that has a tip of this name.
    func rest(on name: String) async throws {
        guard let place = tips.first(where: { $0.tip?.title == name }) else {
            throw AIChatWindowCheck.Failure(description: "nothing has the tip “\(name)”: \(tips.compactMap(\.tip?.title))")
        }
        AIChatTips.shared.rest(at: place)
        try await settle(800)
    }

    /// Presses and lets go at a point of what is seen of the window, without the pointer.
    func click(_ point: NSPoint) {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = NSEvent.mouseEvent(
                with: type, location: controller.content.convert(point, to: nil), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 1
            )
            if let event { panel.sendEvent(event) }
        }
    }

    /// A picture over a light and one over a dark desktop, or over others.
    func pictures(_ name: String, over backdrops: [AIChatWindowCheck.Backdrop] = [.light, .dark]) async throws {
        guard let folder else { return }
        count += 1
        // Those that are as light or dark as the last ones come first: the system fades from one to the other.
        for backdrop in count.isMultiple(of: 2) ? backdrops.reversed() : backdrops {
            let changes = panel.appearance?.name != backdrop.appearance
            for window in [panel] + (panel.childWindows ?? []) {
                window.appearance = NSAppearance(named: backdrop.appearance)
                window.sharingType = .readOnly
            }
            try await settle(changes ? 1_300 : 300)
            try await AIChatWindowCheck.picture(
                of: panel, over: backdrop, to: folder.appendingPathComponent(String(format: "%02d-%@-%@.png", count, name, backdrop.rawValue))
            )
        }
    }
}
#endif
