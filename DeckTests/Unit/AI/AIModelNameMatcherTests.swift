import Testing

@Suite("Model names typed in a terminal")
struct AIModelNameMatcherTests {
    private let matcher = AIModelNameMatcher(accounts: [
        ("claude", [
            AIModelInfo(id: "opus", name: "Claude Opus"),
            AIModelInfo(id: "sonnet", name: "Claude Sonnet"),
        ]),
        ("chatgpt", [
            AIModelInfo(id: "gpt-6.2-sol", name: "GPT-6.2 Sol"),
            AIModelInfo(id: "gpt-6.2-terra", name: "GPT-6.2 Terra"),
        ]),
        ("openrouter", [AIModelInfo(id: "anthropic/claude-opus-5.5", name: "Anthropic: Claude Opus 5.5")]),
    ])

    @Test("Ids and names match exactly, whatever their case", arguments: [
        ("opus", "claude", "opus"), ("Claude Sonnet", "claude", "sonnet"), ("GPT-6.2-SOL", "chatgpt", "gpt-6.2-sol"),
        ("anthropic/claude-opus-5.5", "openrouter", "anthropic/claude-opus-5.5"),
    ])
    func exact(typed: String, account: String, model: String) {
        #expect(matcher.match(typed) == .found(account, model: model))
    }

    @Test("Part of a name is enough when one model fits")
    func partial() {
        #expect(matcher.match("sol") == .found("chatgpt", model: "gpt-6.2-sol"))
        #expect(matcher.match("6.2 terra") == .found("chatgpt", model: "gpt-6.2-terra"))
    }

    @Test("The account in use is asked first")
    func accountOrder() {
        #expect(matcher.match("claude opus") == .found("claude", model: "opus"))
        #expect(matcher.match("opus 5.5") == .found("openrouter", model: "anthropic/claude-opus-5.5"))
    }

    @Test("Several models that fit are named, none is guessed")
    func ambiguous() {
        #expect(matcher.match("gpt") == .ambiguous(["GPT-6.2 Sol", "GPT-6.2 Terra"]))
        #expect(matcher.match("llama") == .none)
        #expect(matcher.match("  ") == .none)
    }
}
