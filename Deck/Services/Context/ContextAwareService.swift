// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Context-aware clipboard prioritization (Beta)
// Config file: Resources/AppTypePreferences.json

import AppKit
import Foundation

private struct AppTypeConfig: Codable {
    let apps: [String: [String]]
    let prefixPatterns: [String: [String]]?
}

/// Maps frontmost app to preferred clipboard types
final class ContextAwareService {
    static let shared = ContextAwareService()

    struct RankingSnapshot {
        fileprivate let normalizedBundleIdentifier: String?
        fileprivate let normalizedAppName: String?
        fileprivate let lowercasedWindowTitle: String?
        let keywords: [String]
        let preferredTypes: [String]
        fileprivate let preferredTypeSet: Set<String>
        fileprivate let typePriorityByType: [String: Int]
        fileprivate let ideKind: IDEKind?
        fileprivate let isCodeFocused: Bool
        fileprivate let isDesignFocused: Bool
        fileprivate let isBrowserFocused: Bool
        fileprivate let isTerminalFocused: Bool

        fileprivate func typePriority(for normalizedType: String) -> Int {
            typePriorityByType[normalizedType] ?? 0
        }
    }

    private typealias RankingContext = RankingSnapshot

    private struct RankedClipboardCandidate {
        let item: ClipboardItem
        let score: Double
        let typePriority: Int
        let originalIndex: Int
    }

    static let rankingCandidateLimit = 60
    private static let maxWindowTitleCharacters = 512
    private static let maxKeywordCandidateSourceCharacters = 1_024
    private static let browserBundleTokens = [
        "safari", "chrome", "firefox", "edge", "brave", "arc", "opera", "vivaldi"
    ]
    private static let terminalBundleTokens = [
        "terminal", "iterm", "kitty", "wezterm", "alacritty", "warp", "ghostty", "hyper"
    ]
    private static let designBundleTokens = [
        "figma", "sketch", "photoshop", "illustrator", "affinity", "framer", "pixelmator", "linearity"
    ]
    private static let codeLikeFileExtensions: Set<String> = [
        "swift", "m", "mm", "h", "hpp", "c", "cc", "cpp",
        "js", "jsx", "ts", "tsx", "json",
        "py", "rb", "go", "rs", "java", "kt",
        "sh", "bash", "zsh", "fish",
        "html", "css", "scss", "xml",
        "yml", "yaml", "toml", "ini", "cfg",
        "sql", "graphql", "md"
    ]
    private static let contextKeywordStopWords: Set<String> = [
        "deck", "xcode", "safari", "chrome", "firefox", "figma", "finder",
        "terminal", "iterm", "kitty", "wezterm", "warp", "ghostty",
        "cursor", "vscode", "code", "window", "untitled", "project",
        "workspace", "tab", "page", "browser", "document", "file"
    ]
    private static let windowTitleSkippedBundleIDs: Set<String> = [
        "com.apple.dock",
        "com.apple.controlcenter",
        "com.apple.notificationcenterui",
        "com.apple.loginwindow"
    ]

    private var appTypePreferences: [String: [String]] = [:]
    /// Prefix patterns (e.g. com.jetbrains -> ["code", "text"]).
    private var prefixPatterns: [String: [String]] = [:]
    /// Presorted prefixPatterns.keys (avoids sorting on every lookup).
    private var sortedPrefixKeys: [String] = []
    /// User overrides (added at runtime, highest priority).
    private var userOverrides: [String: [String]] = [:]
    /// Last activated non-Deck app (context fallback while Deck is frontmost).
    private var lastNonDeckBundleId: String?
    private var primedRankingSnapshot: RankingSnapshot?
    private var activeWindowTitleCache: (pid: pid_t, timestamp: CFAbsoluteTime, title: String?)?
    private var workspaceObserver: NSObjectProtocol?

    private init() {
        loadConfiguration()
        loadUserOverrides()
        updateLastNonDeckApp(NSWorkspace.shared.frontmostApplication)
        observeFrontmostAppChanges()
    }

    private func loadUserOverrides() {
        userOverrides = DeckUserDefaults.userAppTypePreferences
        log.info("Loaded \(userOverrides.count) user-defined app type preferences")
    }

