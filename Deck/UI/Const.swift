// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import SwiftUI

enum LayoutMode: Int, CaseIterable, Identifiable {
    case horizontal = 0   // Bottom, horizontal (default)
    case vertical  = 1    // Side, vertical

    var id: Int { rawValue }

    var displayName: String {
        switch self {
        case .horizontal: return NSLocalizedString("横版模式", comment: "Layout mode: Horizontal")
        case .vertical:   return NSLocalizedString("竖版模式", comment: "Layout mode: Vertical")
        }
    }
}

enum VerticalPanelSide: Int, CaseIterable, Identifiable {
    case right = 0
    case left = 1

    var id: Int { rawValue }

    var displayName: String {
        switch self {
        case .left: return NSLocalizedString("靠左", comment: "Vertical panel side: Left")
        case .right: return NSLocalizedString("靠右", comment: "Vertical panel side: Right")
        }
    }
}

enum Const {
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
    static let verticalRowSpace: CGFloat = 4.0
    static let verticalRowIconSize: CGFloat = 40.0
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
    
    static let primaryBackground: Color = Color(nsColor: .windowBackgroundColor)
    static let secondaryBackground: Color = Color(nsColor: .controlBackgroundColor)
    static let cardBackground: Color = Color.white.opacity(0.1)
    static let selectionColor: Color = Color.white.opacity(0.2)
    static let borderColor: Color = Color.white.opacity(0.1)

    /// Builds an AppKit dynamic color from a nonisolated context.
    ///
    /// With the Deck target's default `MainActor` isolation, creating the dynamic
    /// provider closure from a SwiftUI view/static member can make the closure
    /// MainActor-isolated. SwiftUI may resolve colors from its async DisplayLink
    /// renderer, so keep the provider itself nonisolated to avoid executor traps.
    nonisolated static func adaptiveColor(light: NSColor, dark: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
                return dark
            } else {
                return light
            }
        })
    }

    /// Darker gray in light mode; unchanged in dark mode
    nonisolated static func adaptiveGray(_ lightOpacity: Double = 0.5, darkOpacity: Double = 0.3) -> Color {
        adaptiveColor(
            light: NSColor.black.withAlphaComponent(lightOpacity),
            dark: NSColor.white.withAlphaComponent(darkOpacity)
        )
    }

    /// Card selection border color; dark border in light mode
    static let selectionBorderColor: Color = adaptiveColor(
        light: NSColor.black.withAlphaComponent(0.4),
        dark: NSColor.white.withAlphaComponent(0.5)
    )

    /// Color of the quick-paste `#` index in the vertical row subtitle (same layout as queue mode, which stays `.orange`).
    static let verticalQuickPasteSubtitleIndexColor: Color = adaptiveColor(
        light: NSColor.black.withAlphaComponent(0.52),
        dark: NSColor.white.withAlphaComponent(0.72)
    )

    /// Card header background; higher contrast
    static let cardHeaderBackground: Color = {
        if #available(macOS 26.0, *) {
            // Close to the white card body so the header doesn't melt into the glass panel.
            return adaptiveColor(
                light: NSColor(red: 0.955, green: 0.955, blue: 0.97, alpha: 1.0),
                dark: NSColor(red: 0.27, green: 0.27, blue: 0.285, alpha: 1.0)
            )
        }
        return adaptiveColor(
            light: NSColor(red: 0.92, green: 0.92, blue: 0.94, alpha: 0.98),
            dark: NSColor(red: 0.22, green: 0.22, blue: 0.24, alpha: 0.95)
        )
    }()

    /// Card content background; Material Design style surface color
    static let cardContentBackground: Color = {
        if #available(macOS 26.0, *) {
            return adaptiveColor(
                light: NSColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0),
                dark: NSColor(red: 0.215, green: 0.215, blue: 0.23, alpha: 1.0)
            )
        }
        return adaptiveColor(
            light: NSColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.98),
            dark: NSColor(red: 0.17, green: 0.17, blue: 0.18, alpha: 0.98)
        )
    }()

    /// Button/element background; higher contrast
    static let elementBackground: Color = adaptiveColor(
        light: NSColor(red: 0.0, green: 0.0, blue: 0.0, alpha: 0.06),
        dark: NSColor(red: 0.28, green: 0.28, blue: 0.30, alpha: 0.9)
    )

    /// Popup frosted-glass overlay; raised background opacity
    static let panelOverlay: Color = {
        if #available(macOS 26.0, *) {
            return adaptiveColor(
                light: NSColor.white.withAlphaComponent(0.06),
                dark: NSColor.black.withAlphaComponent(0.10)
            )
        }
        return adaptiveColor(
            light: NSColor(red: 0.96, green: 0.96, blue: 0.97, alpha: 0.5),
            dark: NSColor(red: 0.12, green: 0.12, blue: 0.14, alpha: 0.55)
        )
    }()

    /// Card shadow; stronger in light mode
    static let cardShadowColor: Color = adaptiveColor(
        light: NSColor.black.withAlphaComponent(0.15),
        dark: NSColor.black.withAlphaComponent(0.3)
    )

    static let cardShadowRadius: CGFloat = {
        if NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
            return 6.0
        } else {
            return 10.0
        }
    }()
    
    static let maxPreviewTextLength: Int = 500
    static let maxSearchTextLength: Int = 5000
    static let maxSmartAnalysisLength: Int = 8000
    static let maxPreviewBodyLength: Int = 10000
    nonisolated static let maxSemanticTextLength: Int = 512
    static let semanticCandidateLimit: Int = 800
    static let maxRichTextSanitizeBytes: Int = 512 * 1024
    static let largeBlobThreshold: Int = 512 * 1024 // 512KB threshold for offloading binary payloads
    static let maxBase64ImageBytes: Int = 2 * 1024 * 1024 // 2MB cap for base64 image preview
    static let pageSize: Int = 50
    // Script safety
    static let scriptExecutionTimeout: TimeInterval = 5.0  // 5 seconds timeout
    static let scriptMaxInputLength: Int = 100_000         // 100KB max input
    nonisolated static let scriptMaxOutputLength: Int = 100_000        // 100KB max output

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

