// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

/// Thread-safe: the regex cache is an NSCache, which is internally synchronized and evicts automatically.
/// `@unchecked Sendable` allows use across concurrency domains.
final class SmartTextService: @unchecked Sendable {
    nonisolated static let shared = SmartTextService()

    nonisolated final class CodeLanguageCacheBox: @unchecked Sendable {
        let rawValue: String?

        nonisolated init(_ value: CodeLanguage?) {
            self.rawValue = value?.rawValue
        }

        nonisolated var value: CodeLanguage? {
            rawValue.flatMap(CodeLanguage.init(rawValue:))
        }
    }

    nonisolated final class StringArrayCacheBox: @unchecked Sendable {
        let values: [String]

        nonisolated init(_ values: [String]) {
            self.values = values
        }
    }

    // MARK: - Cached Regex Patterns
    /// NSCache is thread-safe and evicts automatically, avoiding the churn of `removeAll()` at a size threshold.
    private nonisolated(unsafe) let regexCache: NSCache<NSString, NSRegularExpression> = {
        let cache = NSCache<NSString, NSRegularExpression>()
        cache.countLimit = 256
        return cache
    }()

    /// Language detection re-hits the same snippets while a list scrolls; a dedicated cache avoids repeated string scans.
    nonisolated(unsafe) let codeLanguageCache: NSCache<NSString, CodeLanguageCacheBox> = {
        let cache = NSCache<NSString, CodeLanguageCacheBox>()
        cache.countLimit = 256
        cache.totalCostLimit = 512 * 1024
        return cache
    }()

    /// Phone detection reprocesses the same text during list scrolling and SwiftUI re-evaluation.
    /// Caches the pure-function result so DataDetector plus several regexes don't rescan on the hot path.
    nonisolated(unsafe) let phoneNumberCache: NSCache<NSString, StringArrayCacheBox> = {
        let cache = NSCache<NSString, StringArrayCacheBox>()
        cache.countLimit = 256
        cache.totalCostLimit = 512 * 1024
        return cache
    }()

    /// Highlight cache: code previews re-render the same text on hover, resize and preview-window switches.
    /// Only small and medium snippets are cached so huge clipboard contents don't stay resident.
    nonisolated(unsafe) let syntaxHighlightCache: NSCache<NSString, NSAttributedString> = {
        let cache = NSCache<NSString, NSAttributedString>()
        cache.countLimit = 64
        cache.totalCostLimit = 4 * 1024 * 1024
        return cache
    }()

    /// Releases transient text-analysis caches when the panel closes or under memory pressure.
    nonisolated func clearTransientCaches() {
        syntaxHighlightCache.removeAllObjects()
        codeLanguageCache.removeAllObjects()
        phoneNumberCache.removeAllObjects()
        regexCache.removeAllObjects()
    }

