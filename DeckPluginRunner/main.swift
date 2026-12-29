// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// App-Sandboxed JavaScriptCore helper for Deck script plugins (D04 / CLI-07 / CLI-15).
//
// Runs inside macOS App Sandbox with zero file or network entitlements, using only public
// JavaScriptCore (`JSContext`). Communicates with Deck over newline-delimited JSON on
// stdin/stdout:
//   stdin  -> {"script": "...", "input": "...", "allowFetch": false, "timeout": 5.0, "maxOutputLength": 100000}
//   stdout -> {"fetch": 1, "url": "...", "method": "...", "headers": {...}, "body": "..."} (only if allowFetch)
//   stdin  -> {"fetch": 1, "status": 200, "statusText": "OK", "body": "...", "error": null}
//   stdout -> {"done": true, "success": true, "output": "...", "clipboardText": "...", "error": null}

import Darwin
import Foundation
import JavaScriptCore

private typealias JSGlobalContextGetGroupFunc = @convention(c) (JSGlobalContextRef?) -> JSContextGroupRef?
private typealias JSContextGroupSetExecutionTimeLimitCallback = @convention(c) (JSContextRef?, JSValueRef?) -> Bool
private typealias JSContextGroupSetExecutionTimeLimitFunc = @convention(c) (
    JSContextGroupRef?, Double, JSContextGroupSetExecutionTimeLimitCallback?, UnsafeMutableRawPointer?
) -> Void

private enum TimeLimiter {
    nonisolated(unsafe) static let handle: UnsafeMutableRawPointer? = dlopen(
        "/System/Library/Frameworks/JavaScriptCore.framework/JavaScriptCore",
        RTLD_NOW
    )
    static let getGroup: JSGlobalContextGetGroupFunc? = {
        guard let handle, let sym = dlsym(handle, "JSGlobalContextGetGroup") else { return nil }
        return unsafeBitCast(sym, to: JSGlobalContextGetGroupFunc.self)
    }()
    static let setLimit: JSContextGroupSetExecutionTimeLimitFunc? = {
        guard let handle, let sym = dlsym(handle, "JSContextGroupSetExecutionTimeLimit") else { return nil }
        return unsafeBitCast(sym, to: JSContextGroupSetExecutionTimeLimitFunc.self)
    }()
    static let callback: JSContextGroupSetExecutionTimeLimitCallback = { _, _ in true }
}

private struct RunRequest: Decodable {
    let mode: String?
    let script: String
    let input: String
    let allowFetch: Bool
    let timeout: Double
    let maxOutputLength: Int
    let skipSmokeTest: Bool?
    let sourceFile: String?
}

private struct FetchRequest: Encodable {
    let fetch: Int
    let url: String
    let method: String?
    let headers: [String: String]?
    let body: String?
}

private struct FetchReply: Decodable {
    let fetch: Int
    let status: Int?
    let statusText: String?
    let body: String?
    let error: String?
}

private struct RunResponse: Encodable {
    let done: Bool
    let success: Bool
    let output: String?
    let clipboardText: String?
    let error: String?
    let logs: [String]?
    let diagnosticCode: String?
    let diagnosticMessage: String?
    let diagnosticSource: String?
    let diagnosticLine: Int?
    let diagnosticColumn: Int?

    init(
        done: Bool,
        success: Bool,
        output: String?,
        clipboardText: String? = nil,
        error: String?,
        logs: [String]?,
        diagnosticCode: String? = nil,
        diagnosticMessage: String? = nil,
        diagnosticSource: String? = nil,
        diagnosticLine: Int? = nil,
        diagnosticColumn: Int? = nil
    ) {
        self.done = done
        self.success = success
        self.output = output
        self.clipboardText = clipboardText
        self.error = error
        self.logs = logs
        self.diagnosticCode = diagnosticCode
        self.diagnosticMessage = diagnosticMessage
        self.diagnosticSource = diagnosticSource
        self.diagnosticLine = diagnosticLine
        self.diagnosticColumn = diagnosticColumn
    }
}

private final class LineReader {
    private let maxLineBytes: Int
    private var buffer = Data()