    private func loadConfiguration() {
        let bundleURL = Bundle.main.url(forResource: "AppTypePreferences", withExtension: "json")
        let url = bundleURL ?? Self.devConfigURL()
        guard let url,
              let data = try? Data(contentsOf: url) else {
            #if DEBUG
            NSLog("ContextAware: AppTypePreferences.json not found in bundle or dev path")
            #endif
            log.info("Failed to load AppTypePreferences.json, using defaults")
            loadDefaultConfiguration()
            return
        }

        do {
            let source = bundleURL != nil ? "bundle" : "dev"
            log.info("Loading AppTypePreferences.json from \(source): \(url.path)")
            #if DEBUG
            NSLog("ContextAware: loading AppTypePreferences.json from \(source): \(url.path)")
            #endif
            let config = try JSONDecoder().decode(AppTypeConfig.self, from: data)
            appTypePreferences = config.apps
            prefixPatterns = config.prefixPatterns ?? [:]
            sortedPrefixKeys = prefixPatterns.keys.sorted(by: { $0.count > $1.count })
            log.info("Loaded \(appTypePreferences.count) app type preferences from JSON")
            #if DEBUG
            NSLog("ContextAware: loaded \(appTypePreferences.count) app prefs, prefixPatterns=\(prefixPatterns.count)")
            #endif
        } catch {
            log.error("Failed to decode AppTypePreferences.json: \(error)")
            #if DEBUG
            NSLog("ContextAware: failed to decode AppTypePreferences.json: \(error)")
            #endif
            loadDefaultConfiguration()
        }
    }

    private static func devConfigURL() -> URL? {
        let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let candidates = [
            cwd.appendingPathComponent("Deck/Deck/Resources/AppTypePreferences.json"),
            cwd.appendingPathComponent("Deck/Resources/AppTypePreferences.json"),
            cwd.appendingPathComponent("Resources/AppTypePreferences.json")
        ]
        for url in candidates {
            if FileManager.default.fileExists(atPath: url.path) {
                return url
            }
        }
        return nil
    }

