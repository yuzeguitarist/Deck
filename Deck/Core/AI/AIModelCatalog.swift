// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Model lists and sign-in identities as each provider reports them.
// Nothing here runs a process or opens a connection: callers hand over what they read.

import Foundation

/// A model a provider offers, as its own list names it.
nonisolated struct AIModelInfo: Codable, Hashable, Sendable {
    /// What the provider is told (`--model`, the request's `model`).
    var id: String
    var name: String
    var summary: String?
    /// Reasoning efforts the model takes, least first. Empty when it has no setting.
    var efforts: [String]
    /// What the model can read and write at once, in tokens.
    var contextWindow: Int?
    /// The longest answer it writes, in tokens.
    var longestAnswer: Int?
    /// Whether it can be sent pictures, as far as its provider says so.
    var seesPictures: Bool?

    init(
        id: String, name: String, summary: String? = nil, efforts: [String] = [], contextWindow: Int? = nil, longestAnswer: Int? = nil,
        seesPictures: Bool? = nil
    ) {
        self.id = id
        self.name = name
        self.summary = summary
        self.efforts = efforts
        self.contextWindow = contextWindow
        self.longestAnswer = longestAnswer
        self.seesPictures = seesPictures
    }
}

/// Who a provider says is signed in.
nonisolated struct AIAccountIdentity: Equatable, Sendable {
    var signedIn: Bool
    var email: String?
    /// The plan as the provider names it, e.g. "Max", "Pro".
    var plan: String?
}

