// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#if DEBUG
import AppKit

extension MemOptBenchmark {
    /// Run the installed helper and the capture pipeline on the fallback check's isolated clipboard.
    @MainActor
    static func checkScriptClipboard(
        manager: DeckSQLManager, service: ClipboardService, waitForHistory: (String) async throws -> Void
    ) async throws {
        let board = service.pasteboard
        let home = FileManager.default.homeDirectoryForCurrentUser
        guard let isolatedHome = ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"],
              home.resolvingSymlinksInPath().path == URL(fileURLWithPath: isolatedHome).resolvingSymlinksInPath().path,
              board.name != .general else { throw BenchError("script check requires an isolated home and clipboard") }

        let id = UUID().uuidString
        let plugins = ScriptPluginService.shared
        plugins.stopScriptWatchers()
        let folder = plugins.scriptsDirectoryURL.appendingPathComponent(id)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let manifest = #"{"name":"Copy text","main":"index.js","permissions":{"clipboardWrite":true}}"#
        let manifestURL = folder.appendingPathComponent("manifest.json")
        let scriptURL = folder.appendingPathComponent("index.js")
        let script = """
        function transform(input) {
            const text = input.toUpperCase();
            if (input.endsWith("history")) return text;
            if (input.endsWith("pending")) return Promise.resolve(text);
            if (input.endsWith("object")) return { text };
            Deck.writeClipboard("first");
            if (input.endsWith("fail")) throw new Error("failed after write");
            if (input.endsWith("promise")) return Promise.resolve(text);
            if (input.endsWith("split")) return text;
            return Deck.writeClipboard(text);
        }
        """
        try manifest.write(to: manifestURL, atomically: true, encoding: .utf8)
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        let report = ScriptPluginDiagnosticsService.shared.analyzePluginDirectory(at: folder)
        guard !report.hasBlockingIssues else { throw BenchError(report.summary) }
        plugins.loadPlugins()
        guard let plugin = plugins.plugin(by: id) else { throw BenchError("clipboard plugin missing") }

        let rule = SmartRule(name: "Copy text", conditions: [.contentContains("rule")],
                             actions: [.transform(RuleAction.scriptPluginTransformValue(pluginId: id))])
        guard SmartRuleService.shared.importConfirmationDetails(for: [rule]).hasHighRiskAction,
              AIToolService.shared.risk(of: rule) == .destroys else {
            throw BenchError("a rule that can change the clipboard did not warn at approval")
        }
        SmartRuleService.shared.addRule(rule)
        defer { SmartRuleService.shared.deleteRule(id: rule.id) }

        func copy(_ text: String, expecting clipboard: String? = nil, history: String? = nil,
                  marker: NSPasteboard.PasteboardType? = nil, duringRun: () -> Void = {}) async throws {
            board.clearContents()
            guard board.setString(text, forType: .string) else { throw BenchError("could not write rule input") }
            if let marker { board.setData(Data(), forType: marker) }
            await service.checkForChanges()
            duringRun()
            let deadline = ContinuousClock.now + .seconds(DeckUserDefaults.scriptTimeout + 1)
            while !UnfinishedWork.isEmpty {
                guard ContinuousClock.now < deadline else { throw BenchError("rule did not finish") }
                try await Task.sleep(for: .milliseconds(10))
            }
            let saved = await manager.fetchAllBeforeCursor(limit: 1).first
            guard saved?.searchText == (history ?? text.uppercased()) else { throw BenchError("unexpected history after \(text)") }
            guard board.string(forType: .string) == (clipboard ?? text) else {
                throw BenchError("unexpected clipboard after \(text)")
            }
        }

        try await copy("rule unapproved")
        plugins.setPermission(.clipboardWrite, for: plugin, allowed: true)
        guard let hash = plugin.scriptHash, DeckUserDefaults.pluginGrants(for: .clipboardWrite)[id] == hash,
              DeckUserDefaults.pluginGrants(for: .network)[id] == nil else {
            throw BenchError("clipboard authorization was not stored independently for this script")
        }
        // Let the running listener pick up a real copy without calling checkForChanges.
        service.startListening()
        let input = "rule \(UUID().uuidString) café 中文"
        let source = NSPasteboardItem()
        source.setString(input, forType: .string)
        source.setString("<b>\(input)</b>", forType: .html)
        board.clearContents()
        guard board.writeObjects([source]) else { throw BenchError("could not write formatted text") }
        try await waitForHistory(input.uppercased())
        service.stopListening()
        guard board.string(forType: .string) == input.uppercased(), board.data(forType: .html) == nil,
              board.types?.contains(service.deckPasteboardType) == true, service.changeCount == board.changeCount else {
            throw BenchError("rule output was not marked as a Deck write")
        }
        let editor = NSTextView()
        guard editor.readSelection(from: board), editor.string == input.uppercased() else {
            throw BenchError("AppKit did not paste the transformed text")
        }
        let begun = UnfinishedWork.begun
        await service.checkForChanges()
        guard begun == UnfinishedWork.begun else { throw BenchError("rule captured its own write") }
        try await checkScriptCopySources(service: service, waitForHistory: waitForHistory)
        try await copy("rule history")
        try await copy("rule split", expecting: "first")
        let sequence = SmartRule(
            name: "Compose transformations", conditions: [.contentContains("pipeline")],
            actions: [
                .transform(TransformType.trim.stableCode),
                .transform(RuleAction.scriptPluginTransformValue(pluginId: id)),
                .transform(TransformType.lowercase.stableCode)
            ]
        )
        SmartRuleService.shared.addRule(sequence)
        defer { SmartRuleService.shared.deleteRule(id: sequence.id) }
        let original = "  pipeline Café  "
        let queue = PasteQueueService.shared
        queue.isQueueMode = true
        queue.isCollectingCopies = true
        let item = ClipboardItem.makeFromCLI(text: original, tagId: -1)
        queue.handlePasteStackCapture(PasteStackCaptureEvent(item: item, isEphemeral: true, changeCount: board.changeCount))
        let captured = queue.entries.first?.payload.searchText
        queue.closeQueue(style: .immediate)
        var failures: [String] = []
        if captured != "pipeline café" || item.searchText != original {
            failures.append("Paste Stack lost a built-in transform or changed its input")
        }
        do {
            try await copy(original, expecting: "PIPELINE CAFÉ", history: "pipeline café")
        } catch { failures.append(String(describing: error)) }
        guard failures.isEmpty else { throw BenchError(failures.joined(separator: ", ")) }
        DeckUserDefaults.enableLinkPreview = false
        DeckUserDefaults.cleanTrackingParams = true
        let link = "https://example.invalid/rule?keep=value"
        try await copy(link + "&utm_source=test", expecting: link.uppercased(), history: link.uppercased())
        try await copy("rule transient", marker: .transient)
        try await copy("rule fail", history: "rule fail")
        try await copy("rule promise", history: "rule promise")
        try await copy("rule pending", history: "rule pending")
        try await copy("rule object", history: "rule object")
        try await copy("rule first", expecting: "newer copy") {
            board.clearContents()
            board.setString("newer copy", forType: .string)
        }
        try await copy("rule pause") {
            service.isPaused = true
            service.isPaused = false
        }
        var sensitive = rule
        sensitive.actions.append(.markSensitive)
        SmartRuleService.shared.updateRule(sensitive)
        try await copy("rule sensitive")
        SmartRuleService.shared.updateRule(rule)

        let revision = board.changeCount
        let standalone = await plugins.executeTransformAsync(pluginId: id, input: "standalone")
        guard standalone.authorizedClipboardText == "STANDALONE", board.changeCount == revision else {
            throw BenchError("a standalone plugin run did not leave its write to the capture owner")
        }
        plugins.setPermission(.clipboardWrite, for: plugin, allowed: false)
        guard standalone.authorizedClipboardText == nil else { throw BenchError("a pending write outlived its grant") }
        try await copy("rule revoked")
        plugins.setPermission(.clipboardWrite, for: plugin, allowed: true)
        plugins.stopScriptWatchers()
        try (script + "\n").write(to: scriptURL, atomically: true, encoding: .utf8)
        plugins.loadPlugins()
        try await copy("rule edited")
        // Even a matching saved grant cannot replace a missing manifest permission.
        plugins.stopScriptWatchers()
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        let networkOnly = #"{"name":"Copy text","main":"index.js","permissions":{"network":true}}"#
        try networkOnly.write(to: manifestURL, atomically: true, encoding: .utf8)
        plugins.loadPlugins()
        guard let reloaded = plugins.plugin(by: id), reloaded.scriptHash == hash else { throw BenchError("wrong script hash") }
        plugins.setPermission(.network, for: reloaded, allowed: true)
        try await copy("rule undeclared")
        plugins.revokePermissions(for: id)
        guard ScriptPlugin.Permission.allCases.allSatisfy({ DeckUserDefaults.pluginGrants(for: $0)[id] == nil }) else {
            throw BenchError("plugin removal left grants behind")
        }
        print("MEMOPT_SCRIPT_CLIPBOARD_OK")
    }

