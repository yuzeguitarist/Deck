// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import SwiftUI

/// What the wave below the cards shows of the panel's state.
enum AmbientScene {
    /// A calm wave.
    case idle
    /// Two strands wound around each other.
    case searching
    /// A quicker, flatter wave.
    case tagSelected
    /// A calm wave that a light runs through once.
    case newCopy
}

/// A wave of small dots. Every dot has its place, and only its strength changes, so the wave flows without
/// anything moving on the screen. One small picture is drawn for a frame, on the processor.
struct AmbientWave: NSViewRepresentable {
    let scene: AmbientScene
    /// Rises with every new copy, each of which sends its own light.
    let copies: Int
    let isAnimating: Bool
    let isDark: Bool

    static let height: CGFloat = 20

    func makeNSView(context: Context) -> AmbientWaveView { AmbientWaveView() }

    func updateNSView(_ view: AmbientWaveView, context: Context) {
        view.show(scene, copies: copies, isAnimating: isAnimating, isDark: isDark)
    }
}

final class AmbientWaveView: NSView {
    private struct Shape {
        var amplitude: Double
        var speed: Double
        /// How strong the second strand is.
        var second: Double

        mutating func move(to other: Shape, by share: Double) {
            amplitude += (other.amplitude - amplitude) * share
            speed += (other.speed - speed) * share
            second += (other.second - second) * share
        }
    }

    private static let rows = 6
    private static let pitch: CGFloat = 3.5
    private static let frameInterval: TimeInterval = 1.0 / 15

    private var scene = AmbientScene.idle
    private var shape = AmbientWaveView.shape(of: .idle)
    private var copies = 0
    private var isAnimating = false
    private var isDark = false
    private var phase = 40.0
    /// When the light of a new copy set off.
    private var lightStart: TimeInterval?
    private var lastFrame: TimeInterval = 0
    private var timer: Timer?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.contentsGravity = .topLeft
        layer?.actions = ["contents": NSNull()]
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        return nil
    }

    deinit {
        MainActor.assumeIsolated { timer?.invalidate() }
    }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {}
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func setFrameSize(_ newSize: NSSize) {
        let isNew = newSize != frame.size
        super.setFrameSize(newSize)
        if isNew { draw() }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        draw()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateTimer()
        draw()
    }

    func show(_ scene: AmbientScene, copies: Int, isAnimating: Bool, isDark: Bool) {
        if copies != self.copies {
            self.copies = copies
            if isAnimating { lightStart = CACurrentMediaTime() }
        }
        var isRedrawn = isDark != self.isDark
        if scene != self.scene {
            self.scene = scene
            if !isAnimating {
                // Without motion the wave takes its new shape at once.
                shape = Self.shape(of: scene)
                isRedrawn = true
            }
        }
        self.isDark = isDark
        self.isAnimating = isAnimating
        updateTimer()
        if isRedrawn { draw() }
    }

    private static func shape(of scene: AmbientScene) -> Shape {
        switch scene {
        case .idle, .newCopy: Shape(amplitude: 0.86, speed: 1, second: 0)
        case .searching: Shape(amplitude: 0.95, speed: 2.1, second: 0.75)
        case .tagSelected: Shape(amplitude: 0.62, speed: 1.35, second: 0)
        }
    }

    // MARK: - Frames

    private func updateTimer() {
        let isRunning = isAnimating && window != nil
        guard isRunning != (timer != nil) else { return }
        timer?.invalidate()
        timer = nil
        guard isRunning else { return }
        lastFrame = CACurrentMediaTime()
        let timer = Timer(timeInterval: Self.frameInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.advance() }
        }
        timer.tolerance = 0.008
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func advance() {
        // Scrolling cards need the main thread more.
        guard !CardTextSurfacePool.shared.isActivelyScrolling else {
            lastFrame = CACurrentMediaTime()
            return
        }
        let now = CACurrentMediaTime()
        let elapsed = min(0.2, now - lastFrame)
        lastFrame = now
        shape.move(to: Self.shape(of: scene), by: 1 - exp(-elapsed / 0.28))
        phase += elapsed * shape.speed
        draw()
    }

    private func draw() {
        guard bounds.width > 1, window != nil else { return }
        let scale = window?.backingScaleFactor ?? 2
        let pitch = max(1, Int((Self.pitch * scale).rounded()))
        let dot = max(1, Int((1.5 * scale).rounded()))
        let columns = Int(bounds.width * scale) / pitch
        let (width, height) = (columns * pitch, (Self.rows - 1) * pitch + dot)
        guard columns > 1, let space = CGColorSpace(name: CGColorSpace.sRGB), let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ), let pixels = context.data?.bindMemory(to: UInt32.self, capacity: width * height) else { return }

        AmbientWaveField.fill(
            pixels, columns: columns, rows: Self.rows, pitch: pitch, dot: dot, scale: Double(scale), isDark: isDark, phase: phase,
            amplitude: shape.amplitude, second: shape.second, light: lightPosition(width: Double(bounds.width))
        )
        guard let image = context.makeImage() else { return }
        layer?.contentsScale = scale
        layer?.contents = image
    }

    private func lightPosition(width: Double) -> Double? {
        guard let lightStart else { return nil }
        let progress = (CACurrentMediaTime() - lightStart) / 1.5
        guard progress < 1 else {
            self.lightStart = nil
            return nil
        }
        return -120 + (width + 240) * progress
    }
}
