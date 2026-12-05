// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// The command-line tools that carry the user's AI plans: finding them, running them
// with a clean environment, and opening their sign-in in Terminal.

import AppKit
import Foundation

nonisolated enum AgentCLITool: String, CaseIterable, Sendable {
    case claudeCode
    case cursor
    case antigravity

    init?(provider: AIProviderType) {
        switch provider {
        case .claude: self = .claudeCode
        case .cursor: self = .cursor
        case .gemini: self = .antigravity
        default: return nil
        }
    }

    var provider: AIProviderType {
        switch self {
        case .claudeCode: return .claude
        case .cursor: return .cursor
        case .antigravity: return .gemini
        }
    }

    /// The name people know the tool by.
    var displayName: String {
        switch self {
        case .claudeCode: return "Claude Code"
        case .cursor: return "Cursor CLI"
        case .antigravity: return "Antigravity CLI"
        }
    }

    var executableNames: [String] {
        switch self {
        case .claudeCode: return ["claude"]
        case .cursor: return ["cursor-agent", "agent"]
        case .antigravity: return ["agy"]
        }
    }

    /// The most of one message the agent reads, in UTF-8 bytes. The Antigravity CLI cuts a message
    /// at about 190 KB; the Cursor CLI is held to the same.
    var messageLimit: Int {
        switch self {
        case .claudeCode: return 400_000
        case .cursor, .antigravity: return 160_000
        }
    }

    /// The vendor's documented install command.
    var installCommand: String {
        switch self {
        case .claudeCode: return "curl -fsSL https://claude.ai/install.sh | bash"
        case .cursor: return "curl -fsSL https://cursor.com/install | bash"
        case .antigravity: return "curl -fsSL https://antigravity.google/cli/install.sh | bash"
        }
    }

    /// The command that signs in, run in Terminal so the tool can open its own browser page.
    var signInArguments: [String] {
        switch self {
        case .claudeCode: return ["auth", "login", "--claudeai"]
        case .cursor: return ["login"]
        case .antigravity: return []
        }
    }
}

