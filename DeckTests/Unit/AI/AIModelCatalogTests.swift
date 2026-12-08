import Foundation
import Testing

/// Model lists and sign-in states are read from what each provider prints or returns.
@Suite("AI model catalog")
struct AIModelCatalogTests {
    private func data(_ text: String) -> Data {
        Data(text.utf8)
    }

    // MARK: Claude Code

    @Test("Claude Code's sign-in status names the account and its plan")
    func claudeAuthStatus() throws {
        let signedIn = try #require(AIModelCatalog.claudeAuthStatus(data(#"{"loggedIn":true,"email":"a@example.com","subscriptionType":"max"}"#)))
        #expect(signedIn == AIAccountIdentity(signedIn: true, email: "a@example.com", plan: "Max"))

        let signedOut = try #require(AIModelCatalog.claudeAuthStatus(data(#"{"loggedIn":false}"#)))
        #expect(!signedOut.signedIn)
        #expect(AIModelCatalog.claudeAuthStatus(data("Not logged in")) == nil)
    }

    @Test("The account Claude Code remembers is read from its configuration")
    func claudeConfigAccount() throws {
        let account = try #require(AIModelCatalog.claudeConfigAccount(data(
            #"{"oauthAccount":{"accountUuid":"u","emailAddress":"a@example.com","planDisplayName":"Max 20x"}}"#
        )))
        #expect(account == AIAccountIdentity(signedIn: true, email: "a@example.com", plan: "Max 20x"))
        #expect(AIModelCatalog.claudeConfigAccount(data(#"{"numStartups":3}"#)) == nil)
    }

    @Test("Claude Code's aliases each take efforts")
    func claudeAliases() {
        #expect(AIModelCatalog.claudeCode.map(\.id) == ["fable", "opus", "sonnet", "haiku"])
        #expect(AIModelCatalog.claudeCode.allSatisfy { !$0.efforts.isEmpty })
    }

    // MARK: ChatGPT

    @Test("The ChatGPT model list keeps listed models in the provider's order")
    func codexModels() {
        let models = AIModelCatalog.codexModels(data("""
        {"models":[
          {"slug":"gpt-b","display_name":"GPT-6.2-Sol","priority":2,"visibility":"list",
           "supported_reasoning_levels":[{"effort":"high"},{"effort":"low"},{"effort":"high"}],"context_window":400000},
          {"slug":"gpt-hidden","priority":0,"visibility":"hide"},
          {"slug":"gpt-a","priority":1,"description":"Fast"},
          {"display_name":"No slug","priority":3}
        ]}
        """))
        #expect(models.map(\.id) == ["gpt-a", "gpt-b"])
        #expect(models[0].summary == "Fast")
        #expect(models[1].name == "GPT-6.2 Sol")
        #expect(models[1].efforts == ["low", "high"])
        #expect(models[1].contextWindow == 400_000)
    }

    @Test("Model names are written the way people write them", arguments: [
        ("GPT-6.2-Sol", "GPT-6.2 Sol"),
        ("GPT-6-astra-mini", "GPT-6 Astra Mini"),
        ("gpt-6.2-sol", "gpt-6.2-sol"),
        ("o4-mini", "o4-mini")
    ])
    func displayName(raw: String, expected: String) {
        #expect(AIModelCatalog.displayName(raw) == expected)
    }

    @Test("The plan is read from the public claims of the id token")
    func chatGPTIdentity() {
        let claims = #"{"email":"a@example.com","https://api.openai.com/auth":{"chatgpt_plan_type":"pro"}}"#
        let payload = Data(claims.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        let identity = AIModelCatalog.chatGPTIdentity(idToken: "header.\(payload).signature")
        #expect(identity == AIAccountIdentity(signedIn: true, email: "a@example.com", plan: "Pro 200"))
        #expect(AIModelCatalog.chatGPTIdentity(idToken: nil) == AIAccountIdentity(signedIn: false, email: nil, plan: nil))
    }

    @Test("ChatGPT plans go by their price tier", arguments: [
        ("prolite", "Pro 100"), ("pro", "Pro 200"), ("promax", "Pro 500"), ("plus", "Plus"),
        ("team", "Business"), ("ent26", "Enterprise"), ("edu_plus", "Edu Plus")
    ])
    func chatGPTPlanName(raw: String, expected: String) {
        #expect(AIModelCatalog.chatGPTPlanName(raw) == expected)
    }

    @Test("An unknown ChatGPT plan has no name")
    func unknownChatGPTPlan() {
        #expect(AIModelCatalog.chatGPTPlanName("unknown") == nil)
        #expect(AIModelCatalog.chatGPTPlanName(nil) == nil)
    }

    // MARK: Cursor

    @Test("Cursor's model list drops markers, colors and repeats")
    func cursorModels() {
        let models = AIModelCatalog.cursorModels("""
        Available models

        auto - Auto (current)
        gpt-6 - GPT-6 (default)
        sonnet-4.5-thinking - Sonnet 4.5 Thinking
        auto - Auto
        \u{1B}[2mTip: use --model <id> to switch.\u{1B}[0m
        """)
        #expect(models.map(\.id) == ["auto", "gpt-6", "sonnet-4.5-thinking"])
        #expect(models.map(\.name) == ["Auto", "GPT-6", "Sonnet 4.5 Thinking"])
    }

    @Test("Cursor's status names the signed-in account")
    func cursorStatus() throws {
        let status = try #require(AIModelCatalog.cursorStatus(data(#"{"isAuthenticated":true,"userInfo":{"email":"a@example.com"}}"#)))
        #expect(status == AIAccountIdentity(signedIn: true, email: "a@example.com", plan: nil))
    }

    // MARK: Antigravity

    @Test("One model offered at several efforts becomes one entry")
    func antigravityModels() {
        let models = AIModelCatalog.antigravityModels("""
        gemini-4-pro-low\tGemini 4 Pro (Low)
        gemini-4-pro-high\tGemini 4 Pro (High)
        gemini-4-flash\tGemini 4 Flash
        Some heading without a tab
        """)
        #expect(models.map(\.id) == ["gemini-4-pro", "gemini-4-flash"])
        #expect(models[0].name == "Gemini 4 Pro")
        #expect(models[0].efforts == ["low", "high"])
        #expect(models[1].efforts.isEmpty)
    }

    @Test("A folded model is run at the chosen effort, or the middle one")
    func antigravityModelID() {
        #expect(AIModelCatalog.antigravityModelID("m", effort: "high", offered: ["low", "high"]) == "m-high")
        #expect(AIModelCatalog.antigravityModelID("m", effort: nil, offered: ["low", "medium", "high"]) == "m-medium")
        #expect(AIModelCatalog.antigravityModelID("m", effort: "max", offered: ["low", "high"]) == "m-high")
        #expect(AIModelCatalog.antigravityModelID("m", effort: "high", offered: []) == "m")
    }

    // MARK: API lists

    @Test("The Anthropic API list comes newest first")
    func anthropicModels() {
        let models = AIModelCatalog.anthropicModels(data("""
        {"data":[
          {"id":"claude-old","display_name":"Old","created_at":"2025-01-01T00:00:00Z"},
          {"id":"claude-new","display_name":"New","created_at":"2026-06-01T00:00:00Z","max_input_tokens":1000000,"max_tokens":128000,
           "capabilities":{"effort":{"supported":true,"low":{"supported":true},"max":{"supported":true},"xhigh":{"supported":false}}}}
        ]}
        """))
        #expect(models.map(\.id) == ["claude-new", "claude-old"])
        #expect(models.map(\.name) == ["New", "Old"])
        #expect(models.map(\.efforts) == [["low", "max"], []])
        #expect(models.map(\.contextWindow) == [1_000_000, nil])
        #expect(models.map(\.longestAnswer) == [128_000, nil])
    }

    @Test("Servers name the context window in their own ways", arguments: [
        (#"{"id":"m","context_length":8192}"#, 8_192),
        (#"{"id":"m","max_model_len":32768}"#, 32_768),
        (#"{"id":"m","max_context_length":131072,"loaded_context_length":4096}"#, 4_096),
        (#"{"id":"m","meta":{"n_ctx_train":40960}}"#, 40_960)
    ])
    func contextWindows(row: String, window: Int) {
        #expect(AIModelCatalog.openAICompatibleModels(data(#"{"data":[\#(row)]}"#), chatOnly: false).first?.contextWindow == window)
    }

    @Test("Ollama's model file counts before what the model was trained for")
    func ollamaWindows() {
        let trained = #""model_info":{"general.architecture":"qwen3","qwen3.context_length":40960}"#
        #expect(AIModelCatalog.ollamaWindow(data("{\(trained)}")) == 40_960)
        #expect(AIModelCatalog.ollamaWindow(data(#"{"parameters":"stop  x\nnum_ctx                        65536",\#(trained)}"#)) == 65_536)
        #expect(AIModelCatalog.ollamaWindow(data("{}")) == nil)
    }

    @Test("OpenAI's own list keeps chat models only, newest first")
    func openAIModels() {
        let body = data("""
        {"data":[
          {"id":"gpt-old","created":1},
          {"id":"text-embedding-3-large","created":5},
          {"id":"gpt-new","created":9},
          {"id":"o4-mini","created":3},
          {"id":"whisper-1","created":7}
        ]}
        """)
        #expect(AIModelCatalog.openAICompatibleModels(body, chatOnly: true).map(\.id) == ["gpt-new", "o4-mini", "gpt-old"])
        #expect(AIModelCatalog.openAICompatibleModels(body, chatOnly: false).count == 5)
    }

    @Test("Chat models are told apart from other OpenAI models", arguments: [
        ("gpt-6.2-sol", true), ("o3", true), ("chatgpt-4o-latest", true),
        ("gpt-image-1", false), ("text-embedding-3-small", false), ("gpt-4o-realtime-preview", false), ("dall-e-3", false)
    ])
    func chatModelFilter(id: String, isChat: Bool) {
        #expect(AIModelCatalog.isOpenAIChatModel(id) == isChat)
    }

    @Test("OpenRouter and Ollama lists are read with their names")
    func openRouterAndOllama() {
        let openRouter = AIModelCatalog.openRouterModels(data("""
        {"data":[{"id":"a/old","name":"Old","created":1},{"id":"b/new","name":"New","created":2,"context_length":128000}]}
        """))
        #expect(openRouter.map(\.id) == ["b/new", "a/old"])
        #expect(openRouter[0].contextWindow == 128_000)

        let ollama = AIModelCatalog.ollamaModels(data(#"{"models":[{"name":"qwen3:8b"},{"model":"llama4"},{"size":1}]}"#))
        #expect(ollama.map(\.id) == ["qwen3:8b", "llama4"])
    }

    // MARK: Pictures

    @Test("Lists that say which models see pictures are believed")
    func listedSight() {
        let anthropic = AIModelCatalog.anthropicModels(data(#"{"data":[{"id":"a","capabilities":{"image_input":{"supported":true}}},{"id":"b"}]}"#))
        #expect(Set(anthropic.map(\.seesPictures)) == [true, nil])
        let openRouter = AIModelCatalog.openRouterModels(data("""
        {"data":[{"id":"a","created":2,"architecture":{"input_modalities":["text","image"]}},{"id":"b","created":1,"architecture":{"input_modalities":["text"]}}]}
        """))
        #expect(openRouter.map(\.seesPictures) == [true, false])
        let chatGPT = AIModelCatalog.codexModels(data(#"{"models":[{"slug":"a","input_modalities":["text","image"]},{"slug":"b"}]}"#))
        #expect(chatGPT.map(\.seesPictures) == [true, nil])
        #expect(AIModelCatalog.ollamaSeesPictures(data(#"{"capabilities":["completion","vision"]}"#)) == true)
        #expect(AIModelCatalog.ollamaSeesPictures(data(#"{"capabilities":["completion"]}"#)) == false)
        #expect(AIModelCatalog.ollamaSeesPictures(data("{}")) == nil)
    }

    @Test("Where no list says it, the name does", arguments: [
        ("gpt-6.2-sol", true), ("gpt-4o-mini", true), ("o3", true), ("gpt-4", false), ("gpt-3.5-turbo", false), ("o3-mini-2025-01-31", false)
    ])
    func openAISight(model: String, sees: Bool) {
        #expect(AIModelCatalog.openAISeesPictures(model) == sees)
    }

    @Test("On other servers a model sees only when its name says so", arguments: [
        ("qwen3-vl:8b", true), ("Qwen/Qwen2.5-VL-7B-Instruct", true), ("llava:13b", true), ("google/gemma-3-27b-it", true), ("glm-4.5v", true),
        ("llama3.2-vision", true), ("deepseek-chat", false), ("qwen3:8b", false), ("glm-4.6", false), ("mistral-large", false), ("revllm", false)
    ])
    func namedSight(model: String, sees: Bool) {
        #expect(AIModelCatalog.namesSight(model) == sees)
    }

    // MARK: Shared

    @Test("Plan names are capitalized and keep their multipliers", arguments: [
        ("max", "Max"), ("max_20x", "Max 20x"), ("team-plus", "Team Plus"), ("pro", "Pro")
    ])
    func planName(raw: String, expected: String) {
        #expect(AIModelCatalog.planName(raw) == expected)
    }

    @Test("A missing plan stays missing")
    func emptyPlanName() {
        #expect(AIModelCatalog.planName(nil) == nil)
        #expect(AIModelCatalog.planName("  ") == nil)
    }

    @Test("Efforts are listed once each, least first")
    func sortedEfforts() {
        #expect(AIModelCatalog.sortedEfforts(["max", "low", "unknown", "medium", "low"]) == ["low", "medium", "max", "unknown"])
    }
}
