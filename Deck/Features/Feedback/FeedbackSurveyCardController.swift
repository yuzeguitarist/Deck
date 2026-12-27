// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import DeckSync
import Foundation

/// The card at the start of the history. It asks for feedback, or tells of Deck for iPhone and iPad.
@MainActor
@Observable
final class FeedbackSurveyCardController {
    enum Topic {
        case phoneApp, survey
    }

    static let shared = FeedbackSurveyCardController()

    /// The card is meant for people who have already used Deck enough to understand the workflow.
    private static let minimumHistoryItemCount = 100

    private let isPhoneAppHidden = DeckUserDefaults.phoneAppCardHidden
    private let isSurveyHidden = DeckUserDefaults.feedbackSurveyCardPermanentlyHidden
    /// One card was dismissed. The other one does not take its place before Deck starts again.
    private var isDismissed = false

    private init() {}

    /// Whoever syncs with an iPhone or iPad has the app.
    private var hasPhoneApp: Bool { CloudSyncService.existing?.devices.contains { $0.model != .mac } ?? false }

    var topic: Topic { isPhoneAppHidden || hasPhoneApp ? .survey : .phoneApp }

    func shouldShowCard(
        itemCount: Int,
        query: String,
        selectedTagId: Int,
        isSearching: Bool,
        isQueueMode: Bool
    ) -> Bool {
        guard !isDismissed, topic != .survey || !isSurveyHidden else { return false }
        guard itemCount >= Self.minimumHistoryItemCount else { return false }
        guard !isQueueMode else { return false }
        guard selectedTagId == (DeckTag.systemTags.first?.id ?? 1) else { return false }
        guard !isSearching else { return false }
        guard query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        return true
    }

    func openSurvey() {
        switch topic {
        case .survey: NSWorkspace.shared.open(Self.surveyURL(source: "history_card"))
        // The app is for another device, so there is a code to scan.
        case .phoneApp:
            PhoneAppSettingsSection.Code.shared.isShown = true
            SettingsWindowController.shared.showWindow(selecting: .cloudSync)
        }
    }

    /// For good: a card that was dismissed does not come back (#211).
    func hide() {
        switch topic {
        case .survey: DeckUserDefaults.feedbackSurveyCardPermanentlyHidden = true
        case .phoneApp: DeckUserDefaults.phoneAppCardHidden = true
        }
        isDismissed = true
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
