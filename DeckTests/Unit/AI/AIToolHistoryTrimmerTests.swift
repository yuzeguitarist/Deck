// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Testing

@Suite("Making room while an answer calls tools")
struct AIToolHistoryTrimmerTests {
    private static let result = String(repeating: "a word and another ", count: 400)

    enum Service: CaseIterable {
        case chatCompletions, responses, anthropic

        /// A question and six tool calls with their results, as the service wants them.
        var history: [[String: Any]] {
            [["role": "user", "content": "go"]] + (0..<6).flatMap { number -> [[String: Any]] in
                switch self {
                case .chatCompletions:
                    return [["role": "assistant", "tool_calls": [["id": "\(number)"]]], ["role": "tool", "tool_call_id": "\(number)", "content": result]]
                case .responses:
                    return [["type": "function_call", "call_id": "\(number)"], ["type": "function_call_output", "call_id": "\(number)", "output": result]]
                case .anthropic:
                    let block: [String: Any] = ["type": "tool_result", "tool_use_id": "\(number)", "content": result]
                    return [["role": "assistant", "content": [["type": "tool_use", "id": "\(number)"]]], ["role": "user", "content": [block]]]
                }
            }
        }
    }

    private func removed(in history: some Sequence<[String: Any]>) -> Int {
        history.reduce(0) { $0 + String(describing: $1).components(separatedBy: AIToolHistoryTrimmer.note).count - 1 }
    }

    @Test("The earliest results go first", arguments: Service.allCases)
    func earliestFirst(service: Service) {
        var history = service.history
        let wasTrimmed = AIToolHistoryTrimmer.trim(&history, toFit: 9_000)
        #expect(wasTrimmed)
        #expect(history.count == service.history.count)
        #expect((1...3).contains(removed(in: history)))
        #expect(removed(in: history.prefix(3)) == 1)
        #expect(removed(in: history.suffix(6)) == 0)
    }

    @Test("What fits is left alone, and the newest results always", arguments: Service.allCases)
    func leftAlone(service: Service) {
        var history = service.history
        let wasTrimmed = AIToolHistoryTrimmer.trim(&history, toFit: 1_000_000)
        #expect(!wasTrimmed)
        AIToolHistoryTrimmer.trim(&history, toFit: 1)
        #expect(removed(in: history) == 3)
        let again = AIToolHistoryTrimmer.trim(&history, toFit: 1)
        #expect(!again)
    }

    @Test("Estimates are about right, and rather too high than too low", arguments: [
        ("The quick brown fox jumps over the lazy dog and runs away.", 13),
        ("会议纪要：周五之前确认报价，下周二开始排期。", 20),
        (#"{"item_id":812,"type":"text","snippet":"hello","app_name":"Notes"}"#, 24)
    ])
    func estimates(text: String, count: Int) {
        let estimate = AITokenEstimator.estimateTokenCount(for: text)
        #expect(Double(estimate) >= Double(count) * 0.9 && Double(estimate) <= Double(count) * 1.6)
        #expect(AITokenEstimator.estimateTokenCount(for: "") == 0)
    }
}
