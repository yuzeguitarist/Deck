// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.
// Native preflight diagnostics for Deck JavaScript script plugins.

import Foundation
import JavaScriptCore

private struct ScriptPluginDiagnosticsManifest: Decodable {
    let name: String
    let main: String
    let permissions: Permissions?

    struct Permissions: Decodable {
        let network: Bool?
    }
}

private typealias ScriptDiagnosticsJSGlobalContextGetGroupFunc = @convention(c) (JSGlobalContextRef?) -> JSContextGroupRef?
private typealias ScriptDiagnosticsJSContextGroupSetExecutionTimeLimitCallback = @convention(c) (JSContextRef?, JSValueRef?) -> Bool
private typealias ScriptDiagnosticsJSContextGroupSetExecutionTimeLimitFunc = @convention(c) (JSContextGroupRef?, Double, ScriptDiagnosticsJSContextGroupSetExecutionTimeLimitCallback?, UnsafeMutableRawPointer?) -> Void

private enum ScriptPluginDiagnosticsTimeLimiter {
    static let handle: UnsafeMutableRawPointer? = dlopen(
        "/System/Library/Frameworks/JavaScriptCore.framework/JavaScriptCore",
        RTLD_NOW
    )

    static let getGroup: ScriptDiagnosticsJSGlobalContextGetGroupFunc? = {
        guard let handle, let symbol = dlsym(handle, "JSGlobalContextGetGroup") else { return nil }
        return unsafeBitCast(symbol, to: ScriptDiagnosticsJSGlobalContextGetGroupFunc.self)
    }()

    static let setLimit: ScriptDiagnosticsJSContextGroupSetExecutionTimeLimitFunc? = {
        guard let handle, let symbol = dlsym(handle, "JSContextGroupSetExecutionTimeLimit") else { return nil }
        return unsafeBitCast(symbol, to: ScriptDiagnosticsJSContextGroupSetExecutionTimeLimitFunc.self)
    }()

    static let callback: ScriptDiagnosticsJSContextGroupSetExecutionTimeLimitCallback = { _, _ in
        true
    }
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

        if let syntaxDiagnostic = javaScriptSyntaxDiagnostic(
            for: scriptText,
            file: mainFile,
            sourceURL: scriptURL
        ) {
            diagnostics.append(syntaxDiagnostic)
            return makeReport(from: diagnostics)
        }

        guard let context = makeJavaScriptContext(requiresNetwork: manifest.permissions?.network ?? false) else {
            diagnostics.append(
                makeDiagnostic(
                    file: mainFile,
                    severity: .error,
                    code: "js.context",
                    message: "JavaScript could not be started for the check",
                    source: "deck.native-js"
                )
            )
            return makeReport(from: diagnostics)
        }

        _ = context.evaluateScript(scriptText, withSourceURL: scriptURL)
        if let exception = context.exception {
            diagnostics.append(jsExceptionDiagnostic(
                exception,
                fallbackFile: mainFile,
                fallbackMessage: "The script threw an exception while loading",
                code: "js.runtime.top_level",
                source: "deck.native-js-runtime",
                root: root
            ))
            context.exception = nil
            return makeReport(from: diagnostics)
        }

        guard let transform = context.objectForKeyedSubscript("transform"), !transform.isUndefined else {
            diagnostics.append(
                makeDiagnostic(
                    file: mainFile,
                    severity: .error,
                    code: "transform.missing",
                    message: "The script must define a global function transform(input)",
                    source: "deck.native-js"
                )
            )
            return makeReport(from: diagnostics)
        }

        if shouldSkipSmokeTest(for: scriptText) {
            return makeReport(from: diagnostics)
        }

        let result = transform.call(withArguments: [smokeTestInput])
        if let exception = context.exception {
            diagnostics.append(jsExceptionDiagnostic(
                exception,
                fallbackFile: mainFile,
                fallbackMessage: "transform(input) failed in a trial run",
                code: "transform.runtime",
                source: "deck.native-js-runtime",
                root: root
            ))
            context.exception = nil
            return makeReport(from: diagnostics)
        }

        guard let result else {
            diagnostics.append(
                makeDiagnostic(
                    file: mainFile,
                    severity: .error,
                    code: "transform.return.invalid",
                    message: "transform(input) returned nothing usable",
                    source: "deck.native-js-runtime"
                )
            )
            return makeReport(from: diagnostics)
        }

        if result.isUndefined || result.isNull {
            diagnostics.append(
                makeDiagnostic(
                    file: mainFile,
                    severity: .error,
                    code: "transform.return.empty",
                    message: "transform(input) must return a string, not null or undefined",
                    source: "deck.native-js-runtime"
                )
            )
            return makeReport(from: diagnostics)
        }

        if result.hasProperty("then") {
            diagnostics.append(
                makeDiagnostic(
                    file: mainFile,
                    severity: .error,
                    code: "transform.return.promise",
                    message: "transform(input) must return a string, not a Promise",
                    source: "deck.native-js-runtime"
                )
            )
            return makeReport(from: diagnostics)
        }

