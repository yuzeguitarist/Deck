// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import SpriteKit
import SwiftUI

struct ConfettiRibbonView: View {
    let token: UUID

    var body: some View {
        GeometryReader { proxy in
            SpriteView(scene: ConfettiRibbonScene(size: proxy.size), options: [.allowsTransparency])
                .id(token)
                .ignoresSafeArea()
        }
    }
}

final class ConfettiRibbonScene: SKScene {
    private var hasEmitted = false

    override init(size: CGSize) {
        super.init(size: size)
        scaleMode = .resizeFill
        backgroundColor = .clear
    }

    required init?(coder aDecoder: NSCoder) {
        super.init(coder: aDecoder)
        scaleMode = .resizeFill
        backgroundColor = .clear
    }

    override func didMove(to view: SKView) {
        super.didMove(to: view)
        physicsWorld.gravity = CGVector(dx: 0, dy: -7.5)
        physicsBody = SKPhysicsBody(edgeLoopFrom: frame)

        guard !hasEmitted else { return }
        hasEmitted = true
        emitBurst()
    }

    override func didChangeSize(_ oldSize: CGSize) {
        super.didChangeSize(oldSize)
        physicsBody = SKPhysicsBody(edgeLoopFrom: frame)
    }

    private func emitBurst() {
        let count = ribbonCount()
        for _ in 0..<count {
            spawnRibbon()
        }
    }

    private func ribbonCount() -> Int {
        let base = Int(size.width / 4)
        return min(max(base, 120), 200)
    }

    private func spawnRibbon() {
        let length = CGFloat.random(in: 80...150)
        let thickness = CGFloat.random(in: 4...7)
        let amplitude = CGFloat.random(in: 6...14)
        let segments = 6

        let path = CGMutablePath()
        path.move(to: .zero)
        for index in 1...segments {
            let progress = CGFloat(index) / CGFloat(segments)
            let x = length * progress
            let y = (index % 2 == 0 ? amplitude : -amplitude)
            let control = CGPoint(x: x - (length / CGFloat(segments)) * 0.5, y: y * 1.6)
            path.addQuadCurve(to: CGPoint(x: x, y: y), control: control)
        }

        let ribbon = SKShapeNode(path: path)
        ribbon.lineWidth = thickness
        ribbon.lineCap = .round
        ribbon.strokeColor = randomColor()
        ribbon.alpha = 0.95

        ribbon.position = CGPoint(
            x: CGFloat.random(in: size.width * 0.05...size.width * 0.95),
            y: CGFloat.random(in: size.height * 0.35...size.height * 0.55)
        )
        ribbon.zRotation = CGFloat.random(in: -0.6...0.6)

        let bodySize = CGSize(width: length, height: thickness * 1.2)
        ribbon.physicsBody = SKPhysicsBody(rectangleOf: bodySize)
        ribbon.physicsBody?.linearDamping = 0.5
        ribbon.physicsBody?.angularDamping = 0.3
        ribbon.physicsBody?.restitution = 0.3
        ribbon.physicsBody?.friction = 0.2
        ribbon.physicsBody?.allowsRotation = true

        let dx = CGFloat.random(in: -180...180)
        let dy = CGFloat.random(in: 750...1200)
        ribbon.physicsBody?.velocity = CGVector(dx: dx, dy: dy)
        ribbon.physicsBody?.angularVelocity = CGFloat.random(in: -3.5...3.5)

        let fadeOut = SKAction.fadeOut(withDuration: 0.7)
        let wait = SKAction.wait(forDuration: 2.6)
        let remove = SKAction.removeFromParent()
        ribbon.run(.sequence([wait, fadeOut, remove]))

        addChild(ribbon)
    }

    private func randomColor() -> SKColor {
        let palette: [SKColor] = [
            SKColor(calibratedRed: 0.98, green: 0.37, blue: 0.38, alpha: 1),
            SKColor(calibratedRed: 0.99, green: 0.62, blue: 0.26, alpha: 1),
            SKColor(calibratedRed: 0.99, green: 0.85, blue: 0.31, alpha: 1),
            SKColor(calibratedRed: 0.45, green: 0.86, blue: 0.56, alpha: 1),
            SKColor(calibratedRed: 0.33, green: 0.74, blue: 0.98, alpha: 1),
            SKColor(calibratedRed: 0.57, green: 0.42, blue: 0.92, alpha: 1),
            SKColor(calibratedRed: 0.94, green: 0.45, blue: 0.90, alpha: 1)
        ]
        return palette.randomElement() ?? .systemPink
    }
}
