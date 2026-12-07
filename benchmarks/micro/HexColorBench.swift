import AppKit
import Foundation
import SwiftUI

enum DeckFormatters {
    static func shortDateTime() -> DateFormatter { DateFormatter() }
    static func relativeDate() -> RelativeDateTimeFormatter { RelativeDateTimeFormatter() }
}

extension NSPasteboard.PasteboardType {
    static let flatRTFD = NSPasteboard.PasteboardType("com.apple.flat-rtfd")
}

func isHexColorRegex(_ text: String) -> Bool {
    let pattern = "^#([A-Fa-f0-9]{6}|[A-Fa-f0-9]{8}|[A-Fa-f0-9]{3})$"
    return text.range(of: pattern, options: .regularExpression) != nil
}

func percentile(_ values: [Double], _ p: Double) -> Double {
    let ordered = values.sorted()
    let rank = Double(ordered.count - 1) * p
    let low = Int(rank)
    let high = min(low + 1, ordered.count - 1)
    let weight = rank - Double(low)
    return ordered[low] * (1 - weight) + ordered[high] * weight
}

func makeHexCorpus() -> [String] {
    var texts: [String] = []
    texts.reserveCapacity(8000)
    let colors = ["#fff", "#FFF", "#ffffff", "#FFFFFFFF", "#abc", "#AbC12d", "#00ff00ff", "#123456"]
    for i in 0..<8000 {
        switch i % 10 {
        case 0: texts.append(colors[i % colors.count])
        case 1: texts.append("Deck clipboard note \(i) from Safari")
        case 2: texts.append("#gg0000")
        case 3: texts.append(" #" + colors[i % colors.count])
        case 4: texts.append(colors[i % colors.count] + " ")
        case 5: texts.append("#12")
        case 6: texts.append("剪贴板 #ffffff 颜色")
        case 7: texts.append("#abcd")
        case 8: texts.append("")
        default: texts.append(String(repeating: "a", count: (i % 40) + 1))
        }
    }
    texts.append("#café")
    texts.append("#fff\u{0301}")
    texts.append("\u{FF03}fff")
    texts.append("#\u{FF16}\u{FF16}\u{FF16}")
    return texts
}

@main
struct HexColorBenchMain {
    static func main() {
        let hex = makeHexCorpus()
        var mismatches = 0
        for text in hex where isHexColorRegex(text) != text.isHexColor {
            mismatches += 1
        }
        print("hex_items=\(hex.count) hex_mismatches=\(mismatches)")
        if mismatches != 0 { exit(1) }

        func time(_ body: () -> Int) -> [Double] {
            for _ in 0..<2 { _ = body() }
            var values: [Double] = []
            for _ in 0..<10 {
                let start = DispatchTime.now().uptimeNanoseconds
                if body() < 0 { print("sink") }
                let end = DispatchTime.now().uptimeNanoseconds
                values.append(Double(end - start) / 1_000_000.0)
            }
            return values
        }

        func report(_ name: String, _ values: [Double]) {
            let median = percentile(values, 0.5)
            let p95 = percentile(values, 0.95)
            let cpu = values.reduce(0, +)
            print("\(name) median_ms=\(String(format: "%.3f", median)) p95_ms=\(String(format: "%.3f", p95)) cpu_ms=\(String(format: "%.3f", cpu)) samples=\(values.map { String(format: "%.3f", $0) }.joined(separator: ","))")
        }

        report("hex_regex", time {
            var n = 0
            for text in hex where isHexColorRegex(text) { n += 1 }
            return n
        })
        report("hex_property", time {
            var n = 0
            for text in hex where text.isHexColor { n += 1 }
            return n
        })
    }
}