    private func loadDefaultConfiguration() {
        appTypePreferences = [
            "com.apple.dt.Xcode": ["code", "text"],
            "com.apple.dt.Instruments": ["code", "text", "file"],
            "com.apple.AccessibilityInspector": ["code", "text"],
            "com.apple.FileMerge": ["code", "text", "file"],
            "com.apple.PlaygroundsMac": ["code", "text", "file"],
            "com.apple.CreateML": ["code", "text", "image"],
            "com.krill.CodeRunner": ["code", "text"],
            "com.microsoft.VSCode": ["code", "text"],
            "com.todesktop.230313mzl4w4u92": ["code", "text"],
            "co.anysphere.cursor.nightly": ["code", "text"],
            "com.github.githubapp": ["code", "text", "file"],
            "com.googlecode.iterm2": ["code", "text"],
            "com.mitchellh.ghostty": ["code", "text"],
            "dev.warp.Warp-Stable": ["code", "text"],
            "com.apple.Terminal": ["code", "text"],
            "com.raycast.macos": ["text", "url"],
            "com.jetbrains.fleet": ["code", "text"],
            "com.jetbrains.air": ["code", "text"],
            "com.openai.codex": ["code", "text", "file"],
            "com.openai.chat": ["text", "code", "image", "url", "file"],
            "com.anthropic.claudefordesktop": ["text", "code", "image", "url", "file"],
            "com.figma.Desktop": ["color", "image"],
            "com.apple.Safari": ["url", "text"],
            "com.google.Chrome.dev": ["url", "text"],
            "company.thebrowser.dia": ["url", "text"],
            "app.zen-browser.zen": ["url", "text"],
            "com.kagi.kagimacOS": ["url", "text"],
            "com.kagi.kagimacOS.RC": ["url", "text"],
            "com.microsoft.teams2": ["text", "image", "file"],
            "com.microsoft.Word": ["text", "file", "image"],
            "com.microsoft.Outlook": ["text", "url", "file"],
            "com.microsoft.onenote.mac": ["text", "image", "file"],
            "com.microsoft.to-do-mac": ["text"],
            "com.microsoft.copilot-mac": ["text", "code", "image", "url", "file"],
            "com.apple.Preview": ["image", "file", "text"],
            "com.apple.colorsync": ["image", "file"],
            "com.apple.freeform": ["color", "image", "text"],
            "com.apple.QuickTimePlayerX": ["file", "url"],
            "com.apple.SFSymbols": ["color", "image"],
            "com.apple.Image_Capture": ["image", "file"],
            "com.apple.iMovieApp": ["image", "file"],
            "com.apple.PhotoBooth": ["image", "file"],
            "com.google.android.studio": ["code", "text"],
            "com.electron.ollama": ["code", "text", "image"],
            "dev.kdrag0n.MacVirt": ["code", "text", "file"],
            "com.exafunction.windsurfNext": ["code", "text"],
            "com.apple.DigitalColorMeter": ["color", "image"],
            "com.apple.FontBook": ["text", "image"],
            "com.apple.keychainaccess": ["text"],
            "com.apple.ActivityMonitor": ["text"],
            "com.apple.Console": ["text", "file"],
            "com.apple.DiskUtility": ["file"],
            "com.apple.audio.AudioMIDISetup": ["file", "text"],
            "com.apple.grapher": ["image", "text"],
            "com.apple.SystemProfiler": ["text", "file"],
            "com.apple.BluetoothFileExchange": ["file", "text"],
            "com.apple.VoiceOverUtility": ["text"],
            "com.apple.RemoteDesktop": ["file", "text"],
            "com.apple.ScreenSharing": ["url", "text"],
            "com.apple.DVDPlayer": ["file", "url"],
            "com.apple.MigrateAssistant": ["file", "text"],
            "com.apple.appleseed.FeedbackAssistant": ["text", "image"],
            "com.apple.airport.airportutility": ["url", "text"],
            "com.apple.configurator.ui": ["file", "text"],
            "com.apple.clock": ["text", "url"],
            "com.apple.TestFlight": ["file", "text"],
            "com.apple.TransporterApp": ["file", "text"],
            "com.apple.iphonesimulator": ["code", "text", "image"],
            "com.apple.TextEdit": ["text", "code"],
            "com.apple.iCal": ["text", "url"],
            "com.apple.reminders": ["text"],
            "com.apple.AddressBook": ["text"],
            "com.apple.Maps": ["url", "text"],
            "com.apple.Photos": ["image", "file"],
            "com.apple.iBooksX": ["text", "file"],
            "com.apple.FaceTime": ["text", "url"],
            "com.apple.shortcuts": ["code", "text", "file"],
            "com.apple.ScriptEditor2": ["code", "text"],
            "com.apple.Automator": ["code", "text"],
            "com.apple.Stickies": ["text", "image"],
            "com.apple.systempreferences": ["text"],
            "com.apple.AppStore": ["url", "file"],
            "com.apple.calculator": ["text"],
            "com.apple.Home": ["text"],
            "com.apple.VoiceMemos": ["file", "text"],
            "com.apple.Dictionary": ["text"],
            "com.apple.findmy": ["url", "text"],
            "com.apple.GenerativePlaygroundApp": ["image", "text"],
            "com.apple.journal": ["text", "image"],
            "com.apple.news": ["url", "text"],
            "com.apple.Passwords": ["text"],
            "com.apple.mobilephone": ["text", "url"],
            "com.apple.podcasts": ["url", "text"],
            "com.apple.stocks": ["url", "text"],
            "com.apple.helpviewer": ["text", "url"],
            "com.apple.TV": ["url", "file"],
            "com.apple.weather": ["text", "url"],
            "com.apple.games": ["image", "file"],
            "com.apple.Chess": ["image", "file"],
            "org.whispersystems.signal-desktop": ["text", "image"],
            "net.whatsapp.WhatsApp": ["text", "image", "url"],
            "com.skype.skype": ["text", "image", "url"],
            "com.automattic.beeper.desktop": ["text", "image", "url"],
            "com.evernote.Evernote": ["text", "image", "file"],
            "com.torusknot.SourceTreeNotMAS": ["code", "text"],
            "com.gitup.GitUp": ["code", "text"],
            "org.p0deje.Maccy": ["text", "image"],
            "codes.rambo.AirBuddy": ["text", "image"],
            "com.daisydiskapp.DaisyDisk": ["file", "image"],
            "com.hegenberg.BetterTouchTool": ["text"],
            "cx.c3.theunarchiver": ["file"],
            "org.torproject.torbrowser": ["url", "text"],
            "net.freemacsoft.AppCleaner": ["file"],
            "io.balena.etcher": ["file", "image"],
            "com.setapp.DesktopClient": ["text", "url"],
            "dev.fka.textream": ["text", "code"],
            "com.apple.finder": ["file", "image"],
        ]
        prefixPatterns = [
            "com.jetbrains": ["code", "text"]
        ]
        sortedPrefixKeys = prefixPatterns.keys.sorted(by: { $0.count > $1.count })
    }

