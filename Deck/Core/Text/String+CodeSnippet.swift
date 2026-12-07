// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

extension String {
    private nonisolated static let codeSnippetPatterns: [String] = [
        "^\\s*(func|class|struct|enum|protocol|extension|import|var|let|if|else|for|while|switch|case|return|guard|defer|do|try|catch|throw|async|await)\\s",
        "^\\s*(def|class|import|from|if|elif|else|for|while|try|except|return|yield|async|await|lambda)\\s",
        "^\\s*(function|const|let|var|if|else|for|while|switch|case|return|async|await|import|export|class)\\s",
        "^\\s*\\{[\\s\\S]*\\}\\s*$",
        "^\\s*\\[[\\s\\S]*\\]\\s*$",
        "=>|->|::|&&|\\|\\|",
        "^\\s*[#@]\\w+",
        "\\w+\\(.*\\)\\s*[{;]?$"
    ]

    private nonisolated static let codeSnippetRegexes: [NSRegularExpression] = codeSnippetPatterns.compactMap {
        try? NSRegularExpression(pattern: $0)
    }

    nonisolated var isCodeSnippet: Bool {
        guard !isEmpty else { return false }
        let range = NSRange(startIndex..., in: self)
        for regex in Self.codeSnippetRegexes {
            if regex.firstMatch(in: self, options: [], range: range) != nil {
                return true
            }
        }
        return false
    }
}