    nonisolated static let linkDetector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
    nonisolated static let phoneDetector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.phoneNumber.rawValue)

    nonisolated private init() {}

    nonisolated static let codeLanguageCacheCharacterLimit = 12_000
    nonisolated static let codeLanguageScanCharacterLimit = 16_000
    nonisolated static let syntaxHighlightCacheCharacterLimit = 120_000
    nonisolated static let phoneNumberCacheCharacterLimit = 12_000
    nonisolated static let phoneCodeKeywordIndicators = [
        "func ", "def ", "class ", "import ", "return ", "select ", "insert ", "let ", "var ", "const "
    ]
    nonisolated static let phoneCodeSymbolIndicators = ["{", "}", "();", "=>", "==", "=", "->", ";"]
    nonisolated static let phoneRegexes: [NSRegularExpression] = [
        #"(?<!\d)(?:\+?86[-.\s]?)?1[3-9]\d{9}(?!\d)"#, // China mobile (optionally +86)
        #"(?<!\d)(?:\+?86[-.\s]?)?0\d{2,3}[-.\s]?\d{7,8}(?:[-.\s]?\d{1,4})?(?!\d)"#, // China landline (optional ext)
        #"(?<!\d)(?:\+?1[-.\s]?)?\(?\d{3}\)?[-.\s]?\d{3}[-.\s]?\d{4}(?!\d)"#, // US/Canada
        #"(?<!\d)\+\d{1,3}[-.\s]?(?:\(?\d{1,4}\)?[-.\s]?){2,5}\d{2,4}(?!\d)"# // Generic international
    ].compactMap { try? NSRegularExpression(pattern: $0) }

    nonisolated func regex(for pattern: String, options: NSRegularExpression.Options = []) -> NSRegularExpression? {
        let key = "\(pattern)|\(options.rawValue)" as NSString

        if let cached = regexCache.object(forKey: key) { return cached }

        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else {
            return nil
        }

        regexCache.setObject(regex, forKey: key)
        return regex
    }
    
    // MARK: - Detection Result
    
    struct DetectionResult: Sendable {
        let emails: [String]
        let urls: [URL]
        let phones: [String]
        let codeLanguage: CodeLanguage?
        let ipAddresses: [String]
        let hashtags: [String]
        let mentions: [String]
        let jwt: JWTInfo?
    }

    struct JWTInfo: Sendable {
        let header: String
        let payload: String
    }
    
    enum CodeLanguage: String, CaseIterable, Sendable {
        case swift = "Swift"
        case python = "Python"
        case javascript = "JavaScript"
        case typescript = "TypeScript"
        case java = "Java"
        case csharp = "C#"
        case cpp = "C++"
        case go = "Go"
        case rust = "Rust"
        case ruby = "Ruby"
        case php = "PHP"
        case html = "HTML"
        case css = "CSS"
        case sql = "SQL"
        case shell = "Shell"
        case json = "JSON"
        case xml = "XML"
        case yaml = "YAML"
        case markdown = "Markdown"
        case unknown = "Code"
        
        var icon: String {
            switch self {
            case .swift: return "swift"
            case .python: return "chevron.left.forwardslash.chevron.right"
            case .javascript, .typescript: return "curlybraces"
            case .java: return "cup.and.saucer"
            case .html, .xml: return "chevron.left.slash.chevron.right"
            case .css: return "paintbrush"
            case .sql: return "cylinder"
            case .shell: return "terminal"
            case .json, .yaml: return "doc.text"
            case .markdown: return "doc.richtext"
            default: return "chevron.left.forwardslash.chevron.right"
            }
        }

        nonisolated var fileExtension: String { fileExtensions[0] }

        /// The usual one first.
        nonisolated var fileExtensions: [String] {
            switch self {
            case .swift: return ["swift"]
            case .python: return ["py", "pyi", "pyw"]
            case .javascript: return ["js", "mjs", "cjs", "jsx"]
            case .typescript: return ["ts", "mts", "cts", "tsx"]
            case .java: return ["java"]
            case .csharp: return ["cs"]
            case .cpp: return ["cpp", "cc", "cxx", "c", "h", "hh", "hpp", "hxx"]
            case .go: return ["go"]
            case .rust: return ["rs"]
            case .ruby: return ["rb"]
            case .php: return ["php"]
            case .html: return ["html", "htm"]
            case .css: return ["css"]
            case .sql: return ["sql"]
            case .shell: return ["sh", "bash", "zsh", "fish"]
            case .json: return ["json"]
            case .xml: return ["xml", "plist"]
            case .yaml: return ["yaml", "yml"]
            case .markdown: return ["md", "markdown", "mdown", "mkd"]
            case .unknown: return ["txt"]
            }
        }
    }
    
    // MARK: - Detection

    nonisolated func analyze(_ text: String) -> DetectionResult {
        let codeLanguage = detectCodeLanguage(in: text)
        return DetectionResult(
            emails: detectEmails(in: text),
            urls: detectURLs(in: text),
            phones: detectPhoneNumbers(in: text),
            codeLanguage: codeLanguage,
            ipAddresses: detectIPAddresses(in: text),
            hashtags: detectHashtags(in: text),
            mentions: detectMentions(in: text),
            jwt: detectJWT(in: text)
        )
    }

    nonisolated func analyzeForSmartContent(_ text: String) -> (analysis: DetectionResult, isMarkdown: Bool) {
        let codeLanguage = detectCodeLanguage(in: text)
        let analysis = DetectionResult(
            emails: detectEmails(in: text),
            urls: detectURLs(in: text),
            phones: detectPhoneNumbers(in: text),
            codeLanguage: codeLanguage,
            ipAddresses: detectIPAddresses(in: text),
            hashtags: detectHashtags(in: text),
            mentions: detectMentions(in: text),
            jwt: detectJWT(in: text)
        )
        return (analysis, isMarkdown(text, knownCodeLanguage: codeLanguage))
    }

}
