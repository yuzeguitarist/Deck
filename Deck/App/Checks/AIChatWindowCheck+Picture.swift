// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#if DEBUG
import AppKit
import ScreenCaptureKit
import VideoToolbox

extension AIChatWindowCheck {
    /// What lies behind the window in a picture.
    enum Backdrop: String {
        /// A desktop full of text and colour, the hardest thing to stand in front of.
        case light, dark
        /// A white page and a grey desktop, where it shows whether the window has a light of its own.
        case white, grey

        var appearance: NSAppearance.Name { self == .dark ? .darkAqua : .aqua }

        private static let words = [
            "Quarterly report", "第三季度复盘", "Revenue grew 12%", "会议纪要", "Design review", "发布计划", "https://example.com/docs", "let window = NSWindow()",
            "待办事项", "Shipping notes", "用户反馈整理", "func layout()", "Invoice 2026-114", "旅行清单"
        ]

        func image(size: CGSize) -> CGImage? {
            let isDark = self == .dark
            let isPlain = self == .white || self == .grey
            let image = NSImage(size: size, flipped: true) { bounds in
                NSColor(white: isDark ? 0.09 : self == .grey ? 0.46 : 1, alpha: 1).setFill()
                bounds.fill()
                if isPlain { return true }
                let colors: [NSColor] = isDark
                    ? [.systemIndigo, .systemTeal, .systemOrange, .systemPink, NSColor(white: 0.2, alpha: 1)]
                    : [.systemYellow, .systemMint, .systemPink, .systemBlue, NSColor(white: 0.92, alpha: 1)]
                for index in 0..<14 {
                    let column = CGFloat(index % 4), row = CGFloat(index / 4)
                    colors[index % colors.count].withAlphaComponent(isDark ? 0.55 : 0.75).setFill()
                    NSBezierPath(
                        roundedRect: NSRect(x: 30 + column * 240 + row * 34, y: 24 + row * 190, width: 150 + row * 22, height: 108), xRadius: 14, yRadius: 14
                    ).fill()
                }
                let text: [NSAttributedString.Key: Any] = [
                    .font: NSFont.systemFont(ofSize: 14, weight: .medium), .foregroundColor: isDark ? NSColor(white: 0.92, alpha: 1) : NSColor.black
                ]
                for line in 0..<Int(bounds.height / 23) + 1 {
                    let words = (0..<9).map { Backdrop.words[(line * 5 + $0 * 3) % Backdrop.words.count] }.joined(separator: "   ")
                    (words as NSString).draw(at: NSPoint(x: CGFloat(line % 3) * -40, y: CGFloat(line) * 23), withAttributes: text)
                }
                return true
            }
            return image.cgImage(forProposedRect: nil, context: nil, hints: nil)
        }
    }

    /// A window, and those that hang on it, over a backdrop, as the screen would show them. They stay behind the desktop.
    static func picture(of window: NSWindow, over backdrop: Backdrop, to url: URL) async throws {
        let frame = (window.childWindows ?? []).reduce(window.frame) { $0.union($1.frame) }
        try await picture(of: window, in: frame, over: backdrop.image(size: frame.size), to: url)
    }

    /// A part of the screen with a window in it and an image behind that.
    static func picture(of window: NSWindow, in frame: CGRect, over image: CGImage?, to url: URL) async throws {
        let stage = try await Stage(around: frame, behind: window, image: image)
        defer { stage.close() }
        let configuration = stage.configuration(scale: 1)
        configuration.colorSpaceName = CGColorSpace.sRGB
        try write(try await stage.image(configuration), to: url)
    }