    func reloadConfiguration() {
        loadConfiguration()
        loadUserOverrides()
    }

    /// Primes the context early so lastNonDeck is initialized while Deck is frontmost.
    func primeContext(with application: NSRunningApplication?) {
        updateLastNonDeckApp(application)
        primedRankingSnapshot = makeRankingSnapshot(for: application)
    }

    /// Returns the context snapshot captured before Deck steals focus.
    /// Reusing this during one panel presentation avoids AX title drift and late reorder jumps.
    func primedSnapshot(for application: NSRunningApplication?) -> RankingSnapshot? {
        guard let snapshot = primedRankingSnapshot else { return nil }
        guard let bundleId = application?.bundleIdentifier else { return snapshot }
        return snapshot.normalizedBundleIdentifier == normalizedBundleIdentifier(bundleId)
            ? snapshot
            : nil
    }

    /// Built-in app preferences (shown in settings).
    func getBuiltInPreferences() -> [String: [String]] {
        appTypePreferences
    }

    func getPrefixPatterns() -> [String: [String]] {
        prefixPatterns
    }

    func getUserOverrides() -> [String: [String]] {
        userOverrides
    }

    func setUserOverride(bundleId: String, types: [String]) {
        userOverrides[bundleId] = types
        DeckUserDefaults.userAppTypePreferences = userOverrides
    }

    func removeUserOverride(bundleId: String) {
        userOverrides.removeValue(forKey: bundleId)
        DeckUserDefaults.userAppTypePreferences = userOverrides
    }

    func getPreferredTypes() -> [String]? {
        getPreferredTypes(for: NSWorkspace.shared.frontmostApplication)
    }

    /// Get preferred types for a specific app (used before Deck is activated)
    func getPreferredTypes(for application: NSRunningApplication?) -> [String]? {
        getPreferredTypes(forBundleIdentifier: application?.bundleIdentifier)
    }

    func getPreferredTypes(forBundleIdentifier bundleIdentifier: String?) -> [String]? {
        guard DeckUserDefaults.contextAwareEnabled else { return nil }
        var bundleId = bundleIdentifier
        if bundleId == nil || bundleId == Bundle.main.bundleIdentifier {
            bundleId = lastNonDeckBundleId
        }
        guard let bundleId else { return nil }
        return preferredTypes(for: bundleId)
    }

    private func preferredTypes(for bundleId: String) -> [String]? {
        // 1. User overrides take priority
        if let types = userOverrides[bundleId] {
            return types
        }

        // 2. Exact match
        if let types = appTypePreferences[bundleId] {
            return types
        }

        // 3. Prefix match (for families like JetBrains)
        for prefix in sortedPrefixKeys {
            if bundleId.hasPrefix(prefix), let types = prefixPatterns[prefix] {
                return types
            }
        }

        return nil
    }

    private func updateLastNonDeckApp(_ app: NSRunningApplication?) {
        guard let app, let bundleId = app.bundleIdentifier else { return }
        guard bundleId != Bundle.main.bundleIdentifier else { return }
        if lastNonDeckBundleId != bundleId {
            primedRankingSnapshot = nil
        }
        lastNonDeckBundleId = bundleId
    }

