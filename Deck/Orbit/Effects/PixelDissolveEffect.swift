// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SwiftUI

/// Pixel dissolve effect (Thanos snap style).
/// Breaks the view into particles that drift toward the black hole.
struct PixelDissolveModifier: ViewModifier {
    /// Dissolve progress (0 = intact, 1 = fully dissolved)
    let progress: Double

    /// Black hole direction (angle relative to the view center, radians)
    let blackHoleDirection: Double

    private var particleCount: Int { OrbitConfig.dissolveParticleCount }

    /// Random seed (keeps particle positions deterministic)
    @State private var particleSeeds: [ParticleSeed] = []

    struct ParticleSeed: Identifiable {
        let id: Int
        let startX: CGFloat
        let startY: CGFloat
        let angle: Double
        let speed: CGFloat
        let delay: Double
        let size: CGFloat
    }

    func body(content: Content) -> some View {
        content
            .opacity(progress < 0.1 ? 1 : max(0, 1 - progress * 1.2))
// Particles render in the background so they do not cover card content
            .background(
                GeometryReader { geo in
                    Canvas { context, size in
                        guard progress > 0.05 else { return }

                        for seed in particleSeeds {
                            let adjustedProgress = max(0, (progress - seed.delay) / (1 - seed.delay))
                            guard adjustedProgress > 0 else { continue }

                            let moveDistance = seed.speed * CGFloat(adjustedProgress) * 100
                            let currentX = seed.startX + cos(seed.angle) * moveDistance
                            let currentY = seed.startY + sin(seed.angle) * moveDistance

                            let alpha = max(0, 1 - adjustedProgress * 1.5)

                            let currentSize = seed.size * CGFloat(1 - adjustedProgress * 0.5)

                            let rect = CGRect(
                                x: currentX - currentSize / 2,
                                y: currentY - currentSize / 2,
                                width: currentSize,
                                height: currentSize
                            )

                            context.opacity = alpha
                            let particleColor = Color(red: 1.0, green: 0.75 + Double(seed.id % 10) * 0.02, blue: 0.3)
                            context.fill(
                                Path(ellipseIn: rect),
                                with: .color(particleColor.opacity(0.9))
                            )
                        }
                    }
                    .onAppear {
                        generateParticles(in: geo.size)
                    }
                }
            )
            .blur(radius: progress * 2)
    }

    private func generateParticles(in size: CGSize) {
        guard particleSeeds.isEmpty else { return }

        var seeds: [ParticleSeed] = []

        for i in 0 ..< particleCount {
            let startX = CGFloat.random(in: 0 ... size.width)
            let startY = CGFloat.random(in: 0 ... size.height)

            // Particles move toward the black hole (center) with some random offset
            let baseAngle = blackHoleDirection + Double.random(in: -0.5 ... 0.5)

            let speed = CGFloat.random(in: 0.5 ... 1.5)
            let delay = Double.random(in: 0 ... 0.3)
            let particleSize = CGFloat.random(in: 2 ... 6)

            seeds.append(ParticleSeed(
                id: i,
                startX: startX,
                startY: startY,
                angle: baseAngle,
                speed: speed,
                delay: delay,
                size: particleSize
            ))
        }

        particleSeeds = seeds
    }
}

extension View {
    /// - Parameters:
    ///   - progress: dissolve progress (0-1)
    ///   - blackHoleDirection: direction in radians
    func pixelDissolve(progress: Double, blackHoleDirection: Double = .pi / 2) -> some View {
        modifier(PixelDissolveModifier(progress: progress, blackHoleDirection: blackHoleDirection))
    }
}

#Preview {
    struct PreviewWrapper: View {
        @State private var progress: Double = 0

        var body: some View {
            VStack {
                RoundedRectangle(cornerRadius: 12)
                    .fill(Color.blue)
                    .frame(width: 100, height: 120)
                    .pixelDissolve(progress: progress)

                Slider(value: $progress, in: 0 ... 1)
                    .padding()

                Button("Animate") {
                    progress = 0
                    withAnimation(.easeInOut(duration: 0.8)) {
                        progress = 1
                    }
                }
            }
            .padding()
        }
    }

    return PreviewWrapper()
}
