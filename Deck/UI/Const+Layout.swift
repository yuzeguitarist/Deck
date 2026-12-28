// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import SwiftUI

extension Const {
    // Card dimensions (horizontal mode)
    static let cardSize: CGFloat = 200.0
    static let cardContentSize: CGFloat = 150.0
    static let cardHeaderSize: CGFloat = 40.0
    static let cardSpace: CGFloat = 16.0
    static let cardBottomPadding: CGFloat = 12.0
    static let linkCardImageSize: CGSize = CGSize(width: 640.0, height: 360.0)

    // Vertical mode card/row dimensions
    static let verticalWindowWidth: CGFloat = 380.0
    static let verticalWindowInset: CGFloat = 7.0
    static let verticalRowHeight: CGFloat = 72.0
    static let verticalCompactRowHeight: CGFloat = 34.0
    static let verticalRowSpace: CGFloat = 4.0
    static let verticalCompactRowSpace: CGFloat = 1.0
    static let verticalRowIconSize: CGFloat = 40.0
    static let verticalCompactRowIconSize: CGFloat = 20.0
    static let verticalRowTrailingWidth: CGFloat = 60.0

    static let windowHeight: CGFloat = 305.0
    static let minHorizontalPanelHeight: CGFloat = 305.0
    static let maxHorizontalPanelHeight: CGFloat = 420.0
    static let resizeHandleHeight: CGFloat = 8.0
    static let horizontalToolbarInset: CGFloat = space12
    // The toolbar endcaps share the panel's corner centers.
    static let horizontalToolbarHeight: CGFloat = (panelCornerRadius - horizontalToolbarInset) * 2
    static let horizontalToolbarListSpacing: CGFloat = space6
    static let horizontalQueueBarHeight: CGFloat = 33.0
    /// From the edges of the panel to the cards, whose corners share the centers of the panel's corners.
    static let horizontalCardInset: CGFloat = panelCornerRadius - radius
    static let verticalFloatingTopBarHeight: CGFloat = 40.0
    static let verticalFloatingTopBarTopPadding: CGFloat = 5.0
    static let verticalFloatingTopBarReservedHeight: CGFloat = verticalFloatingTopBarHeight + verticalFloatingTopBarTopPadding
    static let verticalFloatingTopBarFadeHeight: CGFloat = 52.0
    static let verticalFloatingTopBarOverlayHeight: CGFloat = verticalFloatingTopBarReservedHeight + verticalFloatingTopBarFadeHeight
    static let settingWidth: CGFloat = {
        // Use wider window for English/German due to longer text
        let languageCode = Locale.preferredLanguages.first?.lowercased() ?? ""
        return (languageCode.hasPrefix("en") || languageCode.hasPrefix("de")) ? 840.0 : 780.0
    }()
    static let settingHeight: CGFloat = 580.0

    static let space4: CGFloat = 4.0
    static let space6: CGFloat = 6.0
    static let space8: CGFloat = 8.0
    static let space12: CGFloat = 12.0
    static let space16: CGFloat = 16.0
    static let space24: CGFloat = 24.0
    static let space32: CGFloat = 32.0

    static let radius: CGFloat = {
        if #available(macOS 26.0, *) {
            return 16.0
        } else {
            return 12.0
        }
    }()

    static let smallRadius: CGFloat = 8.0
    static let panelCornerRadius: CGFloat = 28.0
    static let panelTopPadding: CGFloat = 10.0
    static let searchFieldRadius: CGFloat = 12.0

    static let iconSize: CGFloat = 16.0
    static let iconSizeLarge: CGFloat = 24.0
    static let appIconSize: CGFloat = 20.0
    static let cardAppIconSize: CGFloat = 28.0

    static let showDuration: Double = 0.12
    static let hideDuration: Double = 0.16

    static let contentShape = UnevenRoundedRectangle(
        topLeadingRadius: 0,
        bottomLeadingRadius: Const.radius,
        bottomTrailingRadius: Const.radius,
        topTrailingRadius: 0,
        style: .continuous
    )

    static let headerShape = UnevenRoundedRectangle(
        topLeadingRadius: Const.radius,
        bottomLeadingRadius: 0,
        bottomTrailingRadius: 0,
        topTrailingRadius: Const.radius,
        style: .continuous
    )
}
