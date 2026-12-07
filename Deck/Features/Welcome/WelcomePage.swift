// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

enum WelcomePageKind {
    case intro
    case quickAccess
    case queueMode
    case smartRules
    case contextAware
    case security
    case migration
    case start
}

struct WelcomePage: Identifiable {
    let id = UUID()
    let kind: WelcomePageKind
    let title: String
    let description: String
    let imageName: String
}

struct WelcomePageView: View {
    let page: WelcomePage

    private static let titleColor = Color(light: "000000", dark: "FFFFFF")
    private static let descColor = Color(light: "555555", dark: "AAAAAA")

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(page.title)
                .font(.system(size: 26, weight: .bold))
                .foregroundStyle(Self.titleColor)
                .padding(.bottom, 14)

            Text(page.description)
                .font(.system(size: 15))
                .foregroundStyle(Self.descColor)
                .lineSpacing(5)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 40)
    }
}
