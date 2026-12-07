// Stand-ins for the command-line agents, run by the session tests as child processes of their own
// binary. They speak the same protocols over stdin and stdout as Claude Code (stream-json) and as
// an ACP agent, and act on words in the prompt: "slow" streams until stopped, "die" exits
// mid-answer, "permission" asks before two tools. What they did is appended to a log file.

import Foundation

enum StandInAgent {
    static let kindVariable = "DECK_STAND_IN_AGENT"
    static let folderVariable = "DECK_STAND_IN_FOLDER"

    /// Runs the stand-in named in the environment, if there is one, and exits.
    static func runIfRequested() {
        let environment = ProcessInfo.processInfo.environment
        guard let kind = environment[kindVariable], let folder = environment[folderVariable] else { return }
        let agent = Channel(folder: URL(fileURLWithPath: folder))
        switch kind {
        case "claude": ClaudeStandIn(channel: agent).run()
        case "acp": ACPStandIn(channel: agent).run()
        default: break
        }
        exit(0)
    }
}

/// Lines in from stdin on a thread of their own, lines out to stdout, and a shared log.
final class Channel: @unchecked Sendable {
    let folder: URL
    private let lock = NSLock()
    private let available = DispatchSemaphore(value: 0)
    private var queue: [String] = []
    private var closed = false

    init(folder: URL) {
        self.folder = folder
        Thread.detachNewThread { [self] in
            while let line = readLine(strippingNewline: true) {
                lock.withLock { queue.append(line) }
                available.signal()
            }
            lock.withLock { closed = true }
            available.signal()
        }
    }

    /// The next line, waiting for it; nil once stdin has closed.
    func next() -> [String: Any]? {
        while true {
            if let line = take() { return line }
            if lock.withLock({ closed }) { return nil }
            available.wait()
        }
    }

    /// A line already waiting, without blocking.
    func take() -> [String: Any]? {
        lock.withLock {
            guard !queue.isEmpty else { return nil }
            let line = queue.removeFirst()
            return (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any] ?? [:]
        }
    }

    func send(_ object: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: object) else { return }
        FileHandle.standardOutput.write(data + Data([0x0A]))
    }

    func log(_ entry: String) {
        let file = folder.appendingPathComponent("log.txt")
        let line = Data((entry + "\n").utf8)
        if let handle = try? FileHandle(forWritingTo: file) {
            handle.seekToEndOfFile()
            handle.write(line)
            try? handle.close()
        } else {
            try? line.write(to: file)
        }
    }

    /// Sessions the stand-in has saved, to continue in a later process.
    func knows(_ session: String) -> Bool {
        FileManager.default.fileExists(atPath: folder.appendingPathComponent("session-\(session)").path)
    }

    func save(_ session: String) {
        FileManager.default.createFile(atPath: folder.appendingPathComponent("session-\(session)").path, contents: nil)
    }
}

/// Claude Code's stream-json, enough of it to drive a session.
struct ClaudeStandIn {
    let channel: Channel

    func run() {
        let arguments = CommandLine.arguments
        func value(_ flag: String) -> String? {
            arguments.firstIndex(of: flag).flatMap { $0 + 1 < arguments.count ? arguments[$0 + 1] : nil }
        }
        var model = value("--model") ?? "default"
        let resume = value("--resume")
        let session = resume ?? value("--session-id") ?? "none"
        channel.log("claude start session=\(session) resume=\(resume != nil) model=\(model) effort=\(value("--effort") ?? "")")
        if let resume, !channel.knows(resume) {
            channel.send(["type": "result", "subtype": "error_during_execution", "is_error": true,
                          "errors": ["No conversation found with session ID: \(resume)"]])
            exit(1)
        }
        var turns = 0
        while let message = channel.next() {
            switch message["type"] as? String {
            case "control_request":
                let request = message["request"] as? [String: Any] ?? [:]
                if request["subtype"] as? String == "set_model", let next = request["model"] as? String { model = next }
                channel.send(["type": "control_response", "response": ["subtype": "success", "request_id": message["request_id"] ?? ""]])
            case "user":
                turns += 1
                channel.save(session)
                let content = (message["message"] as? [String: Any])?["content"] as? [[String: Any]] ?? []
                let text = content.compactMap { $0["text"] as? String }.joined()
                for source in content.compactMap({ $0["source"] as? [String: Any] }) {
                    channel.log("claude picture \(source["media_type"] ?? "") \(source["data"] ?? "")")
                }
                channel.send(["type": "system", "subtype": "init", "session_id": session, "model": model, "mcp_servers": []])
                answer(text, turn: turns, model: model)
            default:
                break
            }
        }
    }

    private func answer(_ text: String, turn: Int, model: String) {
        func delta(_ piece: String) {
            channel.send(["type": "stream_event", "event": ["type": "content_block_delta", "delta": ["type": "text_delta", "text": piece]]])
        }
        if text.contains("die") {
            delta("going")
            exit(3)
        }
        if text.contains("slow") {
            for count in 1...400 {
                if let line = channel.take(), line["type"] as? String == "control_request" {
                    channel.send(["type": "control_response", "response": ["subtype": "success", "request_id": line["request_id"] ?? ""]])
                    channel.send(["type": "result", "subtype": "error_during_execution", "is_error": true])
                    return
                }
                delta("\(count) ")
                Thread.sleep(forTimeInterval: 0.02)
            }
        }
        delta("echo: \(text)")
        delta(" (model \(model), turn \(turn))")
        channel.send(["type": "rate_limit_event", "rate_limit_info": ["unifiedWindows": ["five_hour": ["utilization": 0.5, "resetsAt": 2_000_000_000]]]])
        channel.send(["type": "result", "subtype": "success", "is_error": false, "result": ""])
    }
}

