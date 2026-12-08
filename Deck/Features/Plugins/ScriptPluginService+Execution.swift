// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import JavaScriptCore

private typealias JSGlobalContextGetGroupFunc = @convention(c) (JSGlobalContextRef?) -> JSContextGroupRef?

private typealias JSContextGroupSetExecutionTimeLimitCallback = @convention(c) (JSContextRef?, JSValueRef?) -> Bool

private typealias JSContextGroupSetExecutionTimeLimitFunc = @convention(c) (JSContextGroupRef?, Double, JSContextGroupSetExecutionTimeLimitCallback?, UnsafeMutableRawPointer?) -> Void

private nonisolated enum JSExecutionTimeLimiter {
    nonisolated(unsafe) static let handle: UnsafeMutableRawPointer? = dlopen(
        "/System/Library/Frameworks/JavaScriptCore.framework/JavaScriptCore",
        RTLD_NOW
    )

    nonisolated static let getGroup: JSGlobalContextGetGroupFunc? = {
        guard let handle, let symbol = dlsym(handle, "JSGlobalContextGetGroup") else { return nil }
        return unsafeBitCast(symbol, to: JSGlobalContextGetGroupFunc.self)
    }()

    nonisolated static let setLimit: JSContextGroupSetExecutionTimeLimitFunc? = {
        guard let handle, let symbol = dlsym(handle, "JSContextGroupSetExecutionTimeLimit") else { return nil }
        return unsafeBitCast(symbol, to: JSContextGroupSetExecutionTimeLimitFunc.self)
    }()

    nonisolated static let callback: JSContextGroupSetExecutionTimeLimitCallback = { _, _ in
        true
    }
}

nonisolated private struct ScriptPluginSubprocessResult: Decodable {
    let success: Bool
    let output: String?
    let error: String?
}

