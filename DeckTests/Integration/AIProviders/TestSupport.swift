// Standalone regression harness. No user preferences, Keychain, OAuth, or tools are accessed.
import Foundation

enum DeckUserDefaults {
    static var aiProviderType = "openai_api"
    static var aiChatGPTModel = ""
    static var aiChatGPTEffort = ""
    static var aiClaudeModel = ""
    static var aiClaudeEffort = ""
    static var aiCursorModel = ""
    static var aiGeminiModel = ""
    static var aiGeminiEffort = ""
    static var aiOpenRouterModel = ""
    static var aiCompatibleBaseURL = ""
    static var aiCompatibleModel = ""
    static var aiRulesProviderType = ""
    static var aiRulesModel = ""
    static var aiRulesEffort = ""
    static var aiOpenAIBaseURL = "https://api.openai.com/v1"
    static var aiOpenAIModel = ""
    static var aiAnthropicBaseURL = "https://api.anthropic.com/v1"
    static var aiAnthropicModel = ""
    static var aiAnthropicEffort = ""
    static var aiOllamaBaseURL = "http://localhost:11434"
    static var aiOllamaModel = ""
    static var aiLocalAIClient = "ollama"
    static var aiModelCatalogVersion = 0
}

final class AIKeychainService {
    static let shared = AIKeychainService()
    var keys: [AIProviderType: String] = [:]
    func getAPIKey(for provider: AIProviderType) -> String? { keys[provider] }
    func deleteAPIKey(for provider: AIProviderType) { keys[provider] = nil }
}

enum AIOAuthError: Error { case unexpectedAccess }
final class AIOAuthService {
    static let shared = AIOAuthService()
    var accessCount = 0
    func isLoggedIn() -> Bool { false }
    func validAccessToken() async throws -> String { accessCount += 1; throw AIOAuthError.unexpectedAccess }
    func forceRefreshAccessToken() async throws -> String { accessCount += 1; throw AIOAuthError.unexpectedAccess }
    func currentAccountId() -> String? { nil }
}

struct ClipboardItem {
    enum ItemType { case text, url, code, color, image, richText, file }
    var itemType: ItemType
    var searchText: String
    var id: Int?
    var uniqueId: String
    var ocrTextForImage: String?
    var isFileURLImage = false
}

/// Keeps what would be logged out of the test's output.
actor SilentLog {
    func debug(_: String) {}
    func warn(_: String) {}
    func error(_: String) {}
}
let log = SilentLog()

struct AIToolExecutionContext: Sendable {
    func reporting(to other: @escaping @Sendable (AIToolCall) -> Void) -> AIToolExecutionContext { self }
}

enum AIToolExecutionContextScope {
    @TaskLocal static var current: AIToolExecutionContext?
}

final class AIToolService: @unchecked Sendable {
    static let shared = AIToolService()
    /// The tools that were run before their round was complete.
    private(set) var early: [String] = []

    func runsConcurrently(_ tool: String) -> Bool { tool.hasPrefix("read") }

    func execute(_ call: AIToolCall) async -> AIToolExecutionResult {
        early.append(call.id)
        return Self.result(of: call)
    }

    private static func result(of call: AIToolCall) -> AIToolExecutionResult {
        var call = call
        call.result = .string("fixture tool result")
        return AIToolExecutionResult(toolCall: call, outputText: "fixture tool result")
    }

    func executeBatch(
        _ calls: [AIToolCall], round: AIToolRound? = nil, onProgress: (@Sendable (AIToolExecutionResult) async -> Void)? = nil
    ) async throws -> [AIToolExecutionResult] {
        try Task.checkCancellation()
        var results: [AIToolExecutionResult] = []
        for call in calls {
            let begun = await round?.result(of: call)
            let result = begun ?? Self.result(of: call)
            results.append(result)
            await onProgress?(result)
        }
        return results
    }
}

final class FixtureURLProtocol: URLProtocol {
    static var handler: ((URLRequest) throws -> (Int, String, String))!
    static var holdOpen: ((FixtureURLProtocol) -> Void)?
    static var didStop: ((FixtureURLProtocol) -> Void)?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            let (code, type, body) = try Self.handler(request)
            let response = HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": type])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            if let holdOpen = Self.holdOpen {
                holdOpen(self)
            } else {
                finish()
            }
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    func finish() { client?.urlProtocolDidFinishLoading(self) }
    override func stopLoading() { Self.didStop?(self) }
}
