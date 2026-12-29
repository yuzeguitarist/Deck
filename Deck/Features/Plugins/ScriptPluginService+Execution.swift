// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CryptoKit
import Darwin
import Foundation

private nonisolated struct PluginRunnerRequest: Encodable {
    let script: String
    let input: String
    let allowFetch: Bool
    let timeout: Double
    let maxOutputLength: Int
}

private nonisolated struct PluginRunnerMessage: Decodable {
    let done: Bool?
    let success: Bool?
    let output: String?
    let error: String?
    let logs: [String]?
    let fetch: Int?
    let url: String?
    let method: String?
    let headers: [String: String]?
    let body: String?
}

private nonisolated struct PluginRunnerFetchReply: Encodable {
    let fetch: Int
    let status: Int
    let statusText: String
    let body: String?
    let error: String?
}

private nonisolated final class PluginRunnerLineReader {
    private let fd: Int32
    private let maxLineBytes: Int
    private var buffer = Data()

    init(fileDescriptor: Int32, maxLineBytes: Int = 4 * 1024 * 1024) {
        self.fd = fileDescriptor
        self.maxLineBytes = maxLineBytes
    }

    func readLine() -> Data? {
        var chunk = [UInt8](repeating: 0, count: 16_384)
        while true {
            if let nl = buffer.firstIndex(of: 0x0A) {
                let line = Data(buffer[..<nl])
                buffer.removeSubrange(...nl)
                return line
            }
            if buffer.count > maxLineBytes {
                return nil
            }
            let n = Darwin.read(fd, &chunk, chunk.count)
            if n < 0 {
                if errno == EINTR { continue }
                return nil
            }
            if n == 0 {
                guard !buffer.isEmpty else { return nil }
                let rest = buffer
                buffer.removeAll()
                return rest
            }
            buffer.append(contentsOf: chunk[0..<n])
        }
    }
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
    func executeTransform(pluginId: String, input: String, ephemeralApprovedHash: String? = nil) -> ScriptResult {
        if Thread.isMainThread {
            log.warn("executeTransform called on main thread; use executeTransformAsync instead")
            return ScriptResult(
                success: false,
                output: nil,
                error: NSLocalizedString("脚本执行应使用异步 API", comment: "Script execution should use async API")
            )
        }
        let execution = Diagnostics.begin(.plugin)
        let result = executeTransformInternal(
            pluginId: pluginId,
            input: input,
            ephemeralApprovedHash: ephemeralApprovedHash
        )
        execution?.finish(result.success ? .success : .failed)
        return result
    }

    /// Runs a script transform asynchronously with Swift task cancellation forwarding (CLI-15).
    func executeTransformAsync(
        pluginId: String,
        input: String,
        ephemeralApprovedHash: String? = nil
    ) async -> ScriptResult {
        let executionId = UUID().uuidString
        let executionState = markTaskRunning(executionId)

        let execution = Diagnostics.begin(.plugin)
        let result: ScriptResult = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                executeTransformInternalAsync(
                    pluginId: pluginId,
                    input: input,
                    executionId: executionId,
                    executionState: executionState,
                    ephemeralApprovedHash: ephemeralApprovedHash
                ) { result in
                    continuation.resume(returning: result)
                }
            }
        } onCancel: { [weak self] in
            executionState.markInterrupted(reason: .cancelled)
            self?.finishTask(executionId)
        }
        if result.success {
            execution?.finish()
        } else if executionState.interruptedByTimeout() {
            execution?.finish(.timeout)
        } else {
            execution?.finish(executionState.isInterrupted() ? .cancelled : .failed)
        }
        return result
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
                NSLocalizedString("脚本执行超时（超过 %d 秒）", comment: "Script execution timeout"),
                Int(timeout)
            )
        )
    }

    private func executeTransformInternal(
        pluginId: String,
        input: String,
        ephemeralApprovedHash: String?
    ) -> ScriptResult {
        guard let plugin = pluginForExecution(pluginId: pluginId) else {
            return pluginNotFoundResult()
        }

        let maxInput = DeckUserDefaults.scriptMaxInputLength
        guard input.count <= maxInput else {
            return inputTooLongResult(maxInput: maxInput)
        }

        let timeout = TimeInterval(DeckUserDefaults.scriptTimeout)
        let executionId = UUID().uuidString
        let executionState = markTaskRunning(executionId)
        defer { finishTask(executionId) }

        let result = executeScriptInSandboxedRunner(
            plugin: plugin,
            input: input,
            executionState: executionState,
            timeout: timeout,
            ephemeralApprovedHash: ephemeralApprovedHash
        )
        return validateScriptOutput(result)
    }

    private func executeTransformInternalAsync(
        pluginId: String,
        input: String,
        executionId: String,
        executionState: ExecutionState,
        ephemeralApprovedHash: String?,
        completion: @escaping @Sendable (ScriptResult) -> Void
    ) {
        guard let plugin = pluginForExecution(pluginId: pluginId) else {
            finishTask(executionId)
            completion(pluginNotFoundResult())
            return
        }

        let maxInput = DeckUserDefaults.scriptMaxInputLength
        guard input.count <= maxInput else {
            finishTask(executionId)
            completion(inputTooLongResult(maxInput: maxInput))
            return
        }

        let timeout = TimeInterval(DeckUserDefaults.scriptTimeout)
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

            guard self.isTaskRunning(executionId), !executionState.isInterrupted() else {
                timeoutWorkItemBox.value.cancel()
                self.finishTask(executionId)
                let result = executionState.interruptedByTimeout()
                    ? Self.scriptTimeoutResult(timeout: timeout)
                    : Self.scriptInterruptedResult()
                completionBox.complete(result, using: completion)
                return
            }

            let result = self.executeScriptInSandboxedRunner(
                plugin: plugin,
                input: input,
                executionState: executionState,
                timeout: timeout,
                ephemeralApprovedHash: ephemeralApprovedHash
            )
            timeoutWorkItemBox.value.cancel()
            self.finishTask(executionId)
            completionBox.complete(self.validateScriptOutput(result), using: completion)
        }
    }

    /// Runs every script plugin inside Deck's App-Sandboxed `DeckPluginRunner` helper (D04 / CLI-07 / CLI-15).
    ///
    /// `DeckPluginRunner` has `com.apple.security.app-sandbox = true` with zero file or network
    /// entitlements and uses only public `JavaScriptCore` (`JSContext`). It exits immediately when
    /// the run ends so JSC's VM Gigacage reservation never stays in Deck's main process.
    private func executeScriptInSandboxedRunner(
        plugin: ScriptPlugin,
        input: String,
        executionState: ExecutionState,
        timeout: TimeInterval,
        ephemeralApprovedHash: String?
    ) -> ScriptResult {
        guard let runnerURL = Self.sandboxedPluginRunnerURL() else {
            log.error("Sandboxed DeckPluginRunner helper is missing; refusing to run plugin \(plugin.id)")
            return ScriptResult(
                success: false,
                output: nil,
                error: NSLocalizedString("插件沙箱运行器不可用，已拒绝执行该插件。", comment: "Sandboxed plugin runner unavailable")
            )
        }
        guard let scriptContent = scriptContentForExecution(plugin) else {
            return ScriptResult(
                success: false,
                output: nil,
                error: NSLocalizedString("无法读取脚本内容", comment: "Cannot read script content")
            )
        }

        // Hash the exact script bytes being handed to DeckPluginRunner to prevent TOCTOU (D03 / CLI-04).
        let executedHash = SHA256.hash(data: Data(scriptContent.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
        let allowFetch = plugin.requiresNetwork && isNetworkAuthorized(
            pluginId: plugin.id,
            scriptHash: executedHash,
            ephemeralApprovedHash: ephemeralApprovedHash
        )

        let process = Process()
        process.executableURL = runnerURL
        process.arguments = []
        process.environment = [:]
        process.currentDirectoryURL = URL(fileURLWithPath: "/", isDirectory: true)

        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        _ = fcntl(stdinPipe.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = FileHandle.nullDevice

        do {
            try process.run()
        } catch {
            log.error("Failed to launch DeckPluginRunner for \(plugin.id): \(error.localizedDescription)")
            return Self.scriptExecutionFailedResult()
        }

        let pid = process.processIdentifier
        let monitor = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .userInitiated))
        let deadline = Date().addingTimeInterval(max(0.2, timeout))
        monitor.schedule(deadline: .now() + .milliseconds(50), repeating: .milliseconds(50))
        monitor.setEventHandler {
            if executionState.isInterrupted() || Date() >= deadline {
                if !executionState.isInterrupted() {
                    executionState.markInterrupted(reason: .timeout)
                }
                kill(pid, SIGKILL)
                monitor.cancel()
            }
        }
        monitor.resume()

        defer {
            monitor.cancel()
            try? stdinPipe.fileHandleForWriting.close()
            try? stdoutPipe.fileHandleForReading.close()
            if process.isRunning {
                kill(pid, SIGKILL)
            }
            process.waitUntilExit()
        }

        let request = PluginRunnerRequest(
            script: scriptContent,
            input: input,
            allowFetch: allowFetch,
            timeout: max(0.5, timeout),
            maxOutputLength: Const.scriptMaxOutputLength
        )
        guard writeJSONLine(request, to: stdinPipe.fileHandleForWriting.fileDescriptor) else {
            return Self.scriptExecutionFailedResult()
        }

        let reader = PluginRunnerLineReader(fileDescriptor: stdoutPipe.fileHandleForReading.fileDescriptor)
        var fetchCalls = 0
        let maxFetchCalls = 16

        while let line = reader.readLine() {
            if executionState.isInterrupted() {
                return executionState.interruptedByTimeout()
                    ? Self.scriptTimeoutResult(timeout: timeout)
                    : Self.scriptInterruptedResult()
            }
            guard let msg = try? JSONDecoder().decode(PluginRunnerMessage.self, from: line) else {
                continue
            }

            if let fetchId = msg.fetch {
                fetchCalls += 1
                let reply: PluginRunnerFetchReply
                if !allowFetch {
                    reply = PluginRunnerFetchReply(fetch: fetchId, status: 0, statusText: "", body: nil, error: "Network access not authorized")
                } else if fetchCalls > maxFetchCalls {
                    reply = PluginRunnerFetchReply(fetch: fetchId, status: 0, statusText: "", body: nil, error: "Too many network requests")
                } else {
                    let result = performSandboxedPluginFetch(
                        urlString: msg.url ?? "",
                        method: msg.method,
                        headers: msg.headers,
                        body: msg.body,
                        pluginId: plugin.id,
                        executionState: executionState
                    )
                    reply = PluginRunnerFetchReply(
                        fetch: fetchId,
                        status: result.status,
                        statusText: result.statusText,
                        body: result.body,
                        error: result.error
                    )
                }
                if !writeJSONLine(reply, to: stdinPipe.fileHandleForWriting.fileDescriptor) {
                    break
                }
                continue
            }

            if msg.done == true {
                if let logs = msg.logs {
                    for entry in logs {
                        log.debug("[JS \(plugin.id)] \(entry)")
                    }
                }
                let localizedError = msg.error.map { NSLocalizedString($0, comment: "Script runner error") }
                return ScriptResult(success: msg.success ?? false, output: msg.output, error: localizedError)
            }
        }

        if executionState.isInterrupted() {
            return executionState.interruptedByTimeout()
                ? Self.scriptTimeoutResult(timeout: timeout)
                : Self.scriptInterruptedResult()
        }
        return Self.scriptExecutionFailedResult()
    }

    private func writeJSONLine<T: Encodable>(_ value: T, to fd: Int32) -> Bool {
        guard var data = try? JSONEncoder().encode(value) else { return false }
        data.append(0x0A)
        return data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return false }
            var written = 0
            while written < raw.count {
                let n = Darwin.write(fd, base.advanced(by: written), raw.count - written)
                if n < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                written += n
            }
            return true
        }
    }

    static func sandboxedPluginRunnerURL() -> URL? {
        let fm = FileManager.default
        let bundled = Bundle.main.bundleURL
            .appendingPathComponent("Contents/Helpers/DeckPluginRunner", isDirectory: false)
        if fm.isExecutableFile(atPath: bundled.path) {
            return bundled
        }
        #if DEBUG
        let sibling = Bundle.main.bundleURL
            .deletingLastPathComponent()
            .appendingPathComponent("DeckPluginRunner", isDirectory: false)
        if fm.isExecutableFile(atPath: sibling.path) {
            return sibling
        }
        #endif
        return nil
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
