// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

extension DeckUserDefaults {
    @UserDefault(key: PrefKey.ocrRecognitionLevel.rawValue, defaultValue: "accurate")
    nonisolated(unsafe)
    static var ocrRecognitionLevel: String

    @UserDefault(key: PrefKey.ocrUsesLanguageCorrection.rawValue, defaultValue: true)
    nonisolated(unsafe)
    static var ocrUsesLanguageCorrection: Bool

    nonisolated(unsafe) static var ocrRecognitionLanguages: [String] {
        get {
            let defaultLanguages = ["zh-Hans", "zh-Hant", "en-US", "ja-JP", "ko-KR"]
            return UserDefaults.standard.stringArray(forKey: PrefKey.ocrRecognitionLanguages.rawValue) ?? defaultLanguages
        }
        set {
            UserDefaults.standard.set(newValue, forKey: PrefKey.ocrRecognitionLanguages.rawValue)
        }
    }

    @UserDefault(key: PrefKey.ocrMaxTextLength.rawValue, defaultValue: 10000)
    nonisolated(unsafe)
    static var ocrMaxTextLength: Int

    @UserDefault(key: PrefKey.ocrBacklogNextID.rawValue, defaultValue: 0)
    static var ocrBacklogNextID: Int64
}
