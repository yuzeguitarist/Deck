// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.
// Native preflight diagnostics for Deck JavaScript script plugins.

import Darwin
import Foundation

private struct ScriptPluginDiagnosticsManifest: Decodable {
    let name: String
    let main: String
    let permissions: Permissions?

    struct Permissions: Decodable {
        let network: Bool?
    }
}

private struct SandboxedDiagnoseRequest: Encodable {
    let mode: String
    let script: String
    let input: String
    let allowFetch: Bool
    let timeout: Double
    let maxOutputLength: Int
    let skipSmokeTest: Bool
    let sourceFile: String
}

private struct SandboxedDiagnoseResponse: Decodable {
    let done: Bool?
    let success: Bool?
    let error: String?
    let diagnosticCode: String?
    let diagnosticMessage: String?
    let diagnosticSource: String?
    let diagnosticLine: Int?
    let diagnosticColumn: Int?
}

enum ScriptPluginDiagnosticSeverity: String, Codable, Sendable {
    case error
    case warning
    case info
}

struct ScriptPluginDiagnostic: Codable, Sendable, Equatable {
    let file: String
    let severity: ScriptPluginDiagnosticSeverity
    let code: String
    let message: String
    let line: Int?
    let column: Int?
    let source: String
}

struct ScriptPluginDiagnosticReport: Codable, Sendable, Equatable {
    let diagnostics: [ScriptPluginDiagnostic]

    nonisolated var errorCount: Int {
        diagnostics.reduce(into: 0) { partialResult, diagnostic in
            if diagnostic.severity == .error {
                partialResult += 1
            }
        }
    }

    nonisolated var warningCount: Int {
        diagnostics.reduce(into: 0) { partialResult, diagnostic in
            if diagnostic.severity == .warning {
                partialResult += 1
            }
        }
    }

    nonisolated var hasBlockingIssues: Bool {
        diagnostics.contains(where: { $0.severity == .error })
    }

    nonisolated var summary: String {
        guard !diagnostics.isEmpty else { return "No problems" }

        let preview = diagnostics.prefix(3).map { diagnostic in
            var location = diagnostic.file
            if let line = diagnostic.line {
                location += ":\(line)"
                if let column = diagnostic.column {
                    location += ":\(column)"
                }
            }
            return "\(location) \(diagnostic.message)"
        }

        var parts = ["errors: \(errorCount)"]
        if warningCount > 0 {
            parts.append("warnings: \(warningCount)")
        }
        if diagnostics.count > preview.count {
            parts.append("more: \(diagnostics.count - preview.count)")
        }

        return parts.joined(separator: "，") + "。" + preview.joined(separator: "；")
    }
}

final class ScriptPluginDiagnosticsService {
    static let shared = ScriptPluginDiagnosticsService()

    private let jsTimeoutSeconds: Double = 1.5
    private let smokeTestInput = "Deck preflight smoke test"

    private init() {}

    func analyzePluginDirectory(at pluginDirectory: URL) -> ScriptPluginDiagnosticReport {
        let root = pluginDirectory.standardizedFileURL
        let manifestURL = root.appendingPathComponent("manifest.json", isDirectory: false)
        let manifestPath = "manifest.json"

        var diagnostics: [ScriptPluginDiagnostic] = []
        let manifestData: Data
        do {
            manifestData = try Data(contentsOf: manifestURL)
        } catch {
            diagnostics.append(
                makeDiagnostic(
                    file: manifestPath,
                    severity: .error,
                    code: "manifest.missing",
                    message: "manifest.json is missing",
                    source: "deck.native-json"
                )
            )
            return makeReport(from: diagnostics)
        }

        guard let manifestText = String(data: manifestData, encoding: .utf8) else {
            diagnostics.append(
                makeDiagnostic(
                    file: manifestPath,
                    severity: .error,
                    code: "manifest.encoding",
                    message: "manifest.json is not UTF-8 text",
                    source: "deck.native-json"
                )
            )
            return makeReport(from: diagnostics)
        }

        if let manifestSyntaxDiagnostic = jsonSyntaxDiagnostic(for: manifestText, file: manifestPath) {
            diagnostics.append(manifestSyntaxDiagnostic)
            return makeReport(from: diagnostics)
        }

        let manifest: ScriptPluginDiagnosticsManifest
        do {
            manifest = try JSONDecoder().decode(ScriptPluginDiagnosticsManifest.self, from: manifestData)
        } catch {
            diagnostics.append(
                makeDiagnostic(
                    file: manifestPath,
                    severity: .error,
                    code: "manifest.schema",
                    message: "manifest.json has the wrong structure: \(error.localizedDescription)",
                    source: "deck.native-json"
                )
            )
            return makeReport(from: diagnostics)
        }

        let pluginName = manifest.name.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines)
        if pluginName.isEmpty {
            diagnostics.append(
                makeDiagnostic(
                    file: manifestPath,
                    severity: .error,
                    code: "manifest.name.empty",
                    message: "manifest.name is empty",
                    source: "deck.native-json"
                )
            )
        }

