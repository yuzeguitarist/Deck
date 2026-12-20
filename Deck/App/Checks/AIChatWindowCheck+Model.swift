// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#if DEBUG
import AppKit
import Vision

extension AIChatWindowCheck {
    /// Answers from a script, so nothing leaves the Mac and every state can be held still.
    final class StandInModel: AIProviderProtocol {
        enum Step {
            case text(String)
            case call(AIToolCall)
            /// Runs a tool itself and waits for it, as an agent does through Deck's MCP server: in a task
            /// of its own, which stopping the answer does not cancel.
            case run(AIToolCall)
            /// Runs several tools at once, as an agent can.
            case together([AIToolCall])
            /// Waits for some milliseconds.
            case pause(Int)
            /// Waits until the check lets it go on.
            case hold
            case fail(Error)
            /// Refuses a chat with pictures in it, as a service does whose model cannot see.
            case refusePictures
        }

        let providerType = AIProviderType.claude
        let name = "Stand-in"
        var currentModel: String { AIProviderConfiguration.fromUserDefaults().model(for: .claude) }
        let contextWindowSize = 200_000
        let isConfigured = true
        let managesOwnContext = true

        var script: [Step] = []
        /// What it was sent last.
        private(set) var received: [AIMessage] = []
        private(set) var receivedEffort: String?
        /// The tools it ran itself, as they answered.
        private(set) var ran: [AIToolCall] = []
        private(set) var tools: [String] = []
        /// How often it was asked.
        private(set) var requests = 0
        private(set) var holdCount = 0
        private var activeHolds: Set<Int> = []
        var isHolding: Bool { !activeHolds.isEmpty }
        private var task: Task<Void, Never>?

        /// Waits for a pause reached after the check started the request or released its previous pause.
        func waitForHold(after previous: Int, timeout: Duration = .seconds(4), line: Int = #line) async throws -> Int {
            let end = ContinuousClock.now + timeout
            while ContinuousClock.now < end {
                if let hold = activeHolds.filter({ $0 > previous }).min() { return hold }
                try await Task.sleep(for: .milliseconds(5))
            }
            throw Failure(description: "the model did not reach a pause after \(previous) (line \(line))")
        }

        func goOn(_ hold: Int, line: Int = #line) throws {
            guard activeHolds.remove(hold) != nil else {
                throw Failure(description: "the model was no longer at pause \(hold) (line \(line))")
            }
        }