    private func observeFrontmostAppChanges() {
        guard workspaceObserver == nil else { return }
        workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else {
                return
            }
            Task { @MainActor in
                self?.updateLastNonDeckApp(app)
            }
        }
    }

    func makeRankingSnapshot(
        for application: NSRunningApplication? = nil,
        preferredTypes overrideTypes: [String]? = nil
    ) -> RankingSnapshot? {
        guard DeckUserDefaults.contextAwareEnabled else { return nil }
        let contextApplication = application ?? resolvedCurrentContextApplication()
        let preferredTypes = overrideTypes ?? getPreferredTypes(for: contextApplication)
        guard let preferredTypes else { return nil }
        return makeRankingContext(application: contextApplication, preferredTypes: preferredTypes)
    }

    /// Reorder recent items based on context-aware weighted ranking.
    func reorderItems(_ items: [ClipboardItem], preferredTypes overrideTypes: [String]? = nil) -> [ClipboardItem] {
        guard let snapshot = makeRankingSnapshot(preferredTypes: overrideTypes) else { return items }
        return reorderItems(items, snapshot: snapshot)
    }

    /// Reorder with a previously captured context snapshot. This is the hot path used by the panel.
    func reorderItems(_ items: [ClipboardItem], snapshot: RankingSnapshot) -> [ClipboardItem] {
        guard DeckUserDefaults.contextAwareEnabled else { return items }
        guard items.count > 1 else { return items }

        let reorderCount = min(Self.rankingCandidateLimit, items.count)
        var ranked: [RankedClipboardCandidate] = []
        ranked.reserveCapacity(reorderCount)

        for index in 0..<reorderCount {
            let item = items[index]
            let normalizedType = normalizedTypeKey(for: item.itemType)
            let priority = snapshot.typePriority(for: normalizedType)
            ranked.append(
                RankedClipboardCandidate(
                    item: item,
                    score: rankingScore(
                        for: item,
                        typePriority: priority,
                        originalIndex: index,
                        candidateCount: reorderCount,
                        context: snapshot
                    ),
                    typePriority: priority,
                    originalIndex: index
                )
            )
        }

        ranked.sort { lhs, rhs in
            if lhs.score != rhs.score {
                return lhs.score > rhs.score
            }
            if lhs.typePriority != rhs.typePriority {
                return lhs.typePriority > rhs.typePriority
            }
            if lhs.item.timestamp != rhs.item.timestamp {
                return lhs.item.timestamp > rhs.item.timestamp
            }
            return lhs.originalIndex < rhs.originalIndex
        }

        var result: [ClipboardItem] = []
        result.reserveCapacity(items.count)
        for candidate in ranked {
            result.append(candidate.item)
        }
        result.append(contentsOf: items.dropFirst(reorderCount))
        return result
    }

    private func resolvedCurrentContextApplication() -> NSRunningApplication? {
        if let frontmost = NSWorkspace.shared.frontmostApplication,
           frontmost.bundleIdentifier != Bundle.main.bundleIdentifier {
            return frontmost
        }

        guard let bundleId = lastNonDeckBundleId else { return nil }
        let candidates = NSRunningApplication.runningApplications(withBundleIdentifier: bundleId)
        if let active = candidates.first(where: { $0.isActive }) {
            return active
        }
        return candidates.first
    }

    private func makeRankingContext(application: NSRunningApplication?, preferredTypes: [String]) -> RankingContext {
        let bundleIdentifier = application?.bundleIdentifier ?? lastNonDeckBundleId
        let bundleLower = bundleIdentifier?.lowercased() ?? ""
        let windowTitle = activeWindowTitle(for: application)
        let keywords = extractContextKeywords(
            from: windowTitle,
            appName: application?.localizedName,
            bundleIdentifier: bundleIdentifier
        )
        let preferredTypeSet = Set(preferredTypes)
        let typePriorityByType = Self.makeTypePriorityByType(preferredTypes)
        let ideKind = bundleIdentifier.flatMap { IDEKind(bundleId: $0) }
        let isTerminalFocused = Self.terminalBundleTokens.contains(where: { bundleLower.contains($0) })
        let isBrowserFocused = Self.browserBundleTokens.contains(where: { bundleLower.contains($0) }) || preferredTypeSet.contains("url")
        let isDesignFocused = Self.designBundleTokens.contains(where: { bundleLower.contains($0) }) || preferredTypeSet.contains("color")
        let isCodeFocused = ideKind != nil || isTerminalFocused || preferredTypeSet.contains("code")

        return RankingContext(
            normalizedBundleIdentifier: normalizedBundleIdentifier(bundleIdentifier),
            normalizedAppName: normalizedAppName(application?.localizedName),
            lowercasedWindowTitle: windowTitle?.lowercased(),
            keywords: keywords,
            preferredTypes: preferredTypes,
            preferredTypeSet: preferredTypeSet,
            typePriorityByType: typePriorityByType,
            ideKind: ideKind,
            isCodeFocused: isCodeFocused,
            isDesignFocused: isDesignFocused,
            isBrowserFocused: isBrowserFocused,
            isTerminalFocused: isTerminalFocused
        )
    }

    private func rankingScore(
        for item: ClipboardItem,
        typePriority: Int,
        originalIndex: Int,
        candidateCount: Int,
        context: RankingContext
    ) -> Double {
        let typePriorityScore = Double(typePriority)
        var score = typePriorityScore * 4.0
        score += recencyScore(originalIndex: originalIndex, candidateCount: candidateCount)

        if context.preferredTypeSet.contains("url"), item.url != nil {
            score += 0.8
        }
        if context.preferredTypeSet.contains("color"), item.itemType == .color {
            score += 0.9
        }
        if context.preferredTypeSet.contains("image"), item.itemType == .image {
            score += 0.8
        }
        if context.preferredTypeSet.contains("file"), item.itemType == .file {
            score += 0.45
        }
        if context.preferredTypeSet.contains("text"),
           item.itemType == .text || item.itemType == .richText {
            score += 0.3
        }

        if context.isCodeFocused {
            if item.itemType == .code {
                score += 1.6
            }
            if isCodeFileItem(item) {
                score += 0.9
            }
            if let language = item.contextAwareCodeLanguage {
                score += codeLanguageBonus(language, context: context)
            }
            if item.sourceAnchor != nil {
                score += 1.0
            }
            if item.sourceAnchor?.ide == context.ideKind, context.ideKind != nil {
                score += 1.2
            }
        }

        if context.isDesignFocused {
            if item.itemType == .color {
                score += 1.0
            }
            if item.itemType == .image {
                score += 0.85
            }
        }

        if context.isBrowserFocused {
            if item.itemType == .url || item.url != nil {
                score += 1.0
            }
            if let language = item.contextAwareCodeLanguage,
               [.json, .html, .css, .javascript, .typescript].contains(language) {
                score += 0.35
            }
        }

        if context.isTerminalFocused {
            if item.itemType == .code {
                score += 0.8
            }
            if item.contextAwareCodeLanguage == .shell {
                score += 1.0
            }
        }

        if matchesContextSourceBundle(item, context: context) {
            score += 1.35
        } else if matchesContextSourceAppName(item, context: context) {
            score += 0.9
        }

        score += lexicalContextBonus(for: item, context: context)

        if item.tagId == DeckTag.importantTagId {
            score += 0.35
        }
        if item.isTemporary {
            score -= 0.35
        }

        return score
    }

    private func recencyScore(originalIndex: Int, candidateCount: Int) -> Double {
        guard candidateCount > 1 else { return 0 }
        let denominator = Double(max(candidateCount - 1, 1))
        let normalized = Double(candidateCount - 1 - originalIndex) / denominator
        return normalized * 1.6
    }

    private func codeLanguageBonus(
        _ language: SmartTextService.CodeLanguage,
        context: RankingContext
    ) -> Double {
        switch language {
        case .swift where context.ideKind == .xcode:
            return 1.0
        case .shell where context.isTerminalFocused:
            return 1.0
        case .json, .yaml:
            return context.isBrowserFocused ? 0.55 : 0.35
        case .javascript, .typescript:
            return (context.isBrowserFocused || context.isCodeFocused) ? 0.45 : 0.25
        case .markdown:
            return context.preferredTypeSet.contains("text") ? 0.2 : 0
        default:
        return context.isCodeFocused ? 0.35 : 0.15
        }
    }

    private func lexicalContextBonus(for item: ClipboardItem, context: RankingContext) -> Double {
        guard !context.keywords.isEmpty else { return 0 }

        let primaryFileName = itemPrimaryFileName(item)
        let sourceFileName = item.sourceAnchor.map { URL(fileURLWithPath: $0.filePath).lastPathComponent.lowercased() }
        let sourcePath = item.sourceAnchor?.filePath.lowercased()
        let displayTitle = item.displayTitle?.lowercased()
        let appName = sourceAppName(for: item)?.lowercased()
        let searchPrefix = String(item.searchText.prefix(400)).lowercased()
        let urlHost = item.url?.host?.lowercased()
        let urlText = item.url?.absoluteString.lowercased()

        var score = 0.0
        var matchedKeywords = 0

        for keyword in context.keywords {
            var keywordMatched = false

            if let sourceFileName, sourceFileName.contains(keyword) {
                score += context.isCodeFocused ? 1.0 : 0.7
                keywordMatched = true
            } else if let primaryFileName, primaryFileName.contains(keyword) {
                score += context.isCodeFocused ? 0.85 : 0.65
                keywordMatched = true
            } else if let sourcePath, sourcePath.contains(keyword) {
                score += 0.55
                keywordMatched = true
            } else if let displayTitle, displayTitle.contains(keyword) {
                score += 0.55
                keywordMatched = true
            } else if let urlHost, urlHost.contains(keyword) {
                score += 0.75
                keywordMatched = true
            } else if let urlText, urlText.contains(keyword) {
                score += 0.5
                keywordMatched = true
            } else if searchPrefix.contains(keyword) {
                score += 0.35
                keywordMatched = true
            } else if let appName, appName.contains(keyword) {
                score += 0.25
                keywordMatched = true
            }

            if keywordMatched {
                matchedKeywords += 1
                if matchedKeywords >= 4 {
                    break
                }
            }
        }

        if let windowTitle = context.lowercasedWindowTitle {
            if let sourceFileName, windowTitle.contains(sourceFileName) {
                score += 0.8
            } else if let primaryFileName, windowTitle.contains(primaryFileName) {
                score += 0.65
            } else if let displayTitle, displayTitle.count >= 4, windowTitle.contains(displayTitle) {
                score += 0.45
            }
        }

        return min(score, 2.8)
    }

    private func matchesContextSourceBundle(_ item: ClipboardItem, context: RankingContext) -> Bool {
        guard let contextBundle = context.normalizedBundleIdentifier,
              let sourceBundle = normalizedBundleIdentifier(item.sourceAnchor?.sourceBundleId) else {
            return false
        }
        return contextBundle == sourceBundle
    }

    private func matchesContextSourceAppName(_ item: ClipboardItem, context: RankingContext) -> Bool {
        guard let contextName = context.normalizedAppName,
              let itemName = normalizedAppName(sourceAppName(for: item)) else {
            return false
        }
        return contextName == itemName
    }

    private func sourceAppName(for item: ClipboardItem) -> String? {
        let directName = item.appName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !directName.isEmpty {
            return directName
        }
        let path = item.appPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty else { return nil }
        return URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
    }

    private func normalizedAppName(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else {
            return nil
        }
        let filtered = value.lowercased().unicodeScalars.filter {
            CharacterSet.alphanumerics.contains($0)
        }
        let normalized = String(String.UnicodeScalarView(filtered))
        return normalized.isEmpty ? nil : normalized
    }

    private func normalizedBundleIdentifier(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else {
            return nil
        }
        return IDEKind.normalizeBundleId(value).lowercased()
    }

    private func isCodeFileItem(_ item: ClipboardItem) -> Bool {
        guard item.itemType == .file,
              let path = item.normalizedFilePaths.first else {
            return false
        }
        let ext = URL(fileURLWithPath: path).pathExtension.lowercased()
        guard !ext.isEmpty else { return false }
        return Self.codeLikeFileExtensions.contains(ext)
    }

    private func itemPrimaryFileName(_ item: ClipboardItem) -> String? {
        if let sourcePath = item.sourceAnchor?.filePath, !sourcePath.isEmpty {
            return URL(fileURLWithPath: sourcePath).lastPathComponent.lowercased()
        }
        guard let path = item.normalizedFilePaths.first, !path.isEmpty else { return nil }
        return URL(fileURLWithPath: path).lastPathComponent.lowercased()
    }

    private func activeWindowTitle(for application: NSRunningApplication?) -> String? {
        guard AXIsProcessTrusted(),
              let application else {
            return nil
        }
        guard application.activationPolicy != .prohibited else { return nil }
        guard let bundleId = application.bundleIdentifier,
              !bundleId.isEmpty,
              !Self.windowTitleSkippedBundleIDs.contains(bundleId) else {
            return nil
        }

        let now = CFAbsoluteTimeGetCurrent()
        if let cached = activeWindowTitleCache,
           cached.pid == application.processIdentifier,
           (now - cached.timestamp) < 0.35 {
            return cached.title
        }

        let axApp = AXUIElementCreateApplication(application.processIdentifier)
        var focusedWindow: CFTypeRef?
        guard AXUIElementCopyAttributeValue(axApp, kAXFocusedWindowAttribute as CFString, &focusedWindow) == .success,
              let focusedWindowElement = axUIElement(from: focusedWindow) else {
            activeWindowTitleCache = (application.processIdentifier, now, nil)
            return nil
        }

        var titleValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(focusedWindowElement, kAXTitleAttribute as CFString, &titleValue) == .success else {
            activeWindowTitleCache = (application.processIdentifier, now, nil)
            return nil
        }

        let trimmedTitle = (titleValue as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let title = trimmedTitle.map { String($0.prefix(Self.maxWindowTitleCharacters)) }
        activeWindowTitleCache = (application.processIdentifier, now, title)
        return title
    }

    private func axUIElement(from value: CFTypeRef?) -> AXUIElement? {
        guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return unsafeDowncast(value, to: AXUIElement.self)
    }

    private func extractContextKeywords(
        from windowTitle: String?,
        appName: String?,
        bundleIdentifier: String?
    ) -> [String] {
        guard let windowTitle,
              !windowTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return []
        }

        let excludedTokens = Set(
            (keywordCandidates(from: appName) + keywordCandidates(from: bundleIdentifier))
                .map { $0.lowercased() }
        )

        var result: [String] = []
        var seen = Set<String>()
        for token in keywordCandidates(from: windowTitle) {
            let lowered = token.lowercased()
            guard !excludedTokens.contains(lowered) else { continue }
            guard !Self.contextKeywordStopWords.contains(lowered) else { continue }
            if seen.insert(lowered).inserted {
                result.append(lowered)
            }
            if result.count >= 8 {
                break
            }
        }
        return result
    }

    private func keywordCandidates(from text: String?) -> [String] {
        guard let text else {
            return []
        }
        let boundedText = String(text.prefix(Self.maxKeywordCandidateSourceCharacters))
        guard !boundedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return []
        }

        let separators = CharacterSet.whitespacesAndNewlines
            .union(.punctuationCharacters)
            .union(.symbols)

        return boundedText
            .components(separatedBy: separators)
            .compactMap { raw in
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { return nil }
                let lowered = trimmed.lowercased()
                if lowered.unicodeScalars.allSatisfy(CharacterSet.decimalDigits.contains) {
                    return nil
                }
                if lowered.count >= 3 {
                    return lowered
                }
                if Self.codeLikeFileExtensions.contains(lowered) {
                    return lowered
                }
                if containsCJK(lowered), lowered.count >= 2 {
                    return lowered
                }
                return nil
            }
    }

    private func containsCJK(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            switch scalar.value {
            case 0x4E00...0x9FFF, 0x3400...0x4DBF, 0xF900...0xFAFF:
                return true
            default:
                return false
            }
        }
    }

    private static func makeTypePriorityByType(_ preferredTypes: [String]) -> [String: Int] {
        var result: [String: Int] = [:]
        result.reserveCapacity(preferredTypes.count + 1)
        for (index, type) in preferredTypes.enumerated() {
            let normalizedType = type == ClipItemType.richText.rawValue ? ClipItemType.text.rawValue : type
            let priority = preferredTypes.count - index  // First in list = highest priority
            result[normalizedType] = max(result[normalizedType] ?? 0, priority)
        }
        return result
    }

    private func normalizedTypeKey(for itemType: ClipItemType) -> String {
        itemType == .richText ? ClipItemType.text.rawValue : itemType.rawValue
    }

    func getCurrentContextName() -> String? {
        guard DeckUserDefaults.contextAwareEnabled else { return nil }

        guard let contextApp = resolvedCurrentContextApplication() else {
            return nil
        }

        if let types = getPreferredTypes(for: contextApp) {
            let typeNames = types.prefix(2).map { type -> String in
                switch type {
                case "code": return NSLocalizedString("代码", comment: "Context aware preferred type: code")
                case "text": return NSLocalizedString("文本", comment: "Context aware preferred type: text")
                case "image": return NSLocalizedString("图片", comment: "Context aware preferred type: image")
                case "color": return NSLocalizedString("颜色", comment: "Context aware preferred type: color")
                case "url": return NSLocalizedString("链接", comment: "Context aware preferred type: url")
                case "file": return NSLocalizedString("文件", comment: "Context aware preferred type: file")
                default: return type
                }
            }
            return String(
                format: NSLocalizedString("%@ - 优先: %@", comment: "Context aware current app summary"),
                contextApp.localizedName ?? NSLocalizedString("App", comment: "Default app name"),
                typeNames.joined(separator: "/")
            )
        }

        return nil
    }
}

extension DeckUserDefaults {
    private static let contextAwareKey = "contextAwareEnabled"

    static var contextAwareEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: contextAwareKey) }
        set { UserDefaults.standard.set(newValue, forKey: contextAwareKey) }
    }
}
