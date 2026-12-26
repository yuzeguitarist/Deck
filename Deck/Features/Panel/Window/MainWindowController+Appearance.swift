// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

extension MainWindowController {
    var isAdaptiveBackdropAppearanceAllowed: Bool {
        #if DEBUG
        if Self.isStaged || MemOptIsolation.isActive {
            return false
        }
        #endif
        guard PanelBackdropLuminanceMonitor.isSupported else { return false }
        let mode = AppearanceMode(rawValue: DeckUserDefaults.appearance) ?? .system
        return mode == .system
    }

    private var currentSystemIsDark: Bool {
        NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    private func backdropPlace(on screen: NSScreen?) -> String {
        let appID = preApp?.bundleIdentifier ?? "__desktop__"
        let screenNumber = (screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.intValue ?? 0
        return "\(appID)|\(screenNumber)|\(vm.layoutMode == .vertical ? "v" : "h")"
    }

    /// Reconciles the panel window and its attached overlays with the current theme preference.
    /// Called both when Settings changes Theme and before presenting the panel.
    func applyAppearancePreference() {
        guard let win = window else { return }
        if !isAdaptiveBackdropAppearanceAllowed {
            isAdaptiveAppearanceSessionActive = false
            adaptiveAppearanceTargetScreen = nil
            viewController.stopBackdropLuminanceMonitoring()
            adaptiveBackdropDark = nil
            applyPanelWindowAppearance(nil, on: win)
            return
        }
        if viewController.isPresented {
            prepareAdaptiveAppearanceForPresentation(on: win, targetScreen: win.screen)
            startAdaptiveAppearanceMonitoring(on: win)
        }
    }

    /// Begins with the look the background most likely asks for, and stays with it unless the first live
    /// sample clearly says otherwise.
    func prepareAdaptiveAppearanceForPresentation(on win: NSWindow, targetScreen: NSScreen?) {
        guard isAdaptiveBackdropAppearanceAllowed else {
            isAdaptiveAppearanceSessionActive = false
            adaptiveAppearanceTargetScreen = nil
            adaptiveBackdropDark = nil
            applyPanelWindowAppearance(nil, on: win)
            return
        }
        isAdaptiveAppearanceSessionActive = true
        let screen = targetScreen ?? win.screen
        adaptiveAppearanceTargetScreen = screen
        adaptiveBackdropWindow = PanelBackdropLuminanceMonitor.windowBelow(win.frame)
        notedBackdropPlace = nil
        let expected = viewController.backdropLuminanceMonitor.expectedDark(over: adaptiveBackdropWindow, place: backdropPlace(on: screen))
        let initialDark = BackdropAppearanceClassifier.resolveDark(
            mode: .system,
            currentDark: expected,
            systemDark: currentSystemIsDark,
            luma: nil
        )
        adaptiveBackdropDark = initialDark
        applyPanelWindowAppearance(NSAppearance(named: initialDark ? .darkAqua : .aqua), on: win)
    }

    func startAdaptiveAppearanceMonitoring(on win: NSWindow) {
        guard isAdaptiveBackdropAppearanceAllowed else {
            isAdaptiveAppearanceSessionActive = false
            viewController.stopBackdropLuminanceMonitoring()
            return
        }
        isAdaptiveAppearanceSessionActive = true
        viewController.startBackdropLuminanceMonitoring { [weak self] luma in
            self?.handleBackdropLuminanceSample(luma)
        }
    }

    func stopAdaptiveAppearanceMonitoring() {
        isAdaptiveAppearanceSessionActive = false
        adaptiveAppearanceTargetScreen = nil
        viewController.stopBackdropLuminanceMonitoring()
    }

    private func handleBackdropLuminanceSample(_ luma: Double) {
        guard isAdaptiveBackdropAppearanceAllowed,
              isAdaptiveAppearanceSessionActive,
              let win = window else { return }
        let resolvedDark = BackdropAppearanceClassifier.resolveDark(
            mode: .system,
            currentDark: adaptiveBackdropDark,
            systemDark: currentSystemIsDark,
            luma: luma
        )
        // A pinned panel sees other windows than the one it was opened over. Over a background between light
        // and dark the look only repeats what was expected, which is no evidence for it.
        if !vm.isPanelPinned, BackdropAppearanceClassifier.isClear(luma) {
            let monitor = viewController.backdropLuminanceMonitor
            monitor.note(isDark: resolvedDark, over: adaptiveBackdropWindow)
            let place = backdropPlace(on: win.screen ?? adaptiveAppearanceTargetScreen)
            if notedBackdropPlace != place {
                notedBackdropPlace = place
                monitor.note(isDark: resolvedDark, place: place)
            }
        }
        guard resolvedDark != adaptiveBackdropDark || win.appearance == nil else { return }
        adaptiveBackdropDark = resolvedDark
        applyPanelWindowAppearance(NSAppearance(named: resolvedDark ? .darkAqua : .aqua), on: win)
    }

    func applyPanelWindowAppearance(_ appearance: NSAppearance?, on win: NSWindow) {
        if win.appearance?.name != appearance?.name {
            // Give the entire surface one transition when a live reading corrects the hint.
            // A separate transition on the hosting view would leave the text behind the glass.
            NSAnimationContext.beginGrouping()
            NSAnimationContext.current.duration = 0
            NSAnimationContext.current.allowsImplicitAnimation = false
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            win.appearance = appearance
            win.layoutIfNeeded()
            viewController.stripAppearanceTransitionAnimations()
            if isAdaptiveAppearanceSessionActive { viewController.transitionBackdropAppearance() }
            CATransaction.commit()
            NSAnimationContext.endGrouping()
        }
        updateShadowForCurrentAppearance(on: win)
        if PreviewWindowController.isInitialized {
            PreviewWindowController.shared.syncAppearance(appearance)
        }
    }

    func updateShadowForCurrentAppearance(on win: NSWindow) {
        if #available(macOS 26.0, *) {
            let isDark = win.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            win.hasShadow = !isDark
        } else {
            win.hasShadow = false
        }
    }
}
