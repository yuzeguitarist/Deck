// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    nonisolated static let deckRule: UTType = {
        if let registered = UTType("com.jellyfish.deck.rule") {
            return registered
        }
        return UTType(exportedAs: "com.jellyfish.deck.rule", conformingTo: .json)
    }()
}

nonisolated struct DeckRuleDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.deckRule, .json] }

    let rule: SmartRule

    init(rule: SmartRule) {
        self.rule = rule
    }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let file = try DeckRuleFile.import(from: data)
        guard let firstRule = file.rules.first else {
            throw CocoaError(.fileReadCorruptFile)
        }
        self.rule = firstRule
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        let data = try DeckRuleFile(rule: rule).export()
        return FileWrapper(regularFileWithContents: data)
    }
}