/// Compile-time feature flags, independent of UserDefaults; used to fully disable features that are not ready before App Store release.
enum DeckBuildFlags {
    /// When `false`, iCloud CloudKit sync never runs (no `CKContainer` access, no sync Task dispatch).
    /// Set to `true` when enabling iCloud for release, together with Capabilities / entitlements.
    nonisolated static let isCloudSyncCompiledIn = false
}

// MARK: - Support & outbound links

enum DeckSupportLinks {
    static let githubRepositoryURL = URL(string: "https://github.com/yuzeguitarist/Deck")!

    static var localizedSupportDevelopmentURL: URL {
        URL(string: supportDevelopmentPageBaseURLString())!
    }

    static var localizedSurveyURL: URL {
        URL(string: surveyPageBaseURLString())!
    }

    /// A page of the user guide, e.g. "automation/cli".
    static func docs(_ path: String) -> URL {
        let base = prefersChineseLocalization() ? "https://deckclip.app/zh-cn/docs/" : "https://deckclip.app/docs/"
        return URL(string: base + path)!
    }

    private static func supportDevelopmentPageBaseURLString() -> String {
        if prefersChineseLocalization() {
            return "https://deckclip.app/zh-cn/support-development"
        }
        return "https://deckclip.app/support-development"
    }

    private static func surveyPageBaseURLString() -> String {
        if prefersChineseLocalization() {
            return "https://deckclip.app/zh-cn/survey"
        }
        return "https://deckclip.app/survey"
    }

    private static func prefersChineseLocalization() -> Bool {
        let bundleCandidates = Bundle.main.preferredLocalizations.filter { !$0.isEmpty && $0.lowercased() != "base" }
        if let preferred = bundleCandidates.first {
            return preferred.lowercased().hasPrefix("zh")
        }

        let localeCandidates = Locale.preferredLanguages.filter { !$0.isEmpty }
        if let preferred = localeCandidates.first {
            return preferred.lowercased().hasPrefix("zh")
        }

        return Locale.current.identifier.lowercased().hasPrefix("zh")
    }
}