    @MainActor
    private static func checkScriptCopySources(
        service: ClipboardService, waitForHistory: (String) async throws -> Void
    ) async throws {
        let board = service.pasteboard
        let text = "rule mixed formats"
        let item = NSPasteboardItem()
        guard item.setString(text, forType: .string),
              item.setData(Data(text.utf8), forType: .init("com.apple.traditional-mac-plain-text")) else {
            throw BenchError("could not prepare multiple text formats")
        }
        board.clearContents()
        guard board.writeObjects([item]) else { throw BenchError("could not copy multiple text formats") }
        await service.checkForChanges()
        try await waitForHistory(text.uppercased())
        var failures: [String] = []
        if board.string(forType: .string) != text.uppercased() { failures.append("mixed formats not replaced") }

        // A rule may process the private message in history, but must never publish it over the carrier.
        let hidden = SteganographyService.shared
        let textMessage = "rule private text"
        let imageMessage = "rule private image"
        guard MemOptIsolation.isActive, await SteganographyKeyStore.shared.storePassphrase(UUID().uuidString),
              let cover = await hidden.encode(text: textMessage, asZeroWidthWithCover: "Visible text"),
              let image = await hidden.encode(text: imageMessage, into: CloudSyncCheck.png(side: 64)) else {
            throw BenchError("could not make isolated hidden messages")
        }
        for (type, data, message) in [(PasteboardType.string, Data(cover.utf8), textMessage), (.png, image, imageMessage)] {
            board.clearContents()
            guard board.setData(data, forType: type) else { throw BenchError("could not copy the carrier") }
            let revision = board.changeCount
            await service.checkForChanges()
            try await waitForHistory(message.uppercased())
            if board.changeCount != revision || board.data(forType: type) != data {
                failures.append("rewrote a hidden message in \(type.rawValue)")
            }
        }
        guard failures.isEmpty else { throw BenchError(failures.joined(separator: ", ")) }
    }
}
#endif