        let mainFile = manifest.main.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines)
        if mainFile.isEmpty {
            diagnostics.append(
                makeDiagnostic(
                    file: manifestPath,
                    severity: .error,
                    code: "manifest.main.empty",
                    message: "manifest.main is empty",
                    source: "deck.native-json"
                )
            )
            return makeReport(from: diagnostics)
        }

        if mainFile.contains("/") || mainFile.contains("\\") || mainFile.contains("..") {
            diagnostics.append(
                makeDiagnostic(
                    file: manifestPath,
                    severity: .error,
                    code: "manifest.main.invalid",
                    message: "manifest.main must be the name of a file in the plugin folder",
                    source: "deck.native-json"
                )
            )
            return makeReport(from: diagnostics)
        }

        let scriptURL = root.appendingPathComponent(mainFile, isDirectory: false).standardizedFileURL
        if !isURL(scriptURL, within: root) {
            diagnostics.append(
                makeDiagnostic(
                    file: manifestPath,
                    severity: .error,
                    code: "manifest.main.escape",
                    message: "manifest.main must not lead out of the plugin folder",
                    source: "deck.native-json"
                )
            )
            return makeReport(from: diagnostics)
        }

        let scriptData: Data
        do {
            scriptData = try Data(contentsOf: scriptURL)
        } catch {
            diagnostics.append(
                makeDiagnostic(
                    file: mainFile,
                    severity: .error,
                    code: "script.missing",
                    message: "The main script is missing: \(mainFile)",
                    source: "deck.native-js"
                )
            )
            return makeReport(from: diagnostics)
        }

        guard let scriptText = String(data: scriptData, encoding: .utf8) else {
            diagnostics.append(
                makeDiagnostic(
                    file: mainFile,
                    severity: .error,
                    code: "script.encoding",
                    message: "The main script is not UTF-8 text",
                    source: "deck.native-js"
                )
            )
            return makeReport(from: diagnostics)
        }

        diagnostics.append(contentsOf: javaScriptRuleDiagnostics(
            for: scriptText,
            file: mainFile,
            requiresNetwork: manifest.permissions?.network ?? false
        ))

        // Run JS syntax & smoke checks strictly inside the App-Sandboxed DeckPluginRunner helper
        // so untrusted plugin JavaScript never executes inside unsandboxed Deck.app (D04).
        if let runtimeDiagnostic = runSandboxedJavaScriptDiagnostics(
            script: scriptText,
            file: mainFile,
            skipSmokeTest: shouldSkipSmokeTest(for: scriptText)
        ) {
            diagnostics.append(runtimeDiagnostic)
        }

        return makeReport(from: diagnostics)
    }

    private func makeReport(from diagnostics: [ScriptPluginDiagnostic]) -> ScriptPluginDiagnosticReport {
        ScriptPluginDiagnosticReport(diagnostics: diagnostics.sorted(by: diagnosticSort))
    }

    private func diagnosticSort(_ lhs: ScriptPluginDiagnostic, _ rhs: ScriptPluginDiagnostic) -> Bool {
        if lhs.file != rhs.file {
            return lhs.file < rhs.file
        }
        if lhs.line != rhs.line {
            return (lhs.line ?? Int.max) < (rhs.line ?? Int.max)
        }
        if lhs.column != rhs.column {
            return (lhs.column ?? Int.max) < (rhs.column ?? Int.max)
        }
        return lhs.code < rhs.code
    }

    private func jsonSyntaxDiagnostic(for text: String, file: String) -> ScriptPluginDiagnostic? {
        guard let data = text.data(using: .utf8) else {
            return makeDiagnostic(
                file: file,
                severity: .error,
                code: "json.encoding",
                message: "The JSON is not UTF-8 text",
                source: "deck.native-json"
            )
        }

        do {
            _ = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
            return nil
        } catch {
            let nsError = error as NSError
            let debugDescription = (nsError.userInfo["NSDebugDescription"] as? String)
                ?? error.localizedDescription
            let location = lineColumn(fromDebugDescription: debugDescription)
                ?? lineColumn(fromUTF8Offset: nsError.userInfo["NSJSONSerializationErrorIndex"] as? Int, in: text)

            return makeDiagnostic(
                file: file,
                severity: .error,
                code: "json.syntax",
                message: debugDescription,
                line: location?.line,
                column: location?.column,
                source: "deck.native-json"
            )
        }
    }

    private func runSandboxedJavaScriptDiagnostics(
        script: String,
        file: String,
        skipSmokeTest: Bool
    ) -> ScriptPluginDiagnostic? {
        guard let runnerURL = ScriptPluginService.sandboxedPluginRunnerURL() else {
            return makeDiagnostic(
                file: file,
                severity: .error,
                code: "js.sandbox.unavailable",
                message: "Sandboxed plugin runner is unavailable for JavaScript verification",
                source: "deck.native-js"
            )
        }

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
            return makeDiagnostic(
                file: file,
                severity: .error,
                code: "js.context",
                message: "JavaScript sandbox could not be started for the check",
                source: "deck.native-js"
            )
        }

        let pid = process.processIdentifier
        let killTimer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .userInitiated))
        killTimer.schedule(deadline: .now() + jsTimeoutSeconds + 1.0)
        killTimer.setEventHandler(handler: Self.makeKillTimerHandler(pid: pid, timer: killTimer))
        killTimer.resume()

        defer {
            killTimer.cancel()
            try? stdinPipe.fileHandleForWriting.close()
            try? stdoutPipe.fileHandleForReading.close()
            if process.isRunning {
                kill(pid, SIGKILL)
            }
            process.waitUntilExit()
        }

        let payload = SandboxedDiagnoseRequest(
            mode: "diagnose",
            script: script,
            input: smokeTestInput,
            allowFetch: false,
            timeout: jsTimeoutSeconds,
            maxOutputLength: 100_000,
            skipSmokeTest: skipSmokeTest,
            sourceFile: file
        )
        guard var encoded = try? JSONEncoder().encode(payload) else {
            return makeDiagnostic(
                file: file,
                severity: .error,
                code: "js.context",
                message: "JavaScript diagnostic request could not be encoded",
                source: "deck.native-js"
            )
        }
        encoded.append(0x0A)
        let writeOK = encoded.withUnsafeBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return false }
            var written = 0
            let fd = stdinPipe.fileHandleForWriting.fileDescriptor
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
        try? stdinPipe.fileHandleForWriting.close()
        guard writeOK else {
            return makeDiagnostic(
                file: file,
                severity: .error,
                code: "js.context",
                message: "JavaScript sandbox closed before receiving the script",
                source: "deck.native-js"
            )
        }

        var responseData = Data()
        var chunk = [UInt8](repeating: 0, count: 8192)
        let readFD = stdoutPipe.fileHandleForReading.fileDescriptor
        let maxResponseBytes = 256 * 1024
        while responseData.count < maxResponseBytes {
            let n = Darwin.read(readFD, &chunk, chunk.count)
            if n < 0 {
                if errno == EINTR { continue }
                break
            }
            if n == 0 { break }
            responseData.append(contentsOf: chunk[0..<n])
            if responseData.contains(0x0A) { break }
        }
        if let newline = responseData.firstIndex(of: 0x0A) {
            responseData = Data(responseData[..<newline])
        }

        guard let response = try? JSONDecoder().decode(SandboxedDiagnoseResponse.self, from: responseData) else {
            return makeDiagnostic(
                file: file,
                severity: .error,
                code: "js.runtime.timeout",
                message: "The script timed out or crashed during sandboxed verification",
                source: "deck.native-js-runtime"
            )
        }

        if response.success == true {
            return nil
        }

        return makeDiagnostic(
            file: file,
            severity: .error,
            code: response.diagnosticCode ?? "transform.runtime",
            message: response.diagnosticMessage ?? response.error ?? "The script failed sandboxed verification",
            line: response.diagnosticLine,
            column: response.diagnosticColumn,
            source: response.diagnosticSource ?? "deck.native-js-runtime"
        )
    }

    private nonisolated static func makeKillTimerHandler(
        pid: pid_t,
        timer: DispatchSourceTimer
    ) -> () -> Void {
        {
            kill(pid, SIGKILL)
            timer.cancel()
        }
    }

    private func javaScriptRuleDiagnostics(for script: String, file: String, requiresNetwork: Bool) -> [ScriptPluginDiagnostic] {
        let rules: [(pattern: String, code: String, message: String)] = [
            (#"\brequire\s*\("#, "js.unsupported.require", "Script plugins have no require()"),
            (#"\bmodule\.exports\b"#, "js.unsupported.module_exports", "Script plugins have no module.exports"),
            (#"\bexports\."#, "js.unsupported.exports", "Script plugins have no exports"),
            (#"\bprocess\."#, "js.unsupported.process", "Script plugins have no process"),
            (#"\bchild_process\b"#, "js.unsupported.child_process", "Script plugins cannot start processes"),
            (#"\bfs\."#, "js.unsupported.fs", "Script plugins cannot read or write files"),
            (#"\beval\s*\("#, "js.unsupported.eval", "Script plugins cannot use eval()"),
            (#"\bnew\s+Function\s*\("#, "js.unsupported.function_ctor", "Script plugins cannot use the Function constructor"),
            (#"(?m)\basync\s+function\s+transform\s*\("#, "transform.async", "transform(input) must return a string and cannot be async")
        ]

        var diagnostics: [ScriptPluginDiagnostic] = []
        for rule in rules {
            if let range = firstMatch(for: rule.pattern, in: script) {
                let location = lineColumn(for: range.lowerBound, in: script)
                diagnostics.append(
                    makeDiagnostic(
                        file: file,
                        severity: .error,
                        code: rule.code,
                        message: rule.message,
                        line: location.line,
                        column: location.column,
                        source: "deck.native-js-rules"
                    )
                )
            }
        }

        if let range = firstMatch(for: #"\bfetch\s*\("#, in: script), !requiresNetwork {
            let location = lineColumn(for: range.lowerBound, in: script)
            diagnostics.append(
                makeDiagnostic(
                    file: file,
                    severity: .error,
                    code: "permissions.network.missing",
                    message: "The script uses fetch(), but manifest.permissions.network is not true",
                    line: location.line,
                    column: location.column,
                    source: "deck.native-js-rules"
                )
            )
        }

        return diagnostics
    }

    private func makeDiagnostic(
        file: String,
        severity: ScriptPluginDiagnosticSeverity,
        code: String,
        message: String,
        line: Int? = nil,
        column: Int? = nil,
        source: String
    ) -> ScriptPluginDiagnostic {
        ScriptPluginDiagnostic(
            file: file,
            severity: severity,
            code: code,
            message: message,
            line: line,
            column: column,
            source: source
        )
    }

    private func firstMatch(for pattern: String, in text: String) -> Range<String.Index>? {
        text.range(of: pattern, options: .regularExpression)
    }

    private func lineColumn(fromDebugDescription message: String) -> (line: Int, column: Int)? {
        guard let match = message.range(of: #"line\s+(\d+),\s+column\s+(\d+)"#, options: .regularExpression) else {
            return nil
        }
        let snippet = String(message[match])
        let numbers = snippet.components(separatedBy: CharacterSet.decimalDigits.inverted).compactMap(Int.init)
        guard numbers.count >= 2 else { return nil }
        return (numbers[0], numbers[1])
    }

    private func lineColumn(fromUTF8Offset offset: Int?, in text: String) -> (line: Int, column: Int)? {
        guard let offset, offset >= 0 else { return nil }

        let prefix = String(decoding: text.utf8.prefix(offset), as: UTF8.self)
        let lines = prefix.split(separator: "\n", omittingEmptySubsequences: false)
        let line = max(1, lines.count)
        let column = (lines.last?.count ?? 0) + 1
        return (line, column)
    }

    private func lineColumn(for index: String.Index, in text: String) -> (line: Int, column: Int) {
        let prefix = text[..<index]
        let line = prefix.reduce(into: 1) { partialResult, character in
            if character == "\n" {
                partialResult += 1
            }
        }

        let lastLineStart = prefix.lastIndex(of: "\n").map { text.index(after: $0) } ?? text.startIndex
        let column = text.distance(from: lastLineStart, to: index) + 1
        return (line, column)
    }

    private func shouldSkipSmokeTest(for script: String) -> Bool {
        script.range(of: #"\bfetch\s*\("#, options: .regularExpression) != nil
    }

    private func isURL(_ candidate: URL, within directory: URL) -> Bool {
        let base = directory.resolvingSymlinksInPath().standardizedFileURL
        let resolved = candidate.resolvingSymlinksInPath().standardizedFileURL
        let basePath = base.path.hasSuffix("/") ? base.path : (base.path + "/")
        return resolved.path.hasPrefix(basePath)
    }
}