        if !result.isString {
            diagnostics.append(
                makeDiagnostic(
                    file: mainFile,
                    severity: .error,
                    code: "transform.return.type",
                    message: "transform(input) must return a string",
                    source: "deck.native-js-runtime"
                )
            )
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

    private func javaScriptSyntaxDiagnostic(for script: String, file: String, sourceURL: URL) -> ScriptPluginDiagnostic? {
        guard let context = JSContext() else {
            return makeDiagnostic(
                file: file,
                severity: .error,
                code: "js.context",
                message: "JavaScript could not be started for the syntax check",
                source: "deck.native-js"
            )
        }

        var exception: JSValueRef?
        let ok = withJSString(script) { scriptRef in
            withJSString(sourceURL.absoluteString) { sourceRef in
                JSCheckScriptSyntax(context.jsGlobalContextRef, scriptRef, sourceRef, 1, &exception)
            }
        }
        guard !ok else { return nil }

        if let exception, let value = JSValue(jsValueRef: exception, in: context) {
            return jsExceptionDiagnostic(
                value,
                fallbackFile: file,
                fallbackMessage: "The script has a syntax error",
                code: "js.syntax",
                source: "deck.native-js-syntax",
                root: sourceURL.deletingLastPathComponent()
            )
        }

        return makeDiagnostic(
            file: file,
            severity: .error,
            code: "js.syntax",
            message: "The script has a syntax error",
            source: "deck.native-js-syntax"
        )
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

    private func makeJavaScriptContext(requiresNetwork: Bool) -> JSContext? {
        let vm = JSVirtualMachine()
        guard let context = JSContext(virtualMachine: vm) else { return nil }

        if let getGroup = ScriptPluginDiagnosticsTimeLimiter.getGroup,
           let setLimit = ScriptPluginDiagnosticsTimeLimiter.setLimit,
           let group = getGroup(context.jsGlobalContextRef) {
            setLimit(group, jsTimeoutSeconds, ScriptPluginDiagnosticsTimeLimiter.callback, nil)
        }

        context.exceptionHandler = { context, exception in
            context?.exception = exception
        }

        let detectURLs: @convention(block) (String) -> String = { _ in "" }
        context.setObject(detectURLs, forKeyedSubscript: "__deckDetectURLs" as NSString)

        let detectEmails: @convention(block) (String) -> String = { _ in "" }
        context.setObject(detectEmails, forKeyedSubscript: "__deckDetectEmails" as NSString)

        let btoa: @convention(block) (String) -> String = { input in
            Data(input.utf8).base64EncodedString()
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

        context.evaluateScript("""
            var console = {
                log: function() {},
                warn: function() {},
                error: function() {}
            };
            var Deck = {
                shouldStop: function() { return false; },
                checkInterrupt: function() { return false; },
                detectURLs: function(text) { return __deckDetectURLs(String(text || \"\")); },
                detectEmails: function(text) { return __deckDetectEmails(String(text || \"\")); }
            };
            var fetch = function(url, options) {
                return {
                    ok: false,
                    status: 599,
                    statusText: \"Deck preflight fetch stub\",
                    headers: {},
                    text: function() { return \"\"; },
                    json: function() { return {}; }
                };
            };
        """)

        if !requiresNetwork {
            _ = context.evaluateScript("fetch.__deckPreflightDisabled = true;")
        }

        return context
    }

    private func jsExceptionDiagnostic(
        _ exception: JSValue,
        fallbackFile: String,
        fallbackMessage: String,
        code: String,
        source: String,
        root: URL
    ) -> ScriptPluginDiagnostic {
        let message = exception.forProperty("message")?.toString()
            ?? exception.toString()
            ?? fallbackMessage
        let lineValue = exception.forProperty("line")?.toInt32()
        let columnValue = exception.forProperty("column")?.toInt32()
        let sourceURL = exception.forProperty("sourceURL")?.toString()

        return makeDiagnostic(
            file: relativeFilePath(from: sourceURL, root: root) ?? fallbackFile,
            severity: .error,
            code: code,
            message: message,
            line: positiveInt(from: lineValue),
            column: positiveColumn(from: columnValue),
            source: source
        )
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

    private func relativeFilePath(from sourceURLString: String?, root: URL) -> String? {
        guard let sourceURLString,
              let url = URL(string: sourceURLString)?.standardizedFileURL else {
            return nil
        }
        guard isURL(url, within: root) else { return url.lastPathComponent }

        let rootPath = root.path.hasSuffix("/") ? root.path : root.path + "/"
        return String(url.path.dropFirst(rootPath.count))
    }

    private func positiveInt(from value: Int32?) -> Int? {
        guard let value, value > 0 else { return nil }
        return Int(value)
    }

    private func positiveColumn(from value: Int32?) -> Int? {
        guard let value, value >= 0 else { return nil }
        return Int(value) + 1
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

    private func withJSString<T>(_ value: String, _ body: (JSStringRef) -> T) -> T {
        let stringRef: JSStringRef = value.withCString { pointer in
            JSStringCreateWithUTF8CString(pointer)!
        }
        defer { JSStringRelease(stringRef) }
        return body(stringRef)
    }
}