nonisolated enum AIModelCatalog {
    static let effortOrder = ["minimal", "low", "medium", "high", "xhigh", "max", "ultra"]

    // MARK: Claude Code

    /// Claude Code's aliases each follow the newest model of their family.
    static let claudeCode: [AIModelInfo] = [
        AIModelInfo(id: "fable", name: "Claude Fable", efforts: claudeEfforts, contextWindow: 1_000_000),
        AIModelInfo(id: "opus", name: "Claude Opus", efforts: claudeEfforts, contextWindow: 1_000_000),
        AIModelInfo(id: "sonnet", name: "Claude Sonnet", efforts: claudeEfforts, contextWindow: 1_000_000),
        AIModelInfo(id: "haiku", name: "Claude Haiku", efforts: claudeEfforts, contextWindow: 200_000)
    ]

    static let claudeEfforts = ["low", "medium", "high", "xhigh", "max"]

    /// `claude auth status` prints JSON with `loggedIn`, `email` and `subscriptionType`.
    static func claudeAuthStatus(_ data: Data) -> AIAccountIdentity? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let loggedIn = object["loggedIn"] as? Bool ?? false
        return AIAccountIdentity(
            signedIn: loggedIn,
            email: nonEmpty(object["email"] as? String),
            plan: planName(object["subscriptionType"] as? String)
        )
    }

    /// `~/.claude.json` remembers the account Claude Code signed in with.
    static func claudeConfigAccount(_ data: Data) -> AIAccountIdentity? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let account = object["oauthAccount"] as? [String: Any] else { return nil }
        let email = nonEmpty(account["emailAddress"] as? String)
        let named = email != nil || nonEmpty(account["accountUuid"] as? String) != nil
        let plan = nonEmpty(account["planDisplayName"] as? String) ?? planName(account["billingType"] as? String)
        return AIAccountIdentity(signedIn: named, email: email, plan: plan)
    }

    // MARK: ChatGPT

    /// The list the ChatGPT models endpoint returns (also kept by Codex in `models_cache.json`):
    /// listed models only, in the provider's order.
    static func codexModels(_ data: Data) -> [AIModelInfo] {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = object["models"] as? [[String: Any]] else { return [] }
        return rows
            .filter { ($0["visibility"] as? String ?? "list") == "list" }
            .sorted { ($0["priority"] as? Int ?? Int.max) < ($1["priority"] as? Int ?? Int.max) }
            .compactMap { row in
                guard let slug = nonEmpty(row["slug"] as? String) else { return nil }
                let efforts = (row["supported_reasoning_levels"] as? [[String: Any]] ?? [])
                    .compactMap { $0["effort"] as? String }
                return AIModelInfo(
                    id: slug,
                    name: displayName(row["display_name"] as? String ?? slug),
                    summary: nonEmpty(row["description"] as? String),
                    efforts: sortedEfforts(efforts),
                    contextWindow: row["context_window"] as? Int,
                    seesPictures: takesImages(row["input_modalities"])
                )
            }
    }

    /// "GPT-6.2-Sol" as people write it: "GPT-6.2 Sol".
    static func displayName(_ name: String) -> String {
        let parts = name.split(separator: "-").map(String.init)
        guard parts.count > 2, parts[0].uppercased() == parts[0] else { return name }
        let tail = parts.dropFirst(2).map { $0.prefix(1).uppercased() + $0.dropFirst() }
        return parts[0] + "-" + parts[1] + " " + tail.joined(separator: " ")
    }

    /// The plan an OpenAI id token names in its public claims.
    static func chatGPTIdentity(idToken: String?) -> AIAccountIdentity {
        guard let idToken, let claims = jwtClaims(idToken) else {
            return AIAccountIdentity(signedIn: idToken != nil, email: nil, plan: nil)
        }
        let auth = claims["https://api.openai.com/auth"] as? [String: Any]
        return AIAccountIdentity(
            signedIn: true,
            email: nonEmpty(claims["email"] as? String),
            plan: chatGPTPlanName(auth?["chatgpt_plan_type"] as? String)
        )
    }

    /// A ChatGPT plan by the name its price tier goes by; the plan id says "prolite" for the $100 Pro.
    static func chatGPTPlanName(_ raw: String?) -> String? {
        guard let id = nonEmpty(raw)?.lowercased(), id != "unknown" else { return nil }
        switch id {
        case "prolite": return "Pro 100"
        case "pro": return "Pro 200"
        case "promax": return "Pro 500"
        case "team", "self_serve_business_prolite", "self_serve_business_usage_based": return "Business"
        case "business", "enterprise", "ent26", "enterprise_cbp_automation", "enterprise_cbp_usage_based": return "Enterprise"
        case "edu", "education": return "Edu"
        default: return planName(id)
        }
    }

    // MARK: Cursor

    /// `cursor-agent models` prints one model per line: "id - Name (current, default)".
    static func cursorModels(_ text: String) -> [AIModelInfo] {
        var seen = Set<String>()
        return stripANSI(text).components(separatedBy: .newlines).compactMap { line in
            let parts = line.components(separatedBy: " - ")
            guard parts.count >= 2 else { return nil }
            let id = parts[0].trimmingCharacters(in: .whitespaces)
            guard isModelID(id), seen.insert(id).inserted else { return nil }
            let title = parts.dropFirst().joined(separator: " - ")
                .replacingOccurrences(of: #"\s*\((?:current|default)(?:,\s*(?:current|default))*\)\s*$"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces)
            return AIModelInfo(id: id, name: title.isEmpty ? id : title)
        }
    }

    /// `cursor-agent status --format json` has `isAuthenticated` and `userInfo.email`.
    static func cursorStatus(_ data: Data) -> AIAccountIdentity? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let user = object["userInfo"] as? [String: Any]
        return AIAccountIdentity(
            signedIn: object["isAuthenticated"] as? Bool ?? false,
            email: nonEmpty(user?["email"] as? String),
            plan: nil
        )
    }

    // MARK: Gemini (Antigravity CLI)

    /// `agy models` prints "id<TAB>Name (Effort)". Ids ending in an effort are one model at several
    /// efforts; they are folded into one entry whose `id` is the id without the effort.
    static func antigravityModels(_ text: String) -> [AIModelInfo] {
        var order: [String] = []
        var names: [String: String] = [:]
        var efforts: [String: [String]] = [:]
        for line in stripANSI(text).components(separatedBy: .newlines) {
            let columns = line.components(separatedBy: "\t")
            guard columns.count >= 2 else { continue }
            let id = columns[0].trimmingCharacters(in: .whitespaces)
            guard isModelID(id) else { continue }
            var name = columns[1].trimmingCharacters(in: .whitespaces)
            var base = id
            if let suffix = effortOrder.first(where: { id.hasSuffix("-" + $0) }) {
                base = String(id.dropLast(suffix.count + 1))
                efforts[base, default: []].append(suffix)
                name = name.replacingOccurrences(of: #"\s*\([^)]*\)\s*$"#, with: "", options: .regularExpression)
            }
            if names[base] == nil {
                order.append(base)
                names[base] = name.isEmpty ? base : name
            }
        }
        return order.map { base in
            AIModelInfo(id: base, name: names[base] ?? base, efforts: sortedEfforts(efforts[base] ?? []))
        }
    }

    /// The id `agy --model` takes for a folded model at an effort.
    static func antigravityModelID(_ base: String, effort: String?, offered: [String]) -> String {
        guard !offered.isEmpty else { return base }
        if let effort, offered.contains(effort) { return base + "-" + effort }
        let middle = offered.contains("medium") ? "medium" : offered[offered.count / 2]
        return base + "-" + middle
    }

    // MARK: API lists

    /// `GET /v1/models` of the Anthropic API, newest first.
    static func anthropicModels(_ data: Data) -> [AIModelInfo] {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = object["data"] as? [[String: Any]] else { return [] }
        return rows
            .sorted { ($0["created_at"] as? String ?? "") > ($1["created_at"] as? String ?? "") }
            .compactMap { row in
                guard let id = nonEmpty(row["id"] as? String) else { return nil }
                let pictures = (row["capabilities"] as? [String: Any])?["image_input"] as? [String: Any]
                return AIModelInfo(
                    id: id, name: nonEmpty(row["display_name"] as? String) ?? id, efforts: anthropicEfforts(row["capabilities"]),
                    contextWindow: row["max_input_tokens"] as? Int, longestAnswer: row["max_tokens"] as? Int, seesPictures: pictures?["supported"] as? Bool)
            }
    }

    /// The efforts in a model's `capabilities.effort`: each level is an object that says whether it is
    /// supported.
    private static func anthropicEfforts(_ capabilities: Any?) -> [String] {
        guard let effort = (capabilities as? [String: Any])?["effort"] as? [String: Any], effort["supported"] as? Bool != false else { return [] }
        return sortedEfforts(effortOrder.filter { (effort[$0] as? [String: Any])?["supported"] as? Bool == true })
    }

    /// How much a model of an OpenAI-compatible server reads. The servers name it differently: what a
    /// model is loaded with counts before what it could be loaded with.
    private static func window(in row: [String: Any]) -> Int? {
        let meta = row["meta"] as? [String: Any]
        let values: [Any?] = [
            row["loaded_context_length"], meta?["n_ctx"], row["max_model_len"], row["context_length"], row["context_window"],
            row["max_context_length"], meta?["n_ctx_train"]
        ]
        return values.lazy.compactMap { $0 as? Int }.first { $0 > 0 }
    }

    /// `GET /v1/models` of OpenAI or a compatible server. On OpenAI's own server only
    /// models that answer chat requests are kept.
    static func openAICompatibleModels(_ data: Data, chatOnly: Bool) -> [AIModelInfo] {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = object["data"] as? [[String: Any]] else { return [] }
        let ids = rows.compactMap { nonEmpty($0["id"] as? String) }
            .filter { !chatOnly || isOpenAIChatModel($0) }
        let created = Dictionary(rows.compactMap { row -> (String, Int)? in
            guard let id = row["id"] as? String else { return nil }
            return (id, row["created"] as? Int ?? 0)
        }, uniquingKeysWith: max)
        let windows = Dictionary(rows.compactMap { row -> (String, Int)? in
            guard let id = row["id"] as? String, let window = window(in: row) else { return nil }
            return (id, window)
        }, uniquingKeysWith: max)
        return ids
            .sorted { (created[$0] ?? 0, $1) > (created[$1] ?? 0, $0) }
            .map { AIModelInfo(id: $0, name: $0, contextWindow: windows[$0], seesPictures: chatOnly ? openAISeesPictures($0) : namesSight($0)) }
    }

    private static func takesImages(_ modalities: Any?) -> Bool? {
        (modalities as? [String]).map { $0.contains("image") }
    }

    /// OpenAI's list does not say it. All but a few early models see pictures.
    static func openAISeesPictures(_ id: String) -> Bool {
        let blind = ["gpt-3.5", "gpt-4-0", "gpt-4-32k", "o1-mini", "o1-preview", "o3-mini"]
        return id != "gpt-4" && !blind.contains { id.hasPrefix($0) }
    }

    /// Whether the name of a model on some other server says that it sees pictures. Without a sign of it the model gets
    /// the text in them, which always works.
    static func namesSight(_ id: String) -> Bool {
        let words = Set(id.lowercased().split { !$0.isLetter && !$0.isNumber && $0 != "." }.map(String.init))
        if !words.isDisjoint(with: ["vl", "vision", "llava", "pixtral", "omni", "multimodal", "internvl", "minicpm", "moondream", "qvq"]) { return true }
        let families = ["gpt-4o", "gpt-4.1", "gpt-5", "gpt-6", "claude", "gemini", "gemma-3", "gemma3", "gemma-4", "gemma4", "llama-4", "llama4", "grok-4", "glm-4v", "glm-4.5v", "glm-4.6v"]
        let name = id.lowercased()
        return families.contains { name.hasPrefix($0) || name.contains("/" + $0) } || words.contains { $0.hasSuffix("vl") || $0.hasSuffix("-vl") }
    }

    static func isOpenAIChatModel(_ id: String) -> Bool {
        let lowered = id.lowercased()
        let excluded = ["embedding", "tts", "whisper", "dall-e", "audio", "realtime", "transcribe",
                        "moderation", "image", "search", "davinci", "babbage", "instruct", "computer-use", "sora"]
        guard !excluded.contains(where: lowered.contains) else { return false }
        return lowered.hasPrefix("gpt-") || lowered.hasPrefix("chatgpt-")
            || lowered.range(of: #"^o\d"#, options: .regularExpression) != nil
    }

    /// `GET /api/v1/models` of OpenRouter.
    static func openRouterModels(_ data: Data) -> [AIModelInfo] {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = object["data"] as? [[String: Any]] else { return [] }
        return rows
            .sorted { ($0["created"] as? Int ?? 0) > ($1["created"] as? Int ?? 0) }
            .compactMap { row in
                guard let id = nonEmpty(row["id"] as? String) else { return nil }
                return AIModelInfo(
                    id: id,
                    name: nonEmpty(row["name"] as? String) ?? id,
                    contextWindow: row["context_length"] as? Int,
                    longestAnswer: (row["top_provider"] as? [String: Any])?["max_completion_tokens"] as? Int,
                    seesPictures: takesImages((row["architecture"] as? [String: Any])?["input_modalities"])
                )
            }
    }

    /// `GET /api/tags` of Ollama.
    static func ollamaModels(_ data: Data) -> [AIModelInfo] {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = object["models"] as? [[String: Any]] else { return [] }
        return rows.compactMap { row in
            guard let name = nonEmpty(row["name"] as? String ?? row["model"] as? String) else { return nil }
            return AIModelInfo(id: name, name: name)
        }
    }

    /// Whether a model sees pictures, from `POST /api/show` of Ollama.
    static func ollamaSeesPictures(_ data: Data) -> Bool? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return (object["capabilities"] as? [String]).map { $0.contains("vision") }
    }

    /// How much a model reads, from `POST /api/show` of Ollama: what its model file sets, or what it was
    /// trained for.
    static func ollamaWindow(_ data: Data) -> Int? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        for line in (object["parameters"] as? String ?? "").split(separator: "\n") where line.hasPrefix("num_ctx") {
            if let value = line.split(separator: " ").last.flatMap({ Int($0) }) { return value }
        }
        let info = object["model_info"] as? [String: Any] ?? [:]
        return info.first { $0.key.hasSuffix(".context_length") }?.value as? Int
    }

    // MARK: Shared

    /// A JWT's middle part: its public claims.
    static func jwtClaims(_ token: String) -> [String: Any]? {
        let parts = token.split(separator: ".")
        guard parts.count > 1 else { return nil }
        var body = parts[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        body += String(repeating: "=", count: (4 - body.count % 4) % 4)
        guard let decoded = Data(base64Encoded: body) else { return nil }
        return try? JSONSerialization.jsonObject(with: decoded) as? [String: Any]
    }

    /// "max" → "Max", "max_20x" → "Max 20x", "pro" → "Pro".
    static func planName(_ raw: String?) -> String? {
        guard let raw = nonEmpty(raw) else { return nil }
        let words = raw.split(whereSeparator: { $0 == "_" || $0 == "-" || $0 == " " }).map { word -> String in
            let text = String(word)
            if text.allSatisfy(\.isNumber) || text.last == "x" && text.dropLast().allSatisfy(\.isNumber) {
                return text
            }
            return text.prefix(1).uppercased() + text.dropFirst()
        }
        return words.joined(separator: " ")
    }

    static func sortedEfforts(_ efforts: [String]) -> [String] {
        var unique: [String] = []
        for effort in efforts where !unique.contains(effort) {
            unique.append(effort)
        }
        return unique.sorted { (effortOrder.firstIndex(of: $0) ?? Int.max) < (effortOrder.firstIndex(of: $1) ?? Int.max) }
    }

    static func stripANSI(_ text: String) -> String {
        text.replacingOccurrences(of: #"\u{1B}\[[0-9;?]*[A-Za-z]"#, with: "", options: .regularExpression)
    }

    private static func isModelID(_ id: String) -> Bool {
        !id.isEmpty && id.range(of: #"^[A-Za-z0-9][A-Za-z0-9._:/\[\]=,-]*$"#, options: .regularExpression) != nil
    }

    private static func nonEmpty(_ text: String?) -> String? {
        guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }
}
