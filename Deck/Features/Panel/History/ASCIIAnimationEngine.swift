// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

enum ASCIIAnimationScene {
    case idle           // Default: wave rows
    case empty          // Empty clipboard: slow checkerboard flash
    case newCopy        // New copy: sparkle
    case searching      // Searching: helix
    case tagSelected    // Tag selected: fast checkerboard flash
    case dataRich       // Data-rich: helix + checkerboard
}

// MARK: - Animation Engine

/// ASCII animation engine: pure functions mapping scene + tick + dynamic width to a single-line string.
struct ASCIIAnimationEngine {
    // Uses the finer braille frame style from unicode-animations,
    // tiled across the current window width as one ambient bar.
    private static let waveRowsFrames: [String] = [
        "⠖⠉⠉⠑",
        "⡠⠖⠉⠉",
        "⣠⡠⠖⠉",
        "⣄⣠⡠⠖",
        "⠢⣄⣠⡠",
        "⠙⠢⣄⣠",
        "⠉⠙⠢⣄",
        "⠊⠉⠙⠢",
        "⠜⠊⠉⠙",
        "⡤⠜⠊⠉",
        "⣀⡤⠜⠊",
        "⢤⣀⡤⠜",
        "⠣⢤⣀⡤",
        "⠑⠣⢤⣀",
        "⠉⠑⠣⢤",
        "⠋⠉⠑⠣"
    ]

    private static let helixFrames: [String] = [
        "⢌⣉⢎⣉",
        "⣉⡱⣉⡱",
        "⣉⢎⣉⢎",
        "⡱⣉⡱⣉",
        "⢎⣉⢎⣉",
        "⣉⡱⣉⡱",
        "⣉⢎⣉⢎",
        "⡱⣉⡱⣉",
        "⢎⣉⢎⣉",
        "⣉⡱⣉⡱",
        "⣉⢎⣉⢎",
        "⡱⣉⡱⣉",
        "⢎⣉⢎⣉",
        "⣉⡱⣉⡱",
        "⣉⢎⣉⢎",
        "⡱⣉⡱⣉"
    ]

    private static let sparkleFrames: [String] = [
        "⡡⠊⢔⠡",
        "⠊⡰⡡⡘",
        "⢔⢅⠈⢢",
        "⡁⢂⠆⡍",
        "⢔⠨⢑⢐",
        "⠨⡑⡠⠊"
    ]

    private static let checkerboardFrames: [String] = [
        "⢕⢕⢕",
        "⡪⡪⡪",
        "⢊⠔⡡",
        "⡡⢊⠔"
    ]

    private static func frameIndex(_ rawValue: Int, in frames: [String]) -> Int {
        guard !frames.isEmpty else { return 0 }
        let normalized = rawValue % frames.count
        return normalized >= 0 ? normalized : normalized + frames.count
    }

    private static func lineByClamping(_ line: String, to width: Int) -> String {
        if line.count == width { return line }
        if line.count > width {
            return String(line.prefix(width))
        }
        return line + String(repeating: " ", count: width - line.count)
    }

    private static func tiledPatternLine(
        frames: [String],
        tick: Int,
        width: Int,
        speedDivisor: Int,
        phaseStride: Int
    ) -> String {
        let w = max(width, 20)
        guard !frames.isEmpty else { return String(repeating: " ", count: w) }

        let effectiveSpeed = max(speedDivisor, 1)
        let effectivePhase = max(phaseStride, 1)
        let tileWidth = max(frames[0].count, 1)
        let tileCount = max((w / tileWidth) + 3, 1)
        let baseIndex = tick / effectiveSpeed

        var line = String()
        line.reserveCapacity(tileCount * tileWidth)

        for tile in 0..<tileCount {
            let idx = frameIndex(baseIndex + tile * effectivePhase, in: frames)
            line += frames[idx]
        }

        return lineByClamping(line, to: w)
    }

