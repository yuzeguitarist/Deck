// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI
import Foundation
import AppKit
import Carbon

extension HistoryListView {
    func openFeedbackSurvey() {
        feedbackSurveyCard.openSurvey()
        // Do not show the card once the survey has been opened (#196)
        requestHideFeedbackSurvey(.permanently)
    }

    func hideFeedbackSurveyForCurrentSession() {
        requestHideFeedbackSurvey(.currentSession)
    }

    func hideFeedbackSurveyPermanently() {
        requestHideFeedbackSurvey(.permanently)
    }

    func requestHideFeedbackSurvey(_ action: FeedbackSurveyHideAction) {
        guard vm.layoutMode == .horizontal else {
            commitFeedbackSurveyHide(action)
            return
        }
        guard !isFeedbackSurveyCardBlurring else { return }

        runHorizontalSlotRemovalAnimation(
            setBlurred: { isFeedbackSurveyCardBlurring = $0 },
            setFading: { isFeedbackSurveyCardFading = $0 },
            setCollapsing: { isFeedbackSurveyCardCollapsing = $0 },
            shouldContinue: { isFeedbackSurveyCardBlurring },
            commit: { commitFeedbackSurveyHide(action) },
            rollback: {
                isFeedbackSurveyCardBlurring = false
                isFeedbackSurveyCardFading = false
                isFeedbackSurveyCardCollapsing = false
            }
        )
    }

    func commitFeedbackSurveyHide(_ action: FeedbackSurveyHideAction) {
        switch action {
        case .currentSession:
            feedbackSurveyCard.hideForCurrentSession()
        case .permanently:
            feedbackSurveyCard.hidePermanently()
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            isFeedbackSurveyCardBlurring = false
            isFeedbackSurveyCardFading = false
            isFeedbackSurveyCardCollapsing = false
        }
    }
}