    /// What happens to a window while `action` runs and for `seconds` after it: a picture of every frame, half as large. The
    /// others are asked for again after the action, which may open some.
    static func film(
        of window: NSWindow, and others: () -> [NSWindow] = { [] }, in area: CGRect, over backdrop: Backdrop, for seconds: Double, to folder: URL, _ action: () throws -> Void
    ) async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let stage = try await Stage(around: area, behind: window, image: backdrop.image(size: area.size))
        defer { stage.close() }
        let configuration = stage.configuration(scale: 0.5)
        configuration.colorSpaceName = CGColorSpace.sRGB
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 120)
        configuration.queueDepth = 8
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        let frames = Frames()
        let stream = SCStream(filter: try await stage.filter(and: others()), configuration: configuration, delegate: nil)
        try stream.addStreamOutput(frames, type: .screen, sampleHandlerQueue: frames.queue)
        try await stream.startCapture()
        try await Task.sleep(for: .milliseconds(300))
        let start = CMClockGetTime(CMClockGetHostTimeClock()).seconds
        try action()
        try await Task.sleep(for: .milliseconds(40))
        if !others().isEmpty { try await stream.updateContentFilter(try await stage.filter(and: others())) }
        try await Task.sleep(for: .seconds(seconds))
        try await stream.stopCapture()
        for (time, image) in frames.queue.sync(execute: { frames.images }) where time > start - 0.02 {
            try write(image, to: folder.appendingPathComponent(String(format: "%04d.png", max(0, Int((time - start) * 1_000)))))
        }
    }

    /// How light the lightest point of a window is over a white page, where 1 is white. Displays with high dynamic range
    /// show more than that, and a picture does not. Nil where the display cannot.
    static func brightness(of window: NSWindow) async throws -> Float? {
        guard #available(macOS 15.0, *), let screen = window.screen, screen.maximumPotentialExtendedDynamicRangeColorComponentValue > 1 else { return nil }
        let stage = try await Stage(around: window.frame, behind: window, image: Backdrop.white.image(size: window.frame.size))
        defer { stage.close() }
        try await Task.sleep(for: .milliseconds(500))
        let configuration = stage.configuration(scale: 1, over: SCStreamConfiguration(preset: .captureHDRScreenshotLocalDisplay))
        let image = try await stage.image(configuration)
        var values = [Float](repeating: 0, count: image.width * image.height * 4)
        let context = CGContext(
            data: &values, width: image.width, height: image.height, bitsPerComponent: 32, bytesPerRow: image.width * 16,
            space: CGColorSpace(name: CGColorSpace.extendedLinearSRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.floatComponents.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        )
        context?.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return values.max()
    }

    private static func write(_ image: CGImage, to url: URL) throws {
        guard let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { throw Failure(description: "no picture of the chat window") }
        try data.write(to: url)
    }

    /// A backdrop right behind a window, and what recording the two needs. Windows of this app can be recorded without the
    /// permission for the screen.
    private struct Stage {
        private let frame: CGRect
        private let screen: NSScreen
        private let back: NSWindow
        private let window: NSWindow

        init(around frame: CGRect, behind window: NSWindow, image: CGImage?) async throws {
            guard let screen = window.screen else { throw Failure(description: "the chat window is on no screen") }
            self.frame = frame
            self.screen = screen
            self.window = window
            back = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
            back.isReleasedWhenClosed = false
            back.level = NSWindow.Level(rawValue: window.level.rawValue - 1)
            back.collectionBehavior = window.collectionBehavior
            let view = NSView(frame: CGRect(origin: .zero, size: frame.size))
            view.wantsLayer = true
            view.layer?.contents = image
            back.contentView = view
            back.orderFrontRegardless()
            try await Task.sleep(for: .milliseconds(120))
        }

        func close() {
            back.close()
        }

        /// Tries again for a while: when the person goes to another space or app, there is nothing to take a picture of.
        func image(_ configuration: SCStreamConfiguration) async throws -> CGImage {
            for _ in 1..<20 {
                if let image = try? await SCScreenshotManager.captureImage(contentFilter: try await filter(), configuration: configuration) { return image }
                try await Task.sleep(for: .milliseconds(500))
            }
            return try await SCScreenshotManager.captureImage(contentFilter: try await filter(), configuration: configuration)
        }

        func filter(and others: [NSWindow] = []) async throws -> SCContentFilter {
            guard #available(macOS 14.4, *) else { throw Failure(description: "pictures need macOS 14.4") }
            let content = try await SCShareableContent.currentProcess
            let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
            guard let display = content.displays.first(where: { $0.displayID == number }) else { throw Failure(description: "the screen cannot be recorded") }
            let numbers = Set(([window, back] + (window.childWindows ?? []) + others).map { CGWindowID($0.windowNumber) })
            return SCContentFilter(display: display, including: content.windows.filter { numbers.contains($0.windowID) })
        }

        func configuration(scale: CGFloat, over configuration: SCStreamConfiguration = SCStreamConfiguration()) -> SCStreamConfiguration {
            configuration.sourceRect = CGRect(x: frame.minX - screen.frame.minX, y: screen.frame.maxY - frame.maxY, width: frame.width, height: frame.height)
            configuration.width = Int(frame.width * screen.backingScaleFactor * scale)
            configuration.height = Int(frame.height * screen.backingScaleFactor * scale)
            configuration.showsCursor = false
            return configuration
        }
    }

    private nonisolated final class Frames: NSObject, SCStreamOutput, @unchecked Sendable {
        let queue = DispatchQueue(label: "deck.chat.film")
        private(set) var images: [(Double, CGImage)] = []

        func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
            var image: CGImage?
            guard let buffer = sample.imageBuffer, VTCreateCGImageFromCVPixelBuffer(buffer, options: nil, imageOut: &image) == noErr, let image,
                  let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let copy = CGContext(
                    data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                    bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
                  ) else { return }
            // The stream has few buffers and needs them back.
            copy.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            if let kept = copy.makeImage() { images.append((sample.presentationTimeStamp.seconds, kept)) }
        }
    }
}
#endif