        func sendMessage(
            messages: [AIMessage], tools: [AIToolDefinition], stream: Bool, context: AIProviderCallContext?
        ) -> AsyncThrowingStream<AIStreamEvent, Error> {
            let script = script
            received = messages
            receivedEffort = AIProviderConfiguration.fromUserDefaults().effort(for: providerType)
            self.tools = tools.map(\.name)
            requests += 1
            return AsyncThrowingStream { continuation in
                let task = Task {
                    var text = ""
                    for step in script {
                        guard !Task.isCancelled else { break }
                        switch step {
                        case .text(let piece):
                            text += piece
                            continuation.yield(.textDelta(piece))
                        case .call(let call):
                            continuation.yield(.toolCall(call))
                        case .run(let call):
                            let execution = await Task { await AIToolService.shared.execute(call) }.value
                            self.ran.append(execution.toolCall)
                            continuation.yield(.toolCall(execution.toolCall))
                        case .together(let calls):
                            await withTaskGroup(of: AIToolCall.self) { group in
                                for call in calls { group.addTask { await AIToolService.shared.execute(call).toolCall } }
                                for await call in group { continuation.yield(.toolCall(call)) }
                            }
                        case .pause(let time):
                            try? await Task.sleep(for: .milliseconds(time))
                        case .hold:
                            self.holdCount += 1
                            let hold = self.holdCount
                            self.activeHolds.insert(hold)
                            while self.activeHolds.contains(hold), !Task.isCancelled { try? await Task.sleep(for: .milliseconds(5)) }
                            self.activeHolds.remove(hold)
                        case .fail(let error):
                            continuation.finish(throwing: error)
                            return
                        case .refusePictures where messages.contains { !$0.seenPictures.isEmpty }:
                            continuation.finish(throwing: AIProviderError.httpStatus(400, #"{"error":{"message":"This model does not support image input"}}"#))
                            return
                        case .refusePictures:
                            break
                        }
                    }
                    if Task.isCancelled {
                        continuation.finish(throwing: AIProviderError.cancelled)
                    } else {
                        continuation.yield(.done(.assistant(text: text)))
                        continuation.finish()
                    }
                }
                self.task = task
                continuation.onTermination = { _ in task.cancel() }
            }
        }

        func cancelCurrentRequest() {
            task?.cancel()
        }
    }

    /// A picture with words in it.
    static func samplePicture(size: CGSize = CGSize(width: 720, height: 460)) throws -> Data {
        let image = NSImage(size: size, flipped: true) { frame in
            NSGradient(colors: [NSColor(red: 0.99, green: 0.93, blue: 0.82, alpha: 1), NSColor(red: 0.98, green: 0.74, blue: 0.62, alpha: 1)])?.draw(in: frame, angle: 60)
            NSColor.white.setFill()
            NSBezierPath(roundedRect: frame.insetBy(dx: 90, dy: 70), xRadius: 22, yRadius: 22).fill()
            for (line, text) in ["Invoice 2026-114", "Total 1,280.00 EUR", "Due in 30 days"].enumerated() {
                (text as NSString).draw(at: NSPoint(x: 130, y: 120 + line * 72), withAttributes: [
                    .font: NSFont.systemFont(ofSize: line == 0 ? 40 : 30, weight: line == 0 ? .bold : .regular), .foregroundColor: NSColor(white: 0.12, alpha: 1)
                ])
            }
            return true
        }
        guard let tiff = image.tiffRepresentation, let data = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else {
            throw Failure(description: "there is no picture to attach")
        }
        return data
    }

    /// Whether Vision can recognize text on this Mac. On the virtual machines of GitHub it fails with an error.
    static func canReadPictures() throws -> Bool {
        let handler = VNImageRequestHandler(data: try samplePicture())
        return (try? handler.perform([VNRecognizeTextRequest()])) != nil
    }

    static let answer = """
    # 季度总结怎么写

    一份好的总结先说**结果**，再说*原因*。读的人通常只看前三行，所以把结论放在最前面，细节用 `附录` 收起来。

    ## 三个步骤

    1. 先列出这个季度最重要的三件事
    2. 每件事写一句话说明结果，带上数字
       - 收入增长 **12%**，来自续费
       - 新用户 3,400 人
    3. 最后写下个季度的计划

    > 写不出结果的事，多半不值得放进总结。
    > 这句话听起来严格，但很有用。

    ### 待办

    - [x] 整理数据
    - [ ] 给 Alice 看一遍初稿
    - [ ] 周五前发出

    ---

    更多写法可以看 [这份指南](https://example.com/guide)，或者直接访问 https://example.com/templates/quarterly-report。
    """

    static let codeAnswer = """
    下面的脚本把剪贴板里的链接整理成一张表：

    ```swift
    struct Link: Codable {
        let title: String
        let address: URL
        // Counts how often it was opened.
        var visits = 0
    }

    func table(of links: [Link]) -> String {
        links.sorted { $0.visits > $1.visits }.map { "| \\($0.title) | \\($0.address.absoluteString) | \\($0.visits) |" }.joined(separator: "\\n")
    }
    ```

    运行后得到：

    | 名称 | 地址 | 打开次数 | 上次打开 |
    | :--- | :--- | ---: | :---: |
    | Swift 文档 | `swift.org/documentation` | 128 | 昨天 |
    | 设计规范 | example.com/design | 64 | 3 天前 |
    | 发布清单，包括签名、公证和上传到网站的每一步 | example.com/release | 12 | 上周 |

    没有标明语言的命令：

    ```
    deckclip search "invoice" --limit 5
    ```
    """
}
#endif
