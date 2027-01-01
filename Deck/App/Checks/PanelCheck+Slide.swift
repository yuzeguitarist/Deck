// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#if DEBUG
import AppKit

extension PanelCheck {
    /// The share of its way that the panel has before it: as this process has it, and as the window server shows it.
    private struct Place {
        let time: CFTimeInterval
        let left: CGFloat
        let shown: CGFloat
    }

    private typealias CreateImage = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?

    /// The panel comes and goes in one movement that the eye can follow, also when it turns around on its way.
    static func slide() async throws {
        guard let window = panel.window, let layer = panel.viewController.view.subviews.first?.layer,
              let symbol = dlsym(dlopen(nil, RTLD_NOW), "CGWindowListCreateImage") else {
            throw Failure(description: "no panel, or no pictures of it")
        }
        let create = unsafeBitCast(symbol, to: CreateImage.self)
        expect(window.animationBehavior == .none, "the system moves the panel as well")

        func place() -> Place {
            // What has not been handed over yet is on no screen.
            CATransaction.flush()
            let now = (layer.presentation() ?? layer).transform
            let left = hypot(now.m41 / window.frame.width, now.m42 / window.frame.height)
            return Place(time: CACurrentMediaTime(), left: left, shown: shownWay(of: window, create))
        }
        /// Where the panel is from `action` until it has arrived or is gone.
        func film(_ action: () -> Void) async throws -> [Place] {
            action()
            var places = [place()]
            let end = CACurrentMediaTime() + 5
            while CACurrentMediaTime() < end, panel.viewController.isPresented ? places.last?.shown != 0 : window.isVisible {
                try await settle(4)
                places.append(place())
            }
            return places
        }

        for layout in [LayoutMode.horizontal, .vertical] {
            // A closed panel soon gives up its content and its size, and opens in another way then.
            panel.setPresented(false, animated: false)
            try await settle(900)
            viewModel.layoutMode = layout
            var films = ["opening": try await film { panel.setPresented(true, animated: true) }]
            let again = try await film { panel.setPresented(true, animated: true) }
            expect(again.last?.shown == 0, "\(layout): asking for an open panel moves it away")
            films["coming back"] = try await film {
                panel.setPresented(false, animated: true)
                panel.toggleWindow()
            }
            films["closing"] = try await film { panel.setPresented(false, animated: true) }
            films["turning around"] = try await film {
                panel.setPresented(true, animated: true)
                panel.toggleWindow()
            }
            expect(!window.isVisible, "\(layout): a panel that was closed on its way in stays")
            for (name, places) in films {
                let leap = leap(in: places)
                expect(leap > 0 && leap < 0.25, "\(layout), \(name): the panel leaps over \(Int(leap * 100)) % of its way")
                if let stray = stray(in: places) {
                    expect(false, "\(layout), \(name): \(Int(stray.left * 100)) % of the way are left, and the screen shows \(Int(stray.shown * 100)) %")
                }
            }
        }
    }

    /// Looks for the edge of the panel in a picture of its window, along a line through the middle.
    private static func shownWay(of window: NSWindow, _ create: CreateImage) -> CGFloat {
        let frame = window.frame
        let top = (NSScreen.screens.first?.frame.maxY ?? 0) - frame.maxY
        let line = viewModel.layoutMode == .vertical
            ? CGRect(x: frame.minX, y: top + frame.height / 2, width: frame.width, height: 1)
            : CGRect(x: frame.midX, y: top, width: 1, height: frame.height)
        // This window only, without its shadow, a pixel for each point. There is no picture of a window that is gone.
        guard let image = create(line, 1 << 3, UInt32(window.windowNumber), 1 << 0 | 1 << 4)?.takeRetainedValue() else { return 1 }
        let count = image.width * image.height
        var alpha = [UInt8](repeating: 0, count: count)
        let context = CGContext(
            data: &alpha, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue
        )
        context?.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return CGFloat(alpha.firstIndex { $0 > 250 } ?? count) / CGFloat(count)
    }

    /// The largest share of the way that passes between two frames of a display with 60 of them in a second.
    private static func leap(in places: [Place]) -> CGFloat {
        places.indices.reduce(0) { largest, index in
            let from = places[index]
            guard let to = places[index...].first(where: { $0.time - from.time >= 1 / 60 }) else { return largest }
            return max(largest, abs(to.left - from.left) / CGFloat((to.time - from.time) * 60))
        }
    }

    /// A picture that shows the panel where it was neither in the last quarter of a second nor while the picture was taken.
    private static func stray(in places: [Place]) -> Place? {
        places.indices.first { index in
            let ways = places[...min(index + 1, places.count - 1)].filter { $0.time > places[index].time - 0.25 }.map { min($0.left, 1) }
            return places[index].shown < (ways.min() ?? 0) - 0.02 || places[index].shown > (ways.max() ?? 1) + 0.02
        }.map { places[$0] }
    }
}
#endif
