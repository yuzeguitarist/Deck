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
    private static let evidenceDefaultsKey = "deckBackdropAppearanceEvidence"

    private var probeLayer: CALayer?
    private var onLumaChange: ((Double) -> Void)?
    private var didReceiveSample = false
    private(set) var lastLuma: Double?

    /// What was seen per `(appBundleID, screenID, layout)`, also after a new start, so the panel opens over a
    /// dark editor in dark glass from its first frame.
    private var evidence: [String: Int] = {
        (UserDefaults.standard.dictionary(forKey: evidenceDefaultsKey) as? [String: Int]) ?? [:]
    }()
    /// How the windows below the panel looked when it was last open over them.
    private var windows: [CGWindowID: Bool] = [:]
    private static let maxEntries = 64

    static var isSupported: Bool {
        guard #available(macOS 26.0, *),
              let cls = NSClassFromString("CABackdropLayer") as? CALayer.Type else {
            return false
        }
        return cls.instancesRespond(to: NSSelectorFromString("setTracksLuma:"))
    }

    /// The likely look of the background, or nil without good reason to expect one.
    func expectedDark(over window: CGWindowID?, place: String) -> Bool? {
        window.flatMap { windows[$0] } ?? BackdropEvidence(balance: evidence[place] ?? 0).isDark
    }

    func note(isDark: Bool, over window: CGWindowID?) {
        guard let window else { return }
        if windows.count >= Self.maxEntries, windows[window] == nil { windows.removeAll(keepingCapacity: true) }
        windows[window] = isDark
    }

    func note(isDark: Bool, place: String) {
        var known = BackdropEvidence(balance: evidence[place] ?? 0)
        let before = known
        known.note(isDark: isDark)
        guard known != before else { return }
        if evidence.count >= Self.maxEntries, evidence[place] == nil { evidence.removeAll(keepingCapacity: true) }
        evidence[place] = known.balance
        UserDefaults.standard.set(evidence, forKey: Self.evidenceDefaultsKey)
    }

    /// The window that covers most of `frame`, in the coordinates of AppKit.
    static func windowBelow(_ frame: NSRect) -> CGWindowID? {
        guard let top = NSScreen.screens.first?.frame.maxY,
              let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return nil }
        let area = CGRect(x: frame.minX, y: top - frame.maxY, width: frame.width, height: frame.height)
        let own = Int(ProcessInfo.processInfo.processIdentifier)
        for info in list {
            guard info[kCGWindowLayer as String] as? Int == 0, info[kCGWindowOwnerPID as String] as? Int != own,
                  let bounds = (info[kCGWindowBounds as String] as? NSDictionary).flatMap({ CGRect(dictionaryRepresentation: $0) }) else { continue }
            let covered = bounds.intersection(area)
            if covered.width * covered.height > area.width * area.height / 2 { return info[kCGWindowNumber as String] as? CGWindowID }
        }
        return nil
    }

    func start(in hostLayer: CALayer, onLumaChange: @escaping (Double) -> Void) {
        stop()
        guard Self.isSupported,
              let backdropClass = NSClassFromString("CABackdropLayer") as? CALayer.Type else {
            return
        }

        let probe = backdropClass.init()
        probe.frame = hostLayer.bounds
        probe.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        probe.isOpaque = false
        // A zero-opacity layer is culled. Keep luma callbacks without painting a second full-strength backdrop.
        probe.opacity = 0.01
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
        guard luma.isFinite, let probe = probeLayer, ObjectIdentifier(probe) == layerID else { return }
        if !didReceiveSample {
            didReceiveSample = true
            probe.removeAnimation(forKey: Self.kickAnimationKey)
        }
        lastLuma = luma
        onLumaChange?(luma)
    }
}
