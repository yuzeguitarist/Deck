// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import QuartzCore

/// Hardware-backed WindowServer luminance probe for the clipboard panel's Liquid Glass surface.
///
/// Uses an invisible `CABackdropLayer` (`allowsSubstituteColor = true`, `substituteColor = clear`,
/// `scale = 0.0625`, `reducesCaptureBitDepth = true`, `tracksLuma = true`) mounted below the panel's
/// glass and content layers. WindowServer pushes average behind-window luminance (`0.0...1.0`) via
/// `backdropLayer(_:didChangeLuma:)` with zero Screen Recording permission, zero CPU pixel readback,
/// zero feedback loop from Deck's own cards/glass, and zero wakeups once stopped on panel close.
@MainActor
final class PanelBackdropLuminanceMonitor: NSObject, CALayerDelegate {
    private static let kickAnimationKey = "deckBackdropLumaKick"
    private static let hintsDefaultsKey = "deckBackdropAppearanceHints"

    private var probeLayer: CALayer?
    private var onLumaChange: ((Double) -> Void)?
    private var didReceiveSample = false
    private(set) var lastLuma: Double?

    /// Bounded persisted cache of last observed dark/light state per `(appBundleID, screenID, layout)`
    /// so reopening Deck over a dark IDE starts in Dark Liquid Glass on frame 0 even right after launch.
    private var backdropHints: [String: Bool] = {
        (UserDefaults.standard.dictionary(forKey: hintsDefaultsKey) as? [String: Bool]) ?? [:]
    }()
    private static let maxHintEntries = 32

    static var isSupported: Bool {
        guard #available(macOS 26.0, *),
              let cls = NSClassFromString("CABackdropLayer") as? CALayer.Type else {
            return false
        }
        return cls.instancesRespond(to: NSSelectorFromString("setTracksLuma:"))
    }

    func hintIsDark(forKey key: String?) -> Bool? {
        guard let key else { return nil }
        return backdropHints[key]
    }

    func recordHint(isDark: Bool, forKey key: String?) {
        guard let key else { return }
        guard backdropHints[key] != isDark else { return }
        if backdropHints.count >= Self.maxHintEntries, backdropHints[key] == nil {
            backdropHints.removeAll(keepingCapacity: true)
        }
        backdropHints[key] = isDark
        UserDefaults.standard.set(backdropHints, forKey: Self.hintsDefaultsKey)
    }

    func clearHints() {
        backdropHints.removeAll(keepingCapacity: false)
        UserDefaults.standard.removeObject(forKey: Self.hintsDefaultsKey)
    }

    func start(in hostLayer: CALayer, frame: CGRect, onLumaChange: @escaping (Double) -> Void) {
        stop()
        guard Self.isSupported,
              let backdropClass = NSClassFromString("CABackdropLayer") as? CALayer.Type else {
            return
        }

        let probe = backdropClass.init()
        probe.frame = frame
        probe.isOpaque = false
        probe.backgroundColor = nil
        probe.delegate = self
        if probe.responds(to: NSSelectorFromString("setWindowServerAware:")) {
            probe.setValue(true, forKey: "windowServerAware")
        }
        if probe.responds(to: NSSelectorFromString("setScale:")) {
            probe.setValue(0.0625, forKey: "scale")
        }
        if probe.responds(to: NSSelectorFromString("setReducesCaptureBitDepth:")) {
            probe.setValue(true, forKey: "reducesCaptureBitDepth")
        }
        if probe.responds(to: NSSelectorFromString("setAllowsSubstituteColor:")) &&
            probe.responds(to: NSSelectorFromString("setSubstituteColor:")) {
            probe.setValue(true, forKey: "allowsSubstituteColor")
            probe.setValue(NSColor.clear.cgColor, forKey: "substituteColor")
        }
        probe.setValue(true, forKey: "tracksLuma")

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        hostLayer.insertSublayer(probe, at: 0)
        CATransaction.commit()

        // A subpixel 0.30 s animation straddles WindowServer's 4 Hz luma tick so the initial
        // luminance sample arrives even over a completely static background window. It is
        // cancelled immediately as soon as the first sample lands.
        let kick = CABasicAnimation(keyPath: "transform.translation.x")
        kick.fromValue = 0.5
        kick.toValue = 0.0
        kick.duration = 0.30
        probe.add(kick, forKey: Self.kickAnimationKey)

        self.probeLayer = probe
        self.onLumaChange = onLumaChange
        self.didReceiveSample = false
        self.lastLuma = nil
    }

    func updateFrame(_ frame: CGRect) {
        guard let probeLayer else { return }
        guard probeLayer.frame != frame else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        probeLayer.frame = frame
        CATransaction.commit()
    }

    func stop() {
        if let probe = probeLayer {
            if probe.responds(to: NSSelectorFromString("setTracksLuma:")) {
                probe.setValue(false, forKey: "tracksLuma")
            }
            probe.removeAnimation(forKey: Self.kickAnimationKey)
            probe.delegate = nil
            probe.removeFromSuperlayer()
        }
        probeLayer = nil
        onLumaChange = nil
        didReceiveSample = false
        lastLuma = nil
    }

    @objc(backdropLayer:didChangeLuma:)
    nonisolated func backdropLayer(_ layer: CALayer, didChangeLuma luma: Double) {
        let layerID = ObjectIdentifier(layer)
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                self.deliverLumaSample(luma, from: layerID)
            }
        } else {
            Task { @MainActor [weak self] in
                self?.deliverLumaSample(luma, from: layerID)
            }
        }
    }

    private func deliverLumaSample(_ luma: Double, from layerID: ObjectIdentifier) {
        guard let probe = probeLayer, ObjectIdentifier(probe) == layerID else { return }
        if !didReceiveSample {
            didReceiveSample = true
            probe.removeAnimation(forKey: Self.kickAnimationKey)
        }
        lastLuma = luma
        onLumaChange?(luma)
    }
}
