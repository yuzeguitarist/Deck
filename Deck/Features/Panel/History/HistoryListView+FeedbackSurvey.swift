// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

extension HistoryListView {
    func openFeedbackSurvey() {
        feedbackSurveyCard.openSurvey()
        // Do not show the card once the survey has been opened (#196)
        hideFeedbackSurvey()
    }

    func hideFeedbackSurvey() {
        guard vm.layoutMode == .horizontal else {
            commitFeedbackSurveyHide()
            return
        }
        guard !isFeedbackSurveyCardBlurring else { return }

        Task {
            await animateHorizontalRemoval(
                blur: { isFeedbackSurveyCardBlurring = true },
                fade: { isFeedbackSurveyCardFading = true },
                collapse: { isFeedbackSurveyCardCollapsing = true }
            )
            commitFeedbackSurveyHide()
        }
    }

    func commitFeedbackSurveyHide() {
        feedbackSurveyCard.hide()

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            isFeedbackSurveyCardBlurring = false
            isFeedbackSurveyCardFading = false
            isFeedbackSurveyCardCollapsing = false
        }
    }
}