    init(maxLineBytes: Int = 8 * 1024 * 1024) {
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
            let n = Darwin.read(STDIN_FILENO, &chunk, chunk.count)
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

private func writeLine<T: Encodable>(_ value: T) {
    let encoder = JSONEncoder()
    guard var data = try? encoder.encode(value) else { return }
    data.append(0x0A)
    data.withUnsafeBytes { raw in
        guard let base = raw.baseAddress else { return }
        var written = 0
        while written < raw.count {
            let n = Darwin.write(STDOUT_FILENO, base.advanced(by: written), raw.count - written)
            if n < 0 {
                if errno == EINTR { continue }
                break
            }
            written += n
        }
    }
}

private func detectURLs(in text: String) -> String {
    guard !text.isEmpty,
          let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else {
        return ""
    }
    let range = NSRange(text.startIndex..<text.endIndex, in: text)
    var seen = Set<String>()
    var results: [String] = []
    for match in detector.matches(in: text, options: [], range: range) {
        guard let url = match.url,
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            continue
        }
        let s = url.absoluteString
        if seen.insert(s).inserted {
            results.append(s)
        }
    }
    return results.joined(separator: "\n")
}

private func detectEmails(in text: String) -> String {
    guard !text.isEmpty,
          let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else {
        return ""
    }
    let range = NSRange(text.startIndex..<text.endIndex, in: text)
    var seen = Set<String>()
    var results: [String] = []
    for match in detector.matches(in: text, options: [], range: range) {
        guard let url = match.url,
              url.scheme?.lowercased() == "mailto" else {
            continue
        }
        let email = url.absoluteString.replacingOccurrences(of: "mailto:", with: "", options: [.anchored, .caseInsensitive])
        if !email.isEmpty && seen.insert(email).inserted {
            results.append(email)
        }
    }
    return results.joined(separator: "\n")
}

private func withJSString<T>(_ value: String, _ body: (JSStringRef) -> T) -> T {
    let stringRef: JSStringRef = value.withCString { pointer in
        JSStringCreateWithUTF8CString(pointer)!
    }
    defer { JSStringRelease(stringRef) }
    return body(stringRef)
}

private func runDiagnoseMode(_ request: RunRequest, context: JSContext) {
    let sourceLabel = request.sourceFile ?? "index.js"
    var syntaxException: JSValueRef?
    let syntaxOK = withJSString(request.script) { scriptRef in
        withJSString(sourceLabel) { sourceRef in
            JSCheckScriptSyntax(context.jsGlobalContextRef, scriptRef, sourceRef, 1, &syntaxException)
        }
    }
    if !syntaxOK {
        var msg = "The script has a syntax error"
        var line: Int?
        var column: Int?
        if let syntaxException, let val = JSValue(jsValueRef: syntaxException, in: context) {
            msg = val.forProperty("message")?.toString() ?? val.toString() ?? msg
            if let l = val.forProperty("line")?.toInt32(), l > 0 { line = Int(l) }
            if let c = val.forProperty("column")?.toInt32(), c >= 0 { column = Int(c) + 1 }
        }
        writeLine(RunResponse(
            done: true,
            success: false,
            output: nil,
            error: msg,
            logs: nil,
            diagnosticCode: "js.syntax",
            diagnosticMessage: msg,
            diagnosticSource: "deck.native-js-syntax",
            diagnosticLine: line,
            diagnosticColumn: column
        ))
        return
    }

    // Install preflight stub fetch (never performs network I/O in diagnose mode).
    context.evaluateScript("""
        var fetch = function(url, options) {
            return {
                ok: false,
                status: 599,
                statusText: "Deck preflight fetch stub",
                headers: {},
                text: function() { return ""; },
                json: function() { return {}; }
            };
        };
    """)

    var capturedException: JSValue?
    context.exceptionHandler = { ctx, exception in
        capturedException = exception
        ctx?.exception = exception
    }

    _ = context.evaluateScript(request.script)
    if let exception = context.exception ?? capturedException {
        let msg = exception.forProperty("message")?.toString() ?? exception.toString() ?? "The script threw an exception while loading"
        let l = exception.forProperty("line")?.toInt32()
        let c = exception.forProperty("column")?.toInt32()
        writeLine(RunResponse(
            done: true,
            success: false,
            output: nil,
            error: msg,
            logs: nil,
            diagnosticCode: "js.runtime.top_level",
            diagnosticMessage: msg,
            diagnosticSource: "deck.native-js-runtime",
            diagnosticLine: (l != nil && l! > 0) ? Int(l!) : nil,
            diagnosticColumn: (c != nil && c! >= 0) ? Int(c!) + 1 : nil
        ))
        return
    }

    guard let transform = context.objectForKeyedSubscript("transform"), !transform.isUndefined, !transform.isNull else {
        writeLine(RunResponse(
            done: true,
            success: false,
            output: nil,
            error: "The script must define a global function transform(input)",
            logs: nil,
            diagnosticCode: "transform.missing",
            diagnosticMessage: "The script must define a global function transform(input)",
            diagnosticSource: "deck.native-js"
        ))
        return
    }

    if request.skipSmokeTest == true {
        writeLine(RunResponse(done: true, success: true, output: "", error: nil, logs: nil))
        return
    }

    capturedException = nil
    context.exception = nil
    let result = transform.call(withArguments: [request.input])
    if let exception = context.exception ?? capturedException {
        let msg = exception.forProperty("message")?.toString() ?? exception.toString() ?? "transform(input) failed in a trial run"
        let l = exception.forProperty("line")?.toInt32()
        let c = exception.forProperty("column")?.toInt32()
        writeLine(RunResponse(
            done: true,
            success: false,
            output: nil,
            error: msg,
            logs: nil,
            diagnosticCode: "transform.runtime",
            diagnosticMessage: msg,
            diagnosticSource: "deck.native-js-runtime",
            diagnosticLine: (l != nil && l! > 0) ? Int(l!) : nil,
            diagnosticColumn: (c != nil && c! >= 0) ? Int(c!) + 1 : nil
        ))
        return
    }

    guard let result else {
        writeLine(RunResponse(
            done: true,
            success: false,
            output: nil,
            error: "transform(input) returned nothing usable",
            logs: nil,
            diagnosticCode: "transform.return.invalid",
            diagnosticMessage: "transform(input) returned nothing usable",
            diagnosticSource: "deck.native-js-runtime"
        ))
        return
    }

    if result.isUndefined || result.isNull {
        writeLine(RunResponse(
            done: true,
            success: false,
            output: nil,
            error: "transform(input) must return a string, not null or undefined",
            logs: nil,
            diagnosticCode: "transform.return.empty",
            diagnosticMessage: "transform(input) must return a string, not null or undefined",
            diagnosticSource: "deck.native-js-runtime"
        ))
        return
    }

    if result.hasProperty("then") {
        writeLine(RunResponse(
            done: true,
            success: false,
            output: nil,
            error: "transform(input) must return a string, not a Promise",
            logs: nil,
            diagnosticCode: "transform.return.promise",
            diagnosticMessage: "transform(input) must return a string, not a Promise",
            diagnosticSource: "deck.native-js-runtime"
        ))
        return
    }

    if !result.isString {
        writeLine(RunResponse(
            done: true,
            success: false,
            output: nil,
            error: "transform(input) must return a string",
            logs: nil,
            diagnosticCode: "transform.return.type",
            diagnosticMessage: "transform(input) must return a string",
            diagnosticSource: "deck.native-js-runtime"
        ))
        return
    }

    writeLine(RunResponse(done: true, success: true, output: "", error: nil, logs: nil))
}

private func run() {
    let reader = LineReader()
    guard let requestLine = reader.readLine(),
          let request = try? JSONDecoder().decode(RunRequest.self, from: requestLine) else {
        writeLine(RunResponse(done: true, success: false, output: nil, error: "Invalid plugin request", logs: nil))
        return
    }

    let timeout = max(0.5, min(60.0, request.timeout))
    let deadline = Date().addingTimeInterval(timeout)

    // Hard process-level kill timer in case JS or a native call outruns the JS time limit.
    let watchdog = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .userInitiated))
    watchdog.schedule(deadline: .now() + timeout + 0.5)
    watchdog.setEventHandler {
        _exit(124)
    }
    watchdog.resume()
    defer { watchdog.cancel() }

    guard let vm = JSVirtualMachine(),
          let context = JSContext(virtualMachine: vm) else {
        writeLine(RunResponse(done: true, success: false, output: nil, error: "无法创建 JavaScript 环境", logs: nil))
        return
    }

    if let getGroup = TimeLimiter.getGroup,
       let setLimit = TimeLimiter.setLimit,
       let group = getGroup(context.jsGlobalContextRef) {
        setLimit(group, timeout, TimeLimiter.callback, nil)
    }

    var lastException: String?
    context.exceptionHandler = { _, exception in
        if let text = exception?.toString(), !text.isEmpty {
            lastException = text
        }
    }

    var capturedLogs: [String] = []
    let maxLogs = 50
    let logBlock: @convention(block) (String) -> Void = { message in
        if capturedLogs.count < maxLogs {
            capturedLogs.append(String(message.prefix(512)))
        }
    }
    context.setObject(logBlock, forKeyedSubscript: "__deckLog" as NSString)

    let checkInterrupt: @convention(block) () -> Bool = {
        Date() >= deadline
    }
    context.setObject(checkInterrupt, forKeyedSubscript: "__deckCheckInterrupt" as NSString)

    let urlsBlock: @convention(block) (String) -> String = { text in
        detectURLs(in: text)
    }
    context.setObject(urlsBlock, forKeyedSubscript: "__deckDetectURLs" as NSString)

    let emailsBlock: @convention(block) (String) -> String = { text in
        detectEmails(in: text)
    }
    context.setObject(emailsBlock, forKeyedSubscript: "__deckDetectEmails" as NSString)

    // Only the final successful response can carry a request. The helper never touches the pasteboard.
    var clipboardText: String?
    let writeClipboard: @convention(block) (String) -> Void = { clipboardText = $0 }
    context.setObject(writeClipboard, forKeyedSubscript: "__deckWriteClipboard" as NSString)

    let btoaBlock: @convention(block) (String) -> String = { value in
        Data(value.utf8).base64EncodedString()
    }
    context.setObject(btoaBlock, forKeyedSubscript: "btoa" as NSString)

    let atobBlock: @convention(block) (String) -> String = { value in
        guard let data = Data(base64Encoded: value),
              let decoded = String(data: data, encoding: .utf8) else {
            return ""
        }
        return decoded
    }
    context.setObject(atobBlock, forKeyedSubscript: "atob" as NSString)

    context.evaluateScript("""
        var console = {
            log: function() { __deckLog(Array.prototype.slice.call(arguments).join(' ')); },
            warn: function() { __deckLog('WARN: ' + Array.prototype.slice.call(arguments).join(' ')); },
            error: function() { __deckLog('ERROR: ' + Array.prototype.slice.call(arguments).join(' ')); }
        };
        var Deck = {
            writeClipboard: function(text) {
                if (typeof text !== 'string') throw new TypeError('Deck.writeClipboard expects a string');
                __deckWriteClipboard(text);
                return text;
            },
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

    if request.mode == "diagnose" {
        runDiagnoseMode(request, context: context)
        return
    }

    if request.allowFetch {
        var nextFetchId = 0
        let fetchSync: @convention(block) (String, JSValue?) -> JSValue = { urlString, options in
            guard let jsContext = JSContext.current() else {
                return JSValue(undefinedIn: context)
            }
            if Date() >= deadline {
                let err = JSValue(newObjectIn: jsContext)!
                err.setValue("Script interrupted", forProperty: "error")
                return err
            }
            nextFetchId += 1
            let callId = nextFetchId

            var method: String?
            var headers: [String: String]?
            var body: String?
            if let opts = options, !opts.isUndefined, !opts.isNull {
                if let m = opts.forProperty("method"), !m.isUndefined, !m.isNull {
                    let s = m.toString() ?? ""
                    if !s.isEmpty { method = s }
                }
                if let h = opts.forProperty("headers"), !h.isUndefined, !h.isNull,
                   let dict = h.toDictionary() as? [String: String] {
                    headers = dict
                }
                if let b = opts.forProperty("body"), !b.isUndefined, !b.isNull {
                    body = b.toString()
                }
            }

            writeLine(FetchRequest(fetch: callId, url: urlString, method: method, headers: headers, body: body))
            guard let replyLine = reader.readLine(),
                  let reply = try? JSONDecoder().decode(FetchReply.self, from: replyLine),
                  reply.fetch == callId else {
                let err = JSValue(newObjectIn: jsContext)!
                err.setValue("Fetch bridge closed", forProperty: "error")
                return err
            }
            if let errorMsg = reply.error, !errorMsg.isEmpty {
                let err = JSValue(newObjectIn: jsContext)!
                err.setValue(errorMsg, forProperty: "error")
                return err
            }

            let response = JSValue(newObjectIn: jsContext)!
            let status = reply.status ?? 0
            let bodyText = reply.body ?? ""
            response.setValue(status, forProperty: "status")
            response.setValue(reply.statusText ?? "", forProperty: "statusText")
            response.setValue(status >= 200 && status < 300, forProperty: "ok")
            let textFn: @convention(block) () -> String = { bodyText }
            let jsonFn: @convention(block) () -> JSValue = {
                guard let current = JSContext.current(),
                      let data = bodyText.data(using: .utf8),
                      let parsed = try? JSONSerialization.jsonObject(with: data) else {
                    return JSValue(nullIn: JSContext.current() ?? jsContext)
                }
                return JSValue(object: parsed, in: current)
            }
            response.setValue(JSValue(object: textFn, in: jsContext), forProperty: "text")
            response.setValue(JSValue(object: jsonFn, in: jsContext), forProperty: "json")
            return response
        }

        context.setObject(fetchSync, forKeyedSubscript: "__deckFetchSync" as NSString)
        context.evaluateScript("""
            var fetch = function(url, options) {
                var response = __deckFetchSync(String(url || ""), options);
                response.then = function(onFulfilled, onRejected) {
                    if (response && response.error) {
                        if (onRejected) { return onRejected(new Error(response.error)); }
                        throw new Error(response.error);
                    }
                    return onFulfilled ? onFulfilled(response) : response;
                };
                response.catch = function(onRejected) {
                    if (response && response.error) {
                        if (onRejected) { return onRejected(new Error(response.error)); }
                        throw new Error(response.error);
                    }
                    return response;
                };
                return response;
            };
        """)
    }

    context.evaluateScript(request.script)
    if let exception = context.exception?.toString() ?? lastException {
        writeLine(RunResponse(done: true, success: false, output: nil, error: exception, logs: capturedLogs))
        return
    }

    guard let transformFunc = context.objectForKeyedSubscript("transform"),
          !transformFunc.isUndefined,
          !transformFunc.isNull else {
        writeLine(RunResponse(done: true, success: false, output: nil, error: "脚本中未定义 transform 函数", logs: capturedLogs))
        return
    }

    let result = transformFunc.call(withArguments: [request.input])
    if let exception = context.exception?.toString() ?? lastException {
        writeLine(RunResponse(done: true, success: false, output: nil, error: exception, logs: capturedLogs))
        return
    }

    // A write requires a completed string transform. Coercing a Promise to text is not completion.
    guard let result, !result.isUndefined, !result.isNull, let output = result.toString(),
          lastException == nil, clipboardText == nil || result.isString else {
        writeLine(RunResponse(done: true, success: false, output: nil, error: "转换结果无效", logs: capturedLogs))
        return
    }

    if output.count > request.maxOutputLength || (clipboardText?.count ?? 0) > request.maxOutputLength {
        writeLine(RunResponse(done: true, success: false, output: nil, error: "Output exceeds maximum length", logs: capturedLogs))
        return
    }

    writeLine(RunResponse(done: true, success: true, output: output, clipboardText: clipboardText, error: nil, logs: capturedLogs))
}

run()