    private static func alternatingPatternLine(
        primaryFrames: [String],
        secondaryFrames: [String],
        tick: Int,
        width: Int,
        primarySpeedDivisor: Int,
        secondarySpeedDivisor: Int
    ) -> String {
        let w = max(width, 20)

        guard !primaryFrames.isEmpty else {
            return tiledPatternLine(
                frames: secondaryFrames,
                tick: tick,
                width: w,
                speedDivisor: secondarySpeedDivisor,
                phaseStride: 1
            )
        }

        guard !secondaryFrames.isEmpty else {
            return tiledPatternLine(
                frames: primaryFrames,
                tick: tick,
                width: w,
                speedDivisor: primarySpeedDivisor,
                phaseStride: 1
            )
        }

        let primaryBase = tick / max(primarySpeedDivisor, 1)
        let secondaryBase = tick / max(secondarySpeedDivisor, 1)

        var line = String()
        line.reserveCapacity(w + max(primaryFrames[0].count, secondaryFrames[0].count))

        var tile = 0
        while line.count < w {
            if tile.isMultiple(of: 2) {
                let idx = frameIndex(primaryBase + tile, in: primaryFrames)
                line += primaryFrames[idx]
            } else {
                let idx = frameIndex(secondaryBase + tile, in: secondaryFrames)
                line += secondaryFrames[idx]
            }
            tile += 1
        }

        return lineByClamping(line, to: w)
    }

    // MARK: Idle — flowing wave rows

    static func renderIdle(tick: Int, width: Int) -> String {
        tiledPatternLine(
            frames: waveRowsFrames,
            tick: tick,
            width: width,
            speedDivisor: 6,
            phaseStride: 2
        )
    }

    // MARK: Empty — slow checker pulse

    static func renderEmpty(tick: Int, width: Int) -> String {
        tiledPatternLine(
            frames: checkerboardFrames,
            tick: tick,
            width: width,
            speedDivisor: 15,
            phaseStride: 1
        )
    }

    // MARK: New Copy — sparkle burst

    static func renderNewCopy(tick: Int, width: Int) -> String {
        tiledPatternLine(
            frames: sparkleFrames,
            tick: tick,
            width: width,
            speedDivisor: 8,
            phaseStride: 2
        )
    }

    // MARK: Searching — helix drift

    static func renderSearching(tick: Int, width: Int) -> String {
        tiledPatternLine(
            frames: helixFrames,
            tick: tick,
            width: width,
            speedDivisor: 5,
            phaseStride: 1
        )
    }

    // MARK: Tag Selected — checkerboard shimmer

    static func renderTagSelected(tick: Int, width: Int) -> String {
        tiledPatternLine(
            frames: checkerboardFrames,
            tick: tick,
            width: width,
            speedDivisor: 10,
            phaseStride: 2
        )
    }

    // MARK: Data Rich — helix + checker hybrid

    static func renderDataRich(tick: Int, width: Int) -> String {
        alternatingPatternLine(
            primaryFrames: helixFrames,
            secondaryFrames: checkerboardFrames,
            tick: tick,
            width: width,
            primarySpeedDivisor: 5,
            secondarySpeedDivisor: 12
        )
    }

    static func render(scene: ASCIIAnimationScene, tick: Int, width: Int) -> String {
        let w = max(width, 20)
        switch scene {
        case .idle:        return renderIdle(tick: tick, width: w)
        case .empty:       return renderEmpty(tick: tick, width: w)
        case .newCopy:     return renderNewCopy(tick: tick, width: w)
        case .searching:   return renderSearching(tick: tick, width: w)
        case .tagSelected: return renderTagSelected(tick: tick, width: w)
        case .dataRich:    return renderDataRich(tick: tick, width: w)
        }
    }

    /// Per-character wipe transition: new scene on the left, old scene on the right.
    static func renderTransition(
        oldScene: ASCIIAnimationScene,
        newScene: ASCIIAnimationScene,
        tick: Int,
        width: Int,
        progress: CGFloat  // 0.0 → 1.0
    ) -> String {
        let w = max(width, 20)
        let oldStr = render(scene: oldScene, tick: tick, width: w)
        let newStr = render(scene: newScene, tick: tick, width: w)
        let cutoff = Int(CGFloat(w) * min(max(progress, 0), 1))
        var oldIndex = oldStr.startIndex
        var newIndex = newStr.startIndex
        var result = String()
        result.reserveCapacity(w)
        for i in 0..<w {
            result.append(i < cutoff ? newStr[newIndex] : oldStr[oldIndex])
            oldIndex = oldStr.index(after: oldIndex)
            newIndex = newStr.index(after: newIndex)
        }
        return result
    }
}
