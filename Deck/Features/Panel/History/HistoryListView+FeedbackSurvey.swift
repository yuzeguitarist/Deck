// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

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

        runHorizontalSlotRemovalAnimation(
            setBlurred: { isFeedbackSurveyCardBlurring = $0 },
            setFading: { isFeedbackSurveyCardFading = $0 },
            setCollapsing: { isFeedbackSurveyCardCollapsing = $0 },
            shouldContinue: { isFeedbackSurveyCardBlurring },
            commit: { commitFeedbackSurveyHide() },
            rollback: {
                isFeedbackSurveyCardBlurring = false
                isFeedbackSurveyCardFading = false
                isFeedbackSurveyCardCollapsing = false
            }
        )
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
