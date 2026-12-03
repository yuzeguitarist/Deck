// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

struct BlackHoleView: View {
    let isVisible: Bool

    @State private var rotationAngle: Double = 0

    @State private var pulseScale: CGFloat = 1.0

    private var size: CGFloat { OrbitConfig.blackHoleSize * 1.5 }

    var body: some View {
        ZStack {
            // Black hole image, with a fallback if the resource is missing
            if let image = loadTextureImage() {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: size * 1.5, height: size * 1.5)
                    .rotationEffect(.degrees(rotationAngle))
                    .scaleEffect(pulseScale)
                    .shadow(color: Color.orange.opacity(0.3), radius: 30, x: 0, y: 0)
            } else {
                Circle()
                    .fill(Color.black.opacity(0.85))
                    .frame(width: size, height: size)
            }
        }
        .opacity(isVisible ? 1 : 0)
        .scaleEffect(isVisible ? 1 : 0.1)
        .animation(.spring(response: 0.5, dampingFraction: 0.7), value: isVisible)
        .onAppear {
            startAnimations()
        }
        .onChange(of: isVisible) { _, newValue in
            if newValue {
                startAnimations()
            }
        }
    }

    private func startAnimations() {
        withAnimation(.linear(duration: 20).repeatForever(autoreverses: false)) {
            rotationAngle = 360
        }

        withAnimation(.easeInOut(duration: 3).repeatForever(autoreverses: true)) {
            pulseScale = 1.05
        }
    }

    private func loadTextureImage() -> NSImage? {
        if let url = Bundle.main.url(
            forResource: "black_hole_texture",
            withExtension: "png",
            subdirectory: "Orbit"
        ) {
            return NSImage(contentsOf: url)
        }
        if let url = Bundle.main.url(forResource: "black_hole_texture", withExtension: "png") {
            return NSImage(contentsOf: url)
        }
        if let image = NSImage(named: "black_hole_texture") {
            return image
        }
        return nil
    }
}


#Preview {
    ZStack {
        Color.black
        BlackHoleView(isVisible: true)
    }
    .frame(width: 400, height: 400)
}