/// An agent over the Agent Client Protocol.
struct ACPStandIn {
    let channel: Channel

    func run() {
        channel.log("acp start")
        let needsSignIn = ProcessInfo.processInfo.environment["DECK_STAND_IN_SIGN_IN"] == "1"
        var signedIn = !needsSignIn
        var model = "default"
        var turns = 0
        var nextRequest = 100
        while let message = channel.next() {
            let id = message["id"]
            let params = message["params"] as? [String: Any] ?? [:]
            switch message["method"] as? String {
            case "initialize":
                let takesPictures = ProcessInfo.processInfo.environment["DECK_STAND_IN_PICTURES"] == "1"
                reply(id, ["protocolVersion": 1, "agentCapabilities": ["loadSession": true, "promptCapabilities": ["image": takesPictures]] as [String: Any]])
            case "authenticate":
                signedIn = true
                channel.log("acp authenticate \(params["methodId"] ?? "")")
                reply(id, [:])
            case "session/new":
                guard signedIn else {
                    channel.send(["jsonrpc": "2.0", "id": id ?? 0, "error": ["code": -32000, "message": "Authentication required"]])
                    continue
                }
                let session = UUID().uuidString
                channel.save(session)
                let system = ((params["_meta"] as? [String: Any])?["antigravity"] as? [String: Any])?["systemPrompt"] as? [String: Any]
                channel.log("acp new servers=\((params["mcpServers"] as? [Any])?.count ?? 0) system=\(system?["append"] as? String ?? "")")
                reply(id, ["sessionId": session])
            case "session/load":
                let session = params["sessionId"] as? String ?? ""
                guard channel.knows(session) else {
                    channel.send(["jsonrpc": "2.0", "id": id ?? 0, "error": ["code": -32602, "message": "unknown session"]])
                    continue
                }
                channel.log("acp load")
                update(session, ["sessionUpdate": "user_message_chunk", "content": ["type": "text", "text": "earlier question"]])
                update(session, ["sessionUpdate": "agent_message_chunk", "content": ["type": "text", "text": "earlier answer"]])
                reply(id, [:])
            case "session/set_model":
                model = params["modelId"] as? String ?? model
                channel.log("acp model \(model)")
                reply(id, [:])
            case "session/prompt":
                turns += 1
                let session = params["sessionId"] as? String ?? ""
                let blocks = params["prompt"] as? [[String: Any]] ?? []
                let text = blocks.first?["text"] as? String ?? ""
                for block in blocks where block["type"] as? String == "image" { channel.log("acp picture \(block["mimeType"] ?? "") \(block["data"] ?? "")") }
                prompt(text, id: id, session: session, turn: turns, model: model, nextRequest: &nextRequest)
            default:
                break
            }
        }
    }

    private func prompt(_ text: String, id: Any?, session: String, turn: Int, model: String, nextRequest: inout Int) {
        func chunk(_ piece: String) {
            update(session, ["sessionUpdate": "agent_message_chunk", "content": ["type": "text", "text": piece]])
        }
        if text.contains("die") {
            chunk("going")
            exit(3)
        }
        if text.contains("permission") {
            var outcomes: [String] = []
            let asks = [("mcp_deck_lookup", session), ("read_file", session), ("mcp_deck_lookup", "another-session")]
            for (name, askingSession) in asks {
                nextRequest += 1
                channel.send(["jsonrpc": "2.0", "id": nextRequest, "method": "session/request_permission", "params": [
                    "sessionId": askingSession,
                    "toolCall": ["toolCallId": "c\(nextRequest)", "name": name, "title": "Run \(name)"],
                    "options": [["optionId": "yes", "kind": "allow_once"], ["optionId": "no", "kind": "reject_once"]]
                ]])
                while let answer = channel.next() {
                    guard answer["id"] as? Int == nextRequest else { continue }
                    let outcome = (answer["result"] as? [String: Any])?["outcome"] as? [String: Any]
                    outcomes.append("\(name)=\(outcome?["optionId"] as? String ?? "cancelled")")
                    break
                }
            }
            chunk(outcomes.joined(separator: " "))
            reply(id, ["stopReason": "end_turn"])
            return
        }
        if text.contains("slow") {
            for count in 1...400 {
                if let line = channel.take(), line["method"] as? String == "session/cancel" {
                    reply(id, ["stopReason": "cancelled"])
                    return
                }
                chunk("\(count) ")
                Thread.sleep(forTimeInterval: 0.02)
            }
        }
        chunk("echo: \(text)")
        chunk(" (model \(model), turn \(turn))")
        update(session, ["sessionUpdate": "usage_update", "used": 100, "size": 1000])
        reply(id, ["stopReason": "end_turn"])
    }

    private func update(_ session: String, _ update: [String: Any]) {
        channel.send(["jsonrpc": "2.0", "method": "session/update", "params": ["sessionId": session, "update": update]])
    }

    private func reply(_ id: Any?, _ result: [String: Any]) {
        channel.send(["jsonrpc": "2.0", "id": id ?? 0, "result": result])
    }
}
