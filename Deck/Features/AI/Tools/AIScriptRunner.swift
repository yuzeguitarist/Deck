// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Runs the scripts the AI writes to work with several tools at once. Each runs in macOS's JavaScript
// shell, in a process that ends with it, inside a sandbox without files and network. The script asks
// Deck for a tool over standard output and gets the result on standard input.

import Foundation

nonisolated struct AIScriptRunner: Sendable {
    struct Output: Equatable, Sendable {
        /// The return value as text; nil for undefined.
        var value: String?
        /// What it wrote with console.log.
        var log = ""
        var error: String?
    }

    struct Failure: Error, Sendable {
        var message: String
    }

    /// Runs a tool for a script. The message of a failure is thrown in the script.
    typealias Caller = @Sendable (_ tool: String, _ arguments: [String: AIJSONValue]) async -> Result<AIJSONValue, Failure>

    /// How long a script may compute between tool calls.
    var patience: TimeInterval = 20
    /// How many tools a script may call.
    var mostCalls = 500

    private static let shell = "/System/Library/Frameworks/JavaScriptCore.framework/Versions/A/Helpers/jsc"
    private static let sandbox = """
        (version 1)(deny default)(import "system.sb")(allow process-exec (subpath "/System"))\
        (allow dynamic-code-generation)(allow file-read* (subpath "/System"))
        """
    private static let program: String? = Bundle.main.url(forResource: "ai-script", withExtension: "js")
        .flatMap { try? String(contentsOf: $0, encoding: .utf8) }

    static var isAvailable: Bool {
        program != nil && FileManager.default.isExecutableFile(atPath: shell)
    }

    /// Runs `code` with the tools of these names. `help` says how each is called, `input` is a text the
    /// script can use.
    @concurrent
    func run(_ code: String, input: String = "", tools: [String], help: [String: String], call: @escaping Caller) async throws -> Output {
        guard let program = Self.program else { throw Failure(message: "Scripts are not available.") }
        let process = AgentProcess(
            executable: URL(fileURLWithPath: "/usr/bin/sandbox-exec"), arguments: ["-p", Self.sandbox, Self.shell, "-e", program],
            environment: [:], directory: URL(fileURLWithPath: "/"))
        try process.start()
        process.write(Self.line(["code": code, "input": input, "names": tools, "help": help]))
        let watch = Watch()
        return try await withTaskCancellationHandler {
            let guardian = Task { await stop(process, whenTooSlow: watch) }
            defer {
                guardian.cancel()
                process.closeInput()
                process.stop(grace: 1)
            }
            return try await converse(with: process, watch: watch, call: call)
        } onCancel: {
            process.stop(grace: 1)
        }
    }

    private func converse(with process: AgentProcess, watch: Watch, call: @escaping Caller) async throws -> Output {
        try await withThrowingTaskGroup(of: Void.self) { group in
            defer { group.cancelAll() }
            for await line in process.lines {
                guard let message = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { continue }
                guard let id = message["call"] as? Int else {
                    return Output(value: message["value"] as? String, log: message["log"] as? String ?? "", error: message["error"] as? String)
                }
                let tool = message["tool"] as? String ?? ""
                let arguments = (message["args"] as? [String: Any] ?? [:]).mapValues { AIJSONValue.from(any: $0) }
                guard id <= mostCalls else {
                    process.write(Self.line(["call": id, "error": "A script may call tools \(mostCalls) times."]))
                    continue
                }
                watch.asked()
                group.addTask {
                    let result = await call(tool, arguments)
                    watch.answered()
                    switch result {
                    case .success(let value): process.write(Self.line(["call": id, "result": value.foundationObject]))
                    case .failure(let failure): process.write(Self.line(["call": id, "error": failure.message]))
                    }
                }
            }
            try Task.checkCancellation()
            if watch.isTooSlow { return Output(error: "The script computed for more than \(Int(patience)) seconds and was stopped.") }
            let detail = process.recentErrorOutput.trimmingCharacters(in: .whitespacesAndNewlines)
            return Output(error: detail.isEmpty ? "The script ended without a result. It may have used too much memory." : String(detail.prefix(600)))
        }
    }

    private func stop(_ process: AgentProcess, whenTooSlow watch: Watch) async {
        while !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, watch.computes(longerThan: patience) else { continue }
            process.stop(grace: 0)
            return
        }
    }

    /// Encodes a message as one line of ASCII JSON; the shell does not decode UTF-8.
    static func line(_ message: [String: Any]) -> Data {
        let json = (try? JSONSerialization.data(withJSONObject: message, options: [.withoutEscapingSlashes])) ?? Data("{}".utf8)
        guard json.contains(where: { $0 > 0x7E }) else { return json + [0x0A] }
        var line = Data(capacity: json.count * 2)
        for unit in String(decoding: json, as: UTF8.self).utf16 {
            if unit <= 0x7E {
                line.append(UInt8(unit))
            } else {
                line.append(contentsOf: Array("\\u".utf8))
                for shift in [12, 8, 4, 0] { line.append(Array("0123456789abcdef".utf8)[Int(unit >> UInt16(shift)) & 15]) }
            }
        }
        return line + [0x0A]
    }

    /// Tracks whether the script is computing or waiting for tools, for the time limit.
    private final class Watch: @unchecked Sendable {
        private let lock = NSLock()
        private var waiting = 0
        private var since = Date()
        private var wasTooSlow = false

        var isTooSlow: Bool { lock.withLock { wasTooSlow } }

        func asked() {
            lock.withLock { waiting += 1 }
        }

        func answered() {
            lock.withLock {
                waiting -= 1
                since = Date()
            }
        }

        func computes(longerThan patience: TimeInterval) -> Bool {
            lock.withLock {
                wasTooSlow = waiting == 0 && -since.timeIntervalSinceNow > patience
                return wasTooSlow
            }
        }
    }
}