nonisolated enum AgentCLI {
    struct Output: Sendable {
        var status: Int32
        var stdout: Data
        var stderr: Data

        var text: String { String(data: stdout, encoding: .utf8) ?? "" }
        var errorText: String { String(data: stderr, encoding: .utf8) ?? "" }
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var cachedSearchPath: String?
    nonisolated(unsafe) private static var cachedLocations: [AgentCLITool: URL] = [:]

    /// The user's own home folder, where the tools keep their sign-ins and settings, even when
    /// Deck itself runs with another home folder.
    static var userHome: String {
        if let entry = getpwuid(getuid()), let directory = entry.pointee.pw_dir {
            return String(cString: directory)
        }
        return NSHomeDirectory()
    }

    /// An empty folder the tools run in, so no project files or instructions are picked up.
    static var workspace: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        let folder = base.appendingPathComponent("Deck/AI/Workspace", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// Where the tool is installed, looked up in the usual install folders and the login shell's PATH.
    static func locate(_ tool: AgentCLITool, refresh: Bool = false) async -> URL? {
        if !refresh, let cached = lock.withLock({ cachedLocations[tool] }),
           FileManager.default.isExecutableFile(atPath: cached.path) {
            return cached
        }
        let path = await searchPath()
        for directory in path.split(separator: ":").map(String.init) where !directory.isEmpty {
            for name in tool.executableNames {
                let candidate = URL(fileURLWithPath: directory).appendingPathComponent(name)
                if FileManager.default.isExecutableFile(atPath: candidate.path) {
                    lock.withLock { cachedLocations[tool] = candidate }
                    return candidate
                }
            }
        }
        lock.withLock { cachedLocations[tool] = nil }
        return nil
    }

    /// The usual install folders first, then the login shell's PATH (read once).
    static func searchPath() async -> String {
        if let cached = lock.withLock({ cachedSearchPath }) { return cached }
        let home = userHome
        let usual = [
            "\(home)/.local/bin", "\(home)/.claude/local", "/opt/homebrew/bin", "/usr/local/bin",
            "\(home)/.bun/bin", "\(home)/.npm-global/bin", "\(home)/.volta/bin", "\(home)/.cursor/bin"
        ]
        let shellPath = await loginShellPath()
        var seen = Set<String>()
        let joined = (usual + shellPath.split(separator: ":").map(String.init) + ["/usr/bin", "/bin"])
            .filter { seen.insert($0).inserted }
            .joined(separator: ":")
        lock.withLock { cachedSearchPath = joined }
        return joined
    }

    private static func loginShellPath() async -> String {
        let shell = ProcessInfo.processInfo.environment["SHELL"].flatMap { $0.isEmpty ? nil : $0 } ?? "/bin/zsh"
        guard let output = await run(URL(fileURLWithPath: shell), ["-l", "-c", "env"], environment: baseEnvironment(path: "/usr/bin:/bin"), timeout: 8),
              output.status == 0 else { return "" }
        for line in output.text.components(separatedBy: .newlines) where line.hasPrefix("PATH=") {
            return String(line.dropFirst(5))
        }
        return ""
    }

    /// A minimal environment: no provider keys from anywhere, so a plan is never billed to an API key by accident.
    static func baseEnvironment(path: String) -> [String: String] {
        let inherited = ProcessInfo.processInfo.environment
        var environment: [String: String] = [
            "HOME": userHome,
            "PATH": path,
            "LANG": inherited["LANG"] ?? "en_US.UTF-8",
            "TERM": "dumb",
            "NO_COLOR": "1"
        ]
        for key in ["USER", "LOGNAME", "SHELL", "TMPDIR", "SSH_AUTH_SOCK"] {
            if let value = inherited[key] { environment[key] = value }
        }
        return environment
    }

    static func environment() async -> [String: String] {
        baseEnvironment(path: await searchPath())
    }

    /// Runs a tool to completion. Nil when it could not start or ran past `timeout`.
    static func run(
        _ executable: URL,
        _ arguments: [String],
        environment: [String: String]? = nil,
        directory: URL? = nil,
        input: Data? = nil,
        timeout: TimeInterval = 30
    ) async -> Output? {
        let resolvedEnvironment: [String: String]
        if let environment {
            resolvedEnvironment = environment
        } else {
            resolvedEnvironment = await self.environment()
        }
        let directory = directory ?? workspace
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = executable
                process.arguments = arguments
                process.environment = resolvedEnvironment
                process.currentDirectoryURL = directory
                let stdout = Pipe()
                let stderr = Pipe()
                let stdin = Pipe()
                process.standardOutput = stdout
                process.standardError = stderr
                process.standardInput = stdin
                let outBuffer = LockedData()
                let errBuffer = LockedData()
                let streamsClosed = DispatchGroup()
                for (pipe, buffer) in [(stdout, outBuffer), (stderr, errBuffer)] {
                    streamsClosed.enter()
                    pipe.fileHandleForReading.readabilityHandler = { handle in
                        let chunk = handle.availableData
                        if chunk.isEmpty {
                            handle.readabilityHandler = nil
                            streamsClosed.leave()
                        } else {
                            buffer.append(chunk)
                        }
                    }
                }
                let exited = DispatchSemaphore(value: 0)
                process.terminationHandler = { _ in exited.signal() }
                do {
                    try process.run()
                } catch {
                    stdout.fileHandleForReading.readabilityHandler = nil
                    stderr.fileHandleForReading.readabilityHandler = nil
                    continuation.resume(returning: nil)
                    return
                }
                if let input {
                    try? stdin.fileHandleForWriting.write(contentsOf: input)
                }
                try? stdin.fileHandleForWriting.close()
                if exited.wait(timeout: .now() + timeout) == .timedOut {
                    process.terminate()
                    stdout.fileHandleForReading.readabilityHandler = nil
                    stderr.fileHandleForReading.readabilityHandler = nil
                    continuation.resume(returning: nil)
                    return
                }
                // A helper the tool left running can hold the pipes open; do not wait for it long.
                _ = streamsClosed.wait(timeout: .now() + 2)
                stdout.fileHandleForReading.readabilityHandler = nil
                stderr.fileHandleForReading.readabilityHandler = nil
                continuation.resume(returning: Output(status: process.terminationStatus, stdout: outBuffer.value, stderr: errBuffer.value))
            }
        }
    }

    /// Starts a tool, writes `input` to it and waits for the first line of output that satisfies
    /// `isAnswer`, then stops the tool. Nil when it could not start, ended first, or took past `timeout`.
    static func converse(
        _ executable: URL,
        _ arguments: [String],
        input: Data,
        timeout: TimeInterval,
        isAnswer: @escaping @Sendable (Data) -> Bool
    ) async -> Data? {
        let environment = await self.environment()
        let directory = workspace
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = executable
                process.arguments = arguments
                process.environment = environment
                process.currentDirectoryURL = directory
                let stdout = Pipe()
                let stdin = Pipe()
                process.standardOutput = stdout
                process.standardError = FileHandle.nullDevice
                process.standardInput = stdin
                let buffer = LockedData()
                let answer = LockedData()
                let done = DispatchSemaphore(value: 0)
                stdout.fileHandleForReading.readabilityHandler = { handle in
                    let chunk = handle.availableData
                    guard !chunk.isEmpty else {
                        handle.readabilityHandler = nil
                        done.signal()
                        return
                    }
                    for line in buffer.appendLines(chunk) where isAnswer(line) && answer.value.isEmpty {
                        answer.append(line)
                        done.signal()
                    }
                }
                do {
                    try process.run()
                    try stdin.fileHandleForWriting.write(contentsOf: input)
                } catch {
                    stdout.fileHandleForReading.readabilityHandler = nil
                    if process.isRunning { process.terminate() }
                    continuation.resume(returning: nil)
                    return
                }
                _ = done.wait(timeout: .now() + timeout)
                stdout.fileHandleForReading.readabilityHandler = nil
                try? stdin.fileHandleForWriting.close()
                if process.isRunning { process.terminate() }
                let line = answer.value
                continuation.resume(returning: line.isEmpty ? nil : line)
            }
        }
    }

    /// Opens Terminal running `executable arguments`, for sign-ins that need a person.
    @MainActor
    static func openInTerminal(_ executable: URL, _ arguments: [String]) throws {
        let quoted = ([executable.path] + arguments).map { "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        // The script removes itself once Terminal has opened it.
        let script = "#!/bin/zsh\nrm -f -- \"$0\"\nclear\n" + quoted.joined(separator: " ") + "\n"
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("deck-sign-in-\(UUID().uuidString.prefix(8)).command")
        try script.write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        guard let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else {
            throw CocoaError(.fileNoSuchFile)
        }
        NSWorkspace.shared.open([file], withApplicationAt: terminal, configuration: NSWorkspace.OpenConfiguration())
    }
}

/// Bytes appended from several threads.
nonisolated final class LockedData: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()

    func append(_ chunk: Data) {
        guard !chunk.isEmpty else { return }
        lock.withLock { data.append(chunk) }
    }

    var value: Data {
        lock.withLock { data }
    }

    /// Adds `chunk` and returns the lines it completed, without their newlines.
    func appendLines(_ chunk: Data) -> [Data] {
        lock.withLock {
            data.append(chunk)
            var lines: [Data] = []
            while let newline = data.firstIndex(of: 0x0A) {
                lines.append(Data(data[data.startIndex..<newline]))
                data.removeSubrange(data.startIndex...newline)
            }
            return lines
        }
    }
}
