// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

/// The first-launch guide: an upright card with Deck's icon, one thing to do at a time, and the buttons always in the same place.
struct WelcomeView: View {
    static let size = CGSize(width: 480, height: 620)

    @Bindable var model: WelcomeModel
    @State private var iconFrame = CGRect.zero
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        card
            .frame(width: Self.size.width, height: Self.size.height)
            .background(SettingsColors.background)
            .overlay(alignment: .topLeading) { backButton }
            .settingsMenuHost()
    }

    /// As high as it needs to be, so a check can see whether it fits.
    var card: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)

            // Outside of the pages, so it moves and shrinks from one to the next.
            icon

            page
                .id(model.step)
                .transition(pageTransition)

            Spacer(minLength: 0)

            buttons
        }
        .padding(.horizontal, 40)
        .padding(.top, 52)
        .padding(.bottom, 36)
        // In the margin under the first button, so the buttons are in the same place on every step.
        // As wide as the window, not as the page above it.
        .frame(maxWidth: .infinity)
        .overlay(alignment: .bottom) {
            if model.step == .welcome {
                WelcomeLegalNotice()
                    .padding(.horizontal, WelcomeLegalNotice.margin)
                    .padding(.bottom, 11)
                    .transition(.opacity.animation(.smooth(duration: 0.18)))
            }
        }
    }

    /// The next page comes when the icon has made room for it.
    private var pageTransition: AnyTransition {
        let change = reduceMotion ? AnyTransition.opacity : AnyTransition(.blurReplace)
        return .asymmetric(
            insertion: change.animation(.smooth(duration: 0.35).delay(0.18)),
            removal: change.animation(.smooth(duration: 0.18))
        )
    }

    private var icon: some View {
        let side: CGFloat = model.step == .welcome ? 128 : model.step == .ready ? 96 : 72
        return AppIconView(size: 128)
            .scaleEffect(side / 128)
            .frame(width: side, height: side)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { iconFrame = $0 }
            .accessibilityHidden(true)
    }

    private var page: some View {
        VStack(spacing: 0) {
            Text(title)
                .font(.system(size: 24, weight: .bold))
                .foregroundStyle(SettingsColors.textPrimary)
                .accessibilityAddTraits(.isHeader)
                .padding(.top, model.step == .welcome ? 24 : 16)

            Text(subtitle)
                .font(.system(size: 13.5))
                .foregroundStyle(SettingsColors.textSecondary)
                .lineSpacing(2)
                .padding(.top, 8)

            content
                .padding(.top, 28)
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var title: String {
        switch model.step {
        case .welcome:
            return NSLocalizedString("欢迎使用 Deck", comment: "Welcome: window title")
        case .setup:
            return NSLocalizedString("设置 Deck", comment: "Welcome: title of the setup step")
        case .permission:
            return model.isPermissionGranted
                ? NSLocalizedString("已允许 Deck", comment: "Welcome: title once the permission is there")
                : NSLocalizedString("直接粘贴到其他 App", comment: "Welcome: title of the permission step")
        case .migration:
            return NSLocalizedString("导入剪贴板历史", comment: "Import clipboard history")
        case .ready:
            return NSLocalizedString("一切就绪", comment: "Welcome: title of the last step")
        }
    }

    private var subtitle: String {
        switch model.step {
        case .welcome:
            return NSLocalizedString("注重隐私的原生 macOS 剪贴板管理器。", comment: "Welcome: what Deck is")
        case .setup:
            return NSLocalizedString("你可以随时在设置中更改。", comment: "Welcome: setup step")
        case .permission:
            return model.isPermissionGranted
                ? NSLocalizedString("Deck 可以直接粘贴到其他 App", comment: "Accessibility granted")
                : AccessibilityPermission.instruction
        case .migration:
            return NSLocalizedString("Deck 在这台 Mac 上找到了其他 App 的剪贴板历史。", comment: "Welcome: import step")
        case .ready:
            return shortcut.isEmpty
                ? NSLocalizedString("从菜单栏打开 Deck，查看复制的内容。", comment: "Welcome: last step without a shortcut")
                : NSLocalizedString("在任何 App 中按下快捷键，查看复制的内容。", comment: "Welcome: last step")
        }
    }

    @ViewBuilder
    private var content: some View {
        switch model.step {
        case .welcome:
            EmptyView()
        case .setup:
            WelcomeSetup(model: model)
        case .permission:
            WelcomePermissionPicture(isGranted: model.isPermissionGranted)
        case .migration:
            WelcomeMigration(migration: model.migration)
        case .ready:
            HStack(spacing: 8) {
                ForEach(Array(SettingsKeySymbols.symbols(modifiers: shortcut.modifiers, key: shortcut.displayKey).enumerated()), id: \.offset) { _, symbol in
                    SettingsKeycap(symbol: symbol, size: 24)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(shortcut.displayString)
        }
    }

    private var shortcut: KeyboardShortcut {
        HotKeyManager.shared.getHotKey(key: "app_launch")?.shortcut ?? .empty
    }

    // MARK: - Buttons

    @ViewBuilder
    private var backButton: some View {
        if model.previous != nil {
            SettingsIconButton(systemName: "chevron.left", help: NSLocalizedString("返回", comment: "Settings: navigate back"), size: 24, action: model.back)
                .keyboardShortcut("[", modifiers: .command)
                // Beside the buttons of the window.
                .padding(.leading, 92)
                .padding(.top, 14)
                .transition(.opacity)
        }
    }

    private var buttons: some View {
        HStack(spacing: 10) {
            if let other = secondaryButton {
                Button(other, action: model.next)
                    .buttonStyle(WelcomeButtonStyle(isPrimary: false))
                    .transition(.opacity)
            }
            Button(primaryButton, action: goOn)
                .buttonStyle(WelcomeButtonStyle(isPrimary: true))
                .keyboardShortcut(.defaultAction)
                .disabled(model.step == .migration && model.migration.isImporting)
        }
        .animation(.smooth(duration: 0.3), value: primaryButton)
    }

    private var primaryButton: String {
        switch model.step {
        case .welcome:
            return NSLocalizedString("开始使用", comment: "Welcome: title page 6")
        case .permission where !model.isPermissionGranted:
            return NSLocalizedString("打开系统设置", comment: "Open System Settings")
        case .migration where !model.migration.importableSources.isEmpty:
            return NSLocalizedString("导入", comment: "Import")
        case .setup, .permission, .migration:
            return NSLocalizedString("继续", comment: "Welcome: go to the next step")
        case .ready:
            return NSLocalizedString("打开 Deck", comment: "Open Deck")
        }
    }

    /// Goes on without doing what the step is for.
    private var secondaryButton: String? {
        switch model.step {
        case .permission where !model.isPermissionGranted:
            return NSLocalizedString("稍后", comment: "Welcome: do this later")
        case .migration where !model.migration.importableSources.isEmpty || model.migration.isImporting:
            return NSLocalizedString("跳过", comment: "Welcome: skip the import")
        default:
            return nil
        }
    }

    private func goOn() {
        switch model.step {
        case .permission where !model.isPermissionGranted:
            model.askForPermission(from: iconOnScreen)
        case .migration where !model.migration.importableSources.isEmpty:
            model.migration.importAll()
        default:
            model.next()
        }
    }

    private var iconOnScreen: CGRect? {
        guard let window = WelcomeWindowController.shared.window, let height = window.contentView?.bounds.height else { return nil }
        return window.convertToScreen(CGRect(x: iconFrame.minX, y: height - iconFrame.maxY, width: iconFrame.width, height: iconFrame.height))
    }
}

/// What going on means: one small line with the license agreement and the privacy policy as links.
struct WelcomeLegalNotice: View {
    /// To the sides of the window.
    static let margin: CGFloat = 24
    /// How far the line may shrink to stay one line in every language.
    static let smallestScale: CGFloat = 0.9

    var body: some View {
        Self.line
            .lineLimit(1)
            .minimumScaleFactor(Self.smallestScale)
            #if DEBUG
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { Self.shownWidth = $0 }
            #endif
    }

    #if DEBUG
    /// How wide the line is in the window, for WelcomeWindowCheck.
    @MainActor static var shownWidth: CGFloat = 0
    #endif

    /// As wide as it needs to be, so a check can see whether it fits.
    static var line: some View {
        Text(text)
            .font(.system(size: 11))
            .foregroundStyle(SettingsColors.textTertiary)
            .tint(SettingsColors.textSecondary)
    }

    private static var text: AttributedString {
        let format = NSLocalizedString("继续即表示你同意%1$@和%2$@。", comment: "Welcome: the line under the first button. %1$@ is the license agreement and %2$@ the privacy policy; both are links")
        let links = [
            (NSLocalizedString("许可协议", comment: "Welcome: the End User License Agreement, as a link in a sentence"), DeckSupportLinks.legal("eula")),
            (NSLocalizedString("隐私政策", comment: "Welcome: the Privacy Policy, as a link in a sentence"), DeckSupportLinks.legal("privacy")),
        ]
        var text = AttributedString(format)
        for (index, (name, url)) in links.enumerated() {
            guard let place = text.range(of: "%\(index + 1)$@") else { continue }
            var link = AttributedString(name)
            link.link = url
            link.underlineStyle = .single
            text.replaceSubrange(place, with: link)
        }
        return text
    }
}

/// A large round button: Liquid Glass on macOS 26 and later, in black or white for the main action.
struct WelcomeButtonStyle: ButtonStyle {
    let isPrimary: Bool

    func makeBody(configuration: Configuration) -> some View {
        Label(configuration: configuration, isPrimary: isPrimary)
    }

    private struct Label: View {
        let configuration: ButtonStyleConfiguration
        let isPrimary: Bool
        @State private var isHovered = false
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label
                .font(.system(size: 14, weight: .semibold))
                .lineLimit(1)
                .fixedSize()
                .foregroundStyle(isPrimary ? Color(light: "FFFFFF", dark: "1C1C1E") : SettingsColors.textPrimary)
                .padding(.horizontal, 24)
                .frame(minWidth: 120, minHeight: 38)
                .modifier(Surface(color: isPrimary ? SettingsColors.accentButton.opacity(isHovered ? 0.86 : 0.94) : isHovered ? SettingsColors.controlPressed : SettingsColors.surfaceVariant))
                .opacity(isEnabled ? 1 : 0.4)
                .scaleEffect(configuration.isPressed ? 0.97 : 1)
                .animation(.spring(duration: 0.25, bounce: 0.3), value: configuration.isPressed)
                .contentShape(Capsule())
                .onHover { isHovered = $0 }
        }
    }

    private struct Surface: ViewModifier {
        let color: Color

        func body(content: Content) -> some View {
            if #available(macOS 26.0, *) {
                content.modifier(GlassSheet(color: color, shape: Capsule()))
            } else {
                content.background(color, in: Capsule())
            }
        }
    }
}

#Preview {
    WelcomeView(model: WelcomeModel())
}
