// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

extension CursorAssistantService {
    func addTriggerWord(_ word: String, types: [ClipItemType]) {
        var triggers = DeckUserDefaults.cursorAssistantTriggers
        triggers[word.lowercased()] = types.map { $0.rawValue }
        DeckUserDefaults.cursorAssistantTriggers = triggers
    }

    func removeTriggerWord(_ word: String) {
        var triggers = DeckUserDefaults.cursorAssistantTriggers
        triggers.removeValue(forKey: word.lowercased())
        DeckUserDefaults.cursorAssistantTriggers = triggers
    }

    /// Returns all trigger words (built-in + custom)
    func getAllTriggerWords() -> [String: [ClipItemType]] {
        var all = triggerWords
        let custom = DeckUserDefaults.cursorAssistantTriggers
        for (word, typeStrings) in custom {
            let types = typeStrings.compactMap { ClipItemType(rawValue: $0) }
            if !types.isEmpty {
                all[word] = types
            }
        }
        return all
    }

    func findMatchingResult(at focus: CursorAssistantFocus) -> CursorAssistantSession.Trigger? {
        guard let field = focus.field, let caret = focus.selection, caret.length == 0, caret.location > 0 else { return nil }
        let libraries = DeckUserDefaults.cursorAssistantTemplateBindings.compactMapValues(UUID.init(uuidString:))
        let words = libraries.map { ($0.key, TriggerMatchResult.templateLibrary($0.value)) }
            + getAllTriggerWords().map { ($0.key, TriggerMatchResult.types($0.value)) }
        let length = min(caret.location, words.map { $0.0.utf16.count }.max() ?? 0)
        let prefix = NSRange(location: caret.location - length, length: length)
        guard length > 0, let text = editor.text(in: prefix, of: field), text.utf16.count == length else { return nil }

        for (word, result) in words where !word.isEmpty {
            guard let match = text.range(of: word, options: [.backwards, .anchored, .caseInsensitive]) else { continue }
            let suffix = String(text[match])
            let range = NSRange(location: caret.location - suffix.utf16.count, length: suffix.utf16.count)
            return CursorAssistantSession.Trigger(text: suffix, range: range, result: result)
        }
        return nil
    }

    func findMatchingItems(types: [ClipItemType]) async -> [ClipboardItem] {
        await DeckDataStore.shared.fetchRecentItems(limit: 5, types: types)
    }

    // MARK: - Template Library Bindings

    func bindTriggerWordToTemplate(_ word: String, library: TemplateLibrary) {
        var bindings = DeckUserDefaults.cursorAssistantTemplateBindings
        bindings[word.lowercased()] = library.id.uuidString
        DeckUserDefaults.cursorAssistantTemplateBindings = bindings
        log.info("CursorAssistant: Bound trigger word '\(word)' to template library '\(library.name)'")
    }

    func unbindTriggerWordFromTemplate(_ word: String) {
        var bindings = DeckUserDefaults.cursorAssistantTemplateBindings
        bindings.removeValue(forKey: word.lowercased())
        DeckUserDefaults.cursorAssistantTemplateBindings = bindings
        log.debug("CursorAssistant: Unbound trigger word '\(word)' from template library")
    }

    func getTemplateBindings() -> [(word: String, library: TemplateLibrary)] {
        let bindings = DeckUserDefaults.cursorAssistantTemplateBindings
        return bindings.compactMap { word, libraryIdString in
            guard let libraryId = UUID(uuidString: libraryIdString),
                  let library = TemplateLibraryService.shared.getLibrary(byId: libraryId) else {
                return nil
            }
            return (word, library)
        }
    }
}
