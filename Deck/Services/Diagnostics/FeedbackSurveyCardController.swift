// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import Foundation
import Observation

@MainActor
@Observable
final class FeedbackSurveyCardController {
    static let shared = FeedbackSurveyCardController()

    /// The card is meant for people who have already used Deck enough to understand the workflow.
    private static let minimumHistoryItemCount = 100

    var isHiddenForCurrentSession = false

    private init() {}

    func shouldShowCard(
        itemCount: Int,
        query: String,
        selectedTagId: Int,
        isSearching: Bool,
        isQueueMode: Bool
    ) -> Bool {
        guard !DeckUserDefaults.feedbackSurveyCardPermanentlyHidden else { return false }
        guard !isHiddenForCurrentSession else { return false }
        guard itemCount >= Self.minimumHistoryItemCount else { return false }
        guard !isQueueMode else { return false }
        guard selectedTagId == (DeckTag.systemTags.first?.id ?? 1) else { return false }
        guard !isSearching else { return false }
        guard query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        return true
    }

    func openSurvey() {
        NSWorkspace.shared.open(Self.surveyURL(source: "history_card"))
    }

    func hideForCurrentSession() {
        isHiddenForCurrentSession = true
    }

    func hidePermanently() {
        DeckUserDefaults.feedbackSurveyCardPermanentlyHidden = true
        isHiddenForCurrentSession = true
    }

    private static func surveyURL(source: String) -> URL {
        let baseURL = DeckSupportLinks.localizedSurveyURL
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
            return baseURL
        }

        var queryItems = components.queryItems ?? []
        queryItems.removeAll { $0.name == "source" || $0.name == "surface" }
        queryItems.append(URLQueryItem(name: "source", value: "app"))
        queryItems.append(URLQueryItem(name: "surface", value: source))
        components.queryItems = queryItems
        return components.url ?? baseURL
    }
}
