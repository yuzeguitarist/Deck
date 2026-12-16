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

    private func backdropHintKey(for screen: NSScreen?) -> String {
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

    /// Applies the initial adaptive appearance before ordering the panel on screen so repeated
    /// opens over a dark IDE start in Dark Liquid Glass on frame 0 without flashing light.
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
        let hintKey = backdropHintKey(for: screen)
        let hintedDark = viewController.backdropLuminanceMonitor.hintIsDark(forKey: hintKey)
        let initialDark = BackdropAppearanceClassifier.resolveDark(
            mode: .system,
            currentDark: hintedDark,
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
        // Only persist per-app hints while unpinned; a pinned panel floats across arbitrary
        // Spaces and apps and must not poison another app's saved appearance hint.
        if !vm.isPanelPinned {
            let key = backdropHintKey(for: win.screen ?? adaptiveAppearanceTargetScreen)
            viewController.backdropLuminanceMonitor.recordHint(isDark: resolvedDark, forKey: key)
        }
        guard resolvedDark != adaptiveBackdropDark || win.appearance == nil else { return }
        adaptiveBackdropDark = resolvedDark
        applyPanelWindowAppearance(NSAppearance(named: resolvedDark ? .darkAqua : .aqua), on: win)
    }

    func applyPanelWindowAppearance(_ appearance: NSAppearance?, on win: NSWindow) {
        if win.appearance?.name != appearance?.name {
            // Suppress AppKit/SwiftUI's implicit 0.6s NSHostingView `CATransition` so Liquid Glass,
            // top bar icons/text, and history cards switch atomically in the exact same frame.
            NSAnimationContext.beginGrouping()
            NSAnimationContext.current.duration = 0
            NSAnimationContext.current.allowsImplicitAnimation = false
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            win.appearance = appearance
            win.layoutIfNeeded()
            viewController.stripAppearanceTransitionAnimations()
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
