// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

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

    /// - Parameter text: optional external text; uses inputBuffer when nil
    /// - Returns: the match, or nil if none
    func findMatchingResult(from text: String? = nil) -> TriggerMatchResult? {
        let buffer = (text ?? inputBuffer).lowercased()
        guard !buffer.isEmpty else { return nil }

        // 1. Template library bindings first (higher priority)
        let templateBindings = DeckUserDefaults.cursorAssistantTemplateBindings
        for (word, libraryIdString) in templateBindings {
            if buffer.hasSuffix(word) {
                if let libraryId = UUID(uuidString: libraryIdString) {
                    matchedTriggerWordLength = word.count
                    log.debug("CursorAssistant: Matched template binding '\(word)'")
                    return .templateLibrary(libraryId)
                }
            }
        }

        // 2. Type trigger words
        let allTriggers = getAllTriggerWords()
        for (word, types) in allTriggers {
            if buffer.hasSuffix(word) {
                matchedTriggerWordLength = word.count
                log.debug("CursorAssistant: Matched trigger word '\(word)'")
                return .types(types)
            }
        }

        matchedTriggerWordLength = 0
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

    // MARK: - Trigger Word Deletion

    /// - Parameter length: number of characters to delete
    func deleteTriggerWord(length: Int) {
        guard length > 0, AXIsProcessTrusted() else { return }

        let source = CGEventSource(stateID: .privateState)
        source?.localEventsSuppressionInterval = 0.0

        guard let source else { return }

        // 0x33 is the virtual key code of Delete
        for _ in 0..<length {
            guard let keyDown = CGEvent(keyboardEventSource: source, virtualKey: 0x33, keyDown: true),
                  let keyUp = CGEvent(keyboardEventSource: source, virtualKey: 0x33, keyDown: false) else {
                continue
            }

            keyDown.post(tap: .cghidEventTap)
            keyUp.post(tap: .cghidEventTap)
        }

        log.debug("CursorAssistant: Deleted \(length) characters (trigger word)")
    }
}
