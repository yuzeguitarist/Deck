// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

enum DeckSupportLinks {
    static let githubRepositoryURL = URL(string: "https://github.com/yuzeguitarist/Deck")!

    /// Deck for iPhone and iPad.
    static let phoneAppURL = URL(string: "https://apps.apple.com/app/deck-clipboard/id6846740208")!

    static var localizedSupportDevelopmentURL: URL {
        URL(string: supportDevelopmentPageBaseURLString())!
    }

    static var localizedSurveyURL: URL {
        URL(string: surveyPageBaseURLString())!
    }

    /// A page of the user guide, e.g. "automation/cli".
    /// `section` names a heading of the page, whose anchor differs between the languages.
    static func docs(_ path: String, section: (en: String, zh: String)? = nil) -> URL {
        let isChinese = prefersChineseLocalization()
        let base = isChinese ? "https://deckclip.app/zh-cn/docs/" : "https://deckclip.app/docs/"
        let fragment = section.map { "#" + (isChinese ? $0.zh : $0.en) } ?? ""
        return URL(string: base + path + fragment)!
    }

    /// A legal document on the website, e.g. "eula".
    static func legal(_ page: String) -> URL {
        URL(string: (prefersChineseLocalization() ? "https://deckclip.app/zh-cn/" : "https://deckclip.app/") + page)!
    }

    private static func supportDevelopmentPageBaseURLString() -> String {
        if prefersChineseLocalization() {
            return "https://deckclip.app/zh-cn/support-development"
        }
        return "https://deckclip.app/support-development"
    }

    private static func surveyPageBaseURLString() -> String {
        if prefersChineseLocalization() {
            return "https://deckclip.app/zh-cn/survey"
        }
        return "https://deckclip.app/survey"
    }

    private static func prefersChineseLocalization() -> Bool {
        let bundleCandidates = Bundle.main.preferredLocalizations.filter { !$0.isEmpty && $0.lowercased() != "base" }
        if let preferred = bundleCandidates.first {
            return preferred.lowercased().hasPrefix("zh")
        }

        let localeCandidates = Locale.preferredLanguages.filter { !$0.isEmpty }
        if let preferred = localeCandidates.first {
            return preferred.lowercased().hasPrefix("zh")
        }

        return Locale.current.identifier.lowercased().hasPrefix("zh")
    }
}