nonisolated extension ScriptPluginService {
    
    private func markTaskRunning(_ executionId: String) -> ExecutionState {
        let state = ExecutionState()
        stateLock.lock()
        executionStates[executionId] = state
        stateLock.unlock()
        return state
    }

    private func isTaskRunning(_ executionId: String) -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return executionStates[executionId] != nil
    }

    private func finishTask(_ executionId: String) {
        stateLock.lock()
        executionStates.removeValue(forKey: executionId)
        stateLock.unlock()
    }

    func clearExecutionStates() {
        stateLock.lock()
        let runningStates = Array(executionStates.values)
        executionStates.removeAll()
        stateLock.unlock()
        for state in runningStates {
            state.markInterrupted(reason: .cancelled)
        }
    }

    /// Runs a script transform (with security checks)
    func executeTransform(pluginId: String, input: String) -> ScriptResult {
        if Thread.isMainThread {
            log.warn("executeTransform called on main thread; use executeTransformAsync instead")
            return ScriptResult(
                success: false,
                output: nil,
                error: NSLocalizedString("脚本执行应使用异步 API", comment: "Script execution should use async API")
            )
        }
        return executeTransformInternal(pluginId: pluginId, input: input)
    }

    /// Runs a script transform asynchronously (does not block the caller's thread)
    func executeTransformAsync(pluginId: String, input: String) async -> ScriptResult {
        await withCheckedContinuation { continuation in
            executeTransformInternalAsync(pluginId: pluginId, input: input) { result in
                continuation.resume(returning: result)
            }
        }
    }

    private func pluginForExecution(pluginId: String) -> ScriptPlugin? {
        pluginsLock.lock()
        defer { pluginsLock.unlock() }
        return pluginsById[pluginId]
    }

    private func pluginNotFoundResult() -> ScriptResult {
        ScriptResult(
            success: false,
            output: nil,
            error: NSLocalizedString("找不到此插件。", comment: "Script plugin does not exist")
        )
    }

    private func inputTooLongResult(maxInput: Int) -> ScriptResult {
        ScriptResult(
            success: false,
            output: nil,
            error: String(
                format: NSLocalizedString("输入超过最大长度限制 (%d 字符)", comment: "Script input too long"),
                maxInput
            )
        )
    }

    private func outputTooLongResult() -> ScriptResult {
        ScriptResult(
            success: false,
            output: nil,
            error: String(
                format: NSLocalizedString("输出超过最大长度限制 (%d 字符)", comment: "Script output too long"),
                Const.scriptMaxOutputLength
            )
        )
    }

    private func validateScriptOutput(_ result: ScriptResult) -> ScriptResult {
        if let output = result.output, output.count > Const.scriptMaxOutputLength {
            return outputTooLongResult()
        }
        return result
    }

    private static func scriptExecutionFailedResult() -> ScriptResult {
        ScriptResult(
            success: false,
            output: nil,
            error: NSLocalizedString("执行失败", comment: "Script execution failed")
        )
    }

    private static func scriptInterruptedResult() -> ScriptResult {
        ScriptResult(
            success: false,
            output: nil,
            error: NSLocalizedString("脚本已被中断", comment: "Script interrupted")
        )
    }

    private static func scriptTimeoutResult(timeout: TimeInterval) -> ScriptResult {
        ScriptResult(
            success: false,
            output: nil,
            error: String.localizedStringWithFormat(
                NSLocalizedString("脚本执行超时（超过 %d 秒）\n注意：包含死循环的脚本可能仍在后台运行", comment: "Script execution timeout"),
                Int(timeout)
            )
        )
    }

    private func executeTransformInternal(pluginId: String, input: String) -> ScriptResult {
        let plugin = pluginForExecution(pluginId: pluginId)
        guard let plugin else {
            return pluginNotFoundResult()
        }

        let maxInput = DeckUserDefaults.scriptMaxInputLength
        guard input.count <= maxInput else {
            return inputTooLongResult(maxInput: maxInput)
        }

        let result = executeScriptWithTimeout(plugin: plugin, input: input)
        return validateScriptOutput(result)
    }

    private func executeTransformInternalAsync(
        pluginId: String,
        input: String,
        completion: @escaping @Sendable (ScriptResult) -> Void
    ) {
        let plugin = pluginForExecution(pluginId: pluginId)
        guard let plugin else {
            completion(pluginNotFoundResult())
            return
        }

        let maxInput = DeckUserDefaults.scriptMaxInputLength
        guard input.count <= maxInput else {
            completion(inputTooLongResult(maxInput: maxInput))
            return
        }

        executeScriptWithTimeoutAsync(plugin: plugin, input: input) { [weak self] result in
            guard let self else {
                completion(Self.scriptExecutionFailedResult())
                return
            }
            completion(self.validateScriptOutput(result))
        }
    }

    /// Runs a script with a timeout. On timeout the JS run is interrupted so a runaway loop cannot hold the execution queue.
    private func executeScriptWithTimeout(plugin: ScriptPlugin, input: String) -> ScriptResult {
        let timeout = TimeInterval(DeckUserDefaults.scriptTimeout)
        let executionId = UUID().uuidString
        let executionState = markTaskRunning(executionId)
        
        // Thread-safe container for the result
        final class ResultBox: @unchecked Sendable {
            private let lock = NSLock()
            private var _result: ScriptResult?
            private var _isCompleted = false
            
            var result: ScriptResult? {
                lock.lock()
                defer { lock.unlock() }
                return _result
            }
            
            func setResult(_ r: ScriptResult) {
                lock.lock()
                defer { lock.unlock() }
                if !_isCompleted {
                    _result = r
                }
            }
            
            func markCompleted() {
                lock.lock()
                defer { lock.unlock() }
                _isCompleted = true
            }
        }
        
        let resultBox = ResultBox()
        let semaphore = DispatchSemaphore(value: 0)

        // Run on the execution queue at lower priority so the UI is not affected
        scriptExecutionQueue.async { [weak self] in
            guard let self else {
                semaphore.signal()
                return
            }
            
            guard self.isTaskRunning(executionId) else {
                semaphore.signal()
                return
            }
            
            let result = self.executeScript(
                plugin: plugin,
                input: input,
                executionState: executionState,
                timeout: timeout
            )
            resultBox.setResult(result)
            semaphore.signal()
        }

        let waitResult = semaphore.wait(timeout: .now() + timeout)
        
        resultBox.markCompleted()

        if waitResult == .timedOut {
            // Mark as interrupted (checked by fetch etc.)
            executionState.markInterrupted(reason: .timeout)
            finishTask(executionId)
            
            log.warn("Script \(plugin.id) execution timed out after \(Int(timeout)) seconds.")
            
            return Self.scriptTimeoutResult(timeout: timeout)
        }

        finishTask(executionId)
        return resultBox.result ?? Self.scriptExecutionFailedResult()
    }

    /// Async timeout path used by Swift concurrency callers. Unlike the sync
    /// wrapper above, this never parks a global worker thread while waiting for
    /// the script queue or the timeout deadline.
    private func executeScriptWithTimeoutAsync(
        plugin: ScriptPlugin,
        input: String,
        completion: @escaping @Sendable (ScriptResult) -> Void
    ) {
        let timeout = TimeInterval(DeckUserDefaults.scriptTimeout)
        let executionId = UUID().uuidString
        let executionState = markTaskRunning(executionId)
        let completionBox = ScriptCompletionBox()

        let timeoutWorkItem = DispatchWorkItem { [weak self] in
            executionState.markInterrupted(reason: .timeout)
            self?.finishTask(executionId)
            if completionBox.complete(Self.scriptTimeoutResult(timeout: timeout), using: completion) {
                log.warn("Script \(plugin.id) execution timed out after \(Int(timeout)) seconds.")
            }
        }
        let timeoutWorkItemBox = UncheckedSendable(timeoutWorkItem)

        scriptTimeoutQueue.asyncAfter(deadline: .now() + timeout, execute: timeoutWorkItem)

        scriptExecutionQueue.async { [weak self] in
            guard let self else {
                timeoutWorkItemBox.value.cancel()
                executionState.markInterrupted(reason: .cancelled)
                completionBox.complete(Self.scriptExecutionFailedResult(), using: completion)
                return
            }

            guard self.isTaskRunning(executionId) else {
                timeoutWorkItemBox.value.cancel()
                if executionState.interruptedByTimeout() {
                    return
                }
                completionBox.complete(Self.scriptExecutionFailedResult(), using: completion)
                return
            }

            let result = self.executeScript(
                plugin: plugin,
                input: input,
                executionState: executionState,
                timeout: timeout
            )
            timeoutWorkItemBox.value.cancel()
            self.finishTask(executionId)
            completionBox.complete(result, using: completion)
        }
    }

    /// Runs a script (internal, no security checks)
    private func executeScript(
        plugin: ScriptPlugin,
        input: String,
        executionState: ExecutionState,
        timeout: TimeInterval
    ) -> ScriptResult {
        if let subprocessResult = executeScriptInSubprocess(
            plugin: plugin,
            input: input,
            executionState: executionState,
            timeout: timeout
        ) {
            return subprocessResult
        }

        // A fresh JSContext per run keeps the environment clean; after a timeout the old context is discarded and cannot affect later runs.
        guard let context = createContext(for: plugin, executionState: executionState, timeout: timeout) else {
            return ScriptResult(
                success: false,
                output: nil,
                error: NSLocalizedString("无法创建 JavaScript 环境", comment: "Cannot create JavaScript context")
            )
        }

        guard let transformFunc = context.objectForKeyedSubscript("transform"),
              !transformFunc.isUndefined else {
            return ScriptResult(
                success: false,
                output: nil,
                error: NSLocalizedString("脚本中未定义 transform 函数", comment: "transform function not defined in script")
            )
        }
        
        if executionState.isInterrupted() {
            return ScriptResult(
                success: false,
                output: nil,
                error: NSLocalizedString("脚本已被中断", comment: "Script interrupted")
            )
        }

        let result = transformFunc.call(withArguments: [input])
        
        if executionState.isInterrupted() {
            return ScriptResult(
                success: false,
                output: nil,
                error: NSLocalizedString("脚本已被中断", comment: "Script interrupted")
            )
        }

        if let exception = context.exception {
            let errorMessage = exception.toString() ?? NSLocalizedString("未知错误", comment: "Unknown script error")
            context.exception = nil
            return ScriptResult(success: false, output: nil, error: errorMessage)
        }

        guard let outputString = result?.toString() else {
            return ScriptResult(
                success: false,
                output: nil,
                error: NSLocalizedString("转换结果无效", comment: "Invalid transformed result")
            )
        }

        return ScriptResult(success: true, output: outputString, error: nil)
    }

    /// Runs non-network script plugins in a short-lived JavaScriptCore shell process.
    ///
    /// JavaScriptCore reserves a large VM Gigacage when a JS VM is created. Running
    /// the plugin in `jsc` keeps that reservation out of Deck's long-lived app
    /// process, so the reservation disappears when the child process exits.
    private func executeScriptInSubprocess(
        plugin: ScriptPlugin,
        input: String,
        executionState: ExecutionState,
        timeout: TimeInterval
    ) -> ScriptResult? {
        guard !plugin.requiresNetwork else {
            return nil
        }
        guard let jscURL = Self.javaScriptCoreShellURL() else {
            return nil
        }
        guard let scriptContent = scriptContentForExecution(plugin) else {
            return nil
        }

        let fileManager = FileManager.default
        let tempDirectory = fileManager.temporaryDirectory
            .appendingPathComponent("deck-script-\(UUID().uuidString)", isDirectory: true)

        do {
            try fileManager.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
            defer {
                try? fileManager.removeItem(at: tempDirectory)
            }

            let runnerURL = tempDirectory.appendingPathComponent("runner.js", isDirectory: false)
            let inputURL = tempDirectory.appendingPathComponent("input.txt", isDirectory: false)
            let scriptURL = tempDirectory.appendingPathComponent("plugin.js", isDirectory: false)
            let outputURL = tempDirectory.appendingPathComponent("result.json", isDirectory: false)

            try Self.subprocessRunnerScript.write(to: runnerURL, atomically: true, encoding: .utf8)
            try input.write(to: inputURL, atomically: true, encoding: .utf8)
            try scriptContent.write(to: scriptURL, atomically: true, encoding: .utf8)

            let process = Process()
            process.executableURL = jscURL
            process.arguments = [
                "--destroy-vm",
                runnerURL.path,
                "--",
                inputURL.path,
                scriptURL.path,
                outputURL.path
            ]

            let stderrPipe = Pipe()
            process.standardError = stderrPipe
            process.standardOutput = Pipe()

            try process.run()

            let deadline = Date().addingTimeInterval(max(0.1, timeout))
            var didTimeout = false
            while process.isRunning {
                if executionState.isInterrupted() {
                    process.terminate()
                    return Self.scriptInterruptedResult()
                }
                if Date() >= deadline {
                    didTimeout = true
                    process.terminate()
                    break
                }
                Thread.sleep(forTimeInterval: 0.02)
            }

            if process.isRunning {
                Thread.sleep(forTimeInterval: 0.08)
            }
            if process.isRunning {
                kill(process.processIdentifier, SIGKILL)
            }
            process.waitUntilExit()

            if didTimeout {
                return Self.scriptTimeoutResult(timeout: timeout)
            }

            guard process.terminationStatus == 0 else {
                let stderrData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
                let stderr = String(data: stderrData, encoding: .utf8)?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                return ScriptResult(
                    success: false,
                    output: nil,
                    error: stderr?.isEmpty == false ? stderr : NSLocalizedString("执行失败", comment: "Script execution failed")
                )
            }

            let outputData = try Data(contentsOf: outputURL)
            let decoded = try JSONDecoder().decode(ScriptPluginSubprocessResult.self, from: outputData)
            // The runner script reports its own errors in Chinese; show them in the app's language.
            let message = decoded.error.map { NSLocalizedString($0, comment: "Script runner error") }
            return ScriptResult(success: decoded.success, output: decoded.output, error: message)
        } catch {
            log.warn("Script \(plugin.id) subprocess execution unavailable: \(error.localizedDescription). Falling back to in-process JavaScriptCore.")
            return nil
        }
    }

    private static func javaScriptCoreShellURL() -> URL? {
        let candidates = [
            "/System/Library/Frameworks/JavaScriptCore.framework/Versions/Current/Helpers/jsc",
            "/System/Library/Frameworks/JavaScriptCore.framework/Versions/A/Helpers/jsc"
        ]

        for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
            return URL(fileURLWithPath: path, isDirectory: false)
        }
        return nil
    }

    private static let subprocessRunnerScript = #"""
    (function(commandLineArguments) {
        const inputPath = commandLineArguments[0];
        const scriptPath = commandLineArguments[1];
        const outputPath = commandLineArguments[2];
        const nativeReadFile = readFile;
        const nativeWriteFile = writeFile;

        globalThis.readFile = undefined;
        globalThis.writeFile = undefined;
        globalThis.load = undefined;
        globalThis.quit = undefined;
        globalThis.print = function() {};

        function finish(payload) {
            nativeWriteFile(outputPath, JSON.stringify(payload));
        }

        function utf8Bytes(value) {
            const encoded = encodeURIComponent(String(value));
            const bytes = [];
            for (let i = 0; i < encoded.length; i += 1) {
                if (encoded[i] === "%") {
                    bytes.push(parseInt(encoded.slice(i + 1, i + 3), 16));
                    i += 2;
                } else {
                    bytes.push(encoded.charCodeAt(i));
                }
            }
            return bytes;
        }

        const base64Alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
        function deckBtoa(value) {
            const bytes = utf8Bytes(value);
            let output = "";
            for (let i = 0; i < bytes.length; i += 3) {
                const a = bytes[i];
                const b = i + 1 < bytes.length ? bytes[i + 1] : 0;
                const c = i + 2 < bytes.length ? bytes[i + 2] : 0;
                const triplet = (a << 16) | (b << 8) | c;
                output += base64Alphabet[(triplet >> 18) & 63];
                output += base64Alphabet[(triplet >> 12) & 63];
                output += i + 1 < bytes.length ? base64Alphabet[(triplet >> 6) & 63] : "=";
                output += i + 2 < bytes.length ? base64Alphabet[triplet & 63] : "=";
            }
            return output;
        }

        function deckAtob(value) {
            const clean = String(value).replace(/\s+/g, "");
            const bytes = [];
            for (let i = 0; i < clean.length; i += 4) {
                const c1 = base64Alphabet.indexOf(clean[i]);
                const c2 = base64Alphabet.indexOf(clean[i + 1]);
                const c3 = clean[i + 2] === "=" ? -1 : base64Alphabet.indexOf(clean[i + 2]);
                const c4 = clean[i + 3] === "=" ? -1 : base64Alphabet.indexOf(clean[i + 3]);
                if (c1 < 0 || c2 < 0 || (c3 < 0 && clean[i + 2] !== "=") || (c4 < 0 && clean[i + 3] !== "=")) {
                    throw new Error("Invalid base64 input");
                }
                const triplet = (c1 << 18) | (c2 << 12) | (Math.max(c3, 0) << 6) | Math.max(c4, 0);
                bytes.push((triplet >> 16) & 255);
                if (c3 >= 0) bytes.push((triplet >> 8) & 255);
                if (c4 >= 0) bytes.push(triplet & 255);
            }
            return decodeURIComponent(bytes.map(function(byte) {
                return "%" + byte.toString(16).padStart(2, "0");
            }).join(""));
        }

        const console = {
            log: function() {},
            warn: function() {},
            error: function() {}
        };
        const Deck = {
            shouldStop: function() { return false; },
            checkInterrupt: function() { return false; },
            detectURLs: function(text) {
                return String(text || "").match(/https?:\/\/[^\s<>"']+/g)?.join("\n") || "";
            },
            detectEmails: function(text) {
                return String(text || "").match(/[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}/gi)?.join("\n") || "";
            }
        };
        const fetch = function() {
            throw new Error("fetch is only available for authorized network plugins inside Deck");
        };

        try {
            const input = nativeReadFile(inputPath);
            const source = nativeReadFile(scriptPath);
            const factory = new Function(
                "Deck",
                "console",
                "btoa",
                "atob",
                "fetch",
                source + "\n; return (typeof transform === 'function') ? transform : undefined;\n//# sourceURL=" + scriptPath
            );
            const transform = factory(Deck, console, deckBtoa, deckAtob, fetch);
            if (typeof transform !== "function") {
                finish({ success: false, error: "脚本中未定义 transform 函数" });
                return;
            }

            const result = transform(input);
            if (result && typeof result.then === "function") {
                finish({ success: false, error: "transform(input) 必须同步返回字符串，不能返回 Promise" });
                return;
            }
            if (result === undefined || result === null) {
                finish({ success: false, error: "转换结果无效" });
                return;
            }
            finish({ success: true, output: String(result) });
        } catch (error) {
            finish({ success: false, error: String(error && error.stack ? error.stack : error) });
        }
    })(arguments);
    """#

    private func createContext(
        for plugin: ScriptPlugin,
        executionState: ExecutionState,
        timeout: TimeInterval
    ) -> JSContext? {
        let vm = JSVirtualMachine()
        guard let context = JSContext(virtualMachine: vm) else { return nil }

        if let getGroup = JSExecutionTimeLimiter.getGroup,
           let setLimit = JSExecutionTimeLimiter.setLimit,
           let group = getGroup(context.jsGlobalContextRef) {
            let timeLimit = max(1, timeout)
            setLimit(group, timeLimit, JSExecutionTimeLimiter.callback, nil)
        }

        context.exceptionHandler = { _, exception in
            if let error = exception?.toString() {
                log.error("JS Exception in \(plugin.id): \(error)")
            }
        }

        context.setObject(false, forKeyedSubscript: "__deckInterrupted" as NSString)
        
        // Interrupt-check function: scripts can call it in loops to see whether they should stop
        let checkInterrupt: @convention(block) () -> Bool = { [weak context] in
            let interrupted = executionState.isInterrupted()
            if let context {
                context.setObject(interrupted, forKeyedSubscript: "__deckInterrupted" as NSString)
            }
            return interrupted
        }
        context.setObject(checkInterrupt, forKeyedSubscript: "__deckCheckInterrupt" as NSString)

        // SmartText bridge (URL / Email detection)
        let detectURLs: @convention(block) (String) -> String = { text in
            let urls = SmartTextService.shared.detectURLs(in: text).map { $0.absoluteString }
            return urls.joined(separator: "\n")
        }
        context.setObject(detectURLs, forKeyedSubscript: "__deckDetectURLs" as NSString)

        let detectEmails: @convention(block) (String) -> String = { text in
            let emails = SmartTextService.shared.detectEmails(in: text)
            return emails.joined(separator: "\n")
        }
        context.setObject(detectEmails, forKeyedSubscript: "__deckDetectEmails" as NSString)

        let consoleLog: @convention(block) (String) -> Void = { message in
            log.debug("[JS \(plugin.id)] \(message)")
        }
        context.setObject(consoleLog, forKeyedSubscript: "log" as NSString)

        context.evaluateScript("""
            var console = {
                log: function() { log(Array.prototype.slice.call(arguments).join(' ')); },
                warn: function() { log('WARN: ' + Array.prototype.slice.call(arguments).join(' ')); },
                error: function() { log('ERROR: ' + Array.prototype.slice.call(arguments).join(' ')); }
            };
            
            // Lets long loops check whether they should stop.
            // Usage: while (condition && !Deck.shouldStop()) { ... }
            var Deck = {
                shouldStop: function() { return __deckCheckInterrupt(); },
                checkInterrupt: function() {
                    if (__deckCheckInterrupt()) {
                        throw new Error('Script interrupted by timeout');
                    }
                },
                detectURLs: function(text) { return __deckDetectURLs(String(text || "")); },
                detectEmails: function(text) { return __deckDetectEmails(String(text || "")); }
            };
        """)

        let btoa: @convention(block) (String) -> String = { input in
            return Data(input.utf8).base64EncodedString()
        }
        context.setObject(btoa, forKeyedSubscript: "btoa" as NSString)

        let atob: @convention(block) (String) -> String = { input in
            guard let data = Data(base64Encoded: input),
                  let decoded = String(data: data, encoding: .utf8) else {
                return ""
            }
            return decoded
        }
        context.setObject(atob, forKeyedSubscript: "atob" as NSString)

        if plugin.requiresNetwork && isNetworkAuthorized(pluginId: plugin.id, scriptHash: plugin.scriptHash) {
            setupNetworkAPI(context: context, pluginId: plugin.id, executionState: executionState)
        }

        guard let scriptContent = scriptContentForExecution(plugin) else { return nil }

        context.evaluateScript(scriptContent)

        if context.exception != nil {
            log.error("Script evaluation error in \(plugin.id)")
            return nil
        }

        return context
    }

    private func scriptContentForExecution(_ plugin: ScriptPlugin) -> String? {
        scriptCacheLock.lock()
        let cachedScript = scriptContentCache[plugin.id]
        scriptCacheLock.unlock()
        if let cachedScript {
            return cachedScript
        }

        guard let loaded = readScriptContentFromDisk(for: plugin) else { return nil }
        scriptCacheLock.lock()
        scriptContentCache[plugin.id] = loaded
        scriptCacheLock.unlock()
        return loaded
    }
}
