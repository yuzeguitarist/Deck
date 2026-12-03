import AppKit
import CryptoKit
import Foundation
import SwiftUI

enum DeckFormatters {
    static func shortDateTime() -> DateFormatter { DateFormatter() }
    static func relativeDate() -> RelativeDateTimeFormatter { RelativeDateTimeFormatter() }
}

extension NSPasteboard.PasteboardType {
    static let flatRTFD = NSPasteboard.PasteboardType("com.apple.flat-rtfd")
}

enum Const {
    nonisolated static let maxSemanticTextLength: Int = 512
}

final class ClipboardItem {
    let timestamp: Int64 = 0
    var searchText: String = ""
    var displayTitle: String?
    var appName: String = ""
    var id: Int64?
    var uniqueId: String = ""
}

struct AppLogger {
    func info(
        _ message: @autoclosure () -> String,
        file: StaticString = #fileID,
        function: StaticString = #function,
        line: UInt = #line
    ) {}
    func warn(
        _ message: @autoclosure () -> String,
        file: StaticString = #fileID,
        function: StaticString = #function,
        line: UInt = #line
    ) {}
}

let log = AppLogger()

func percentile(_ values: [Double], _ p: Double) -> Double {
    let ordered = values.sorted()
    let rank = Double(ordered.count - 1) * p
    let low = Int(rank)
    let high = min(low + 1, ordered.count - 1)
    let weight = rank - Double(low)
    return ordered[low] * (1 - weight) + ordered[high] * weight
}

func makeTexts() -> [String] {
    var texts: [String] = []
    texts.reserveCapacity(3000)
    for i in 0..<3000 {
        switch i % 5 {
        case 0:
            texts.append("  Deck   Search   CAFÉ  \(i)  ")
        case 1:
            texts.append("剪贴板 语义 搜索 第 \(i) 条")
        case 2:
            texts.append("HTTPS://Example.COM/Deck/\(i)?q=SQL")
        case 3:
            texts.append(String(repeating: "Alpha Beta \(i) ", count: 12))
        default:
            texts.append("\u{3000}fullwidth \(i)\tTAB")
        }
    }
    return texts
}

@main
struct LexicalBenchMain {
    static func main() {
        let service = SemanticSearchService.shared
        let texts = makeTexts()
        let queries = ["deck search", "CAFÉ", "剪贴板", "https://example.com/deck", "alpha beta"]
        var lines: [String] = []
        lines.reserveCapacity(texts.count * queries.count)
        for query in queries {
            let key = service.lexicalMatchKey(for: query)
            for text in texts {
                let strength = service.lexicalMatchStrength(
                    queryKey: key,
                    rawQuery: query,
                    text: text,
                    title: text,
                    appName: "Safari"
                )
                lines.append("\(key)\t\(strength)\t\(service.lexicalMatchKey(for: text))")
            }
        }
        let digest = SHA256.hash(data: Data(lines.joined(separator: "\n").utf8))
        let hash = digest.map { String(format: "%02x", $0) }.joined()
        print("lexical_sha256=\(hash)")
        print("rows=\(lines.count)")
        print("text_bytes=\(texts.reduce(0) { $0 + $1.utf8.count })")

        func once() -> Int {
            var n = 0
            for query in queries {
                let key = service.lexicalMatchKey(for: query)
                for text in texts {
                    n += service.lexicalMatchStrength(
                        queryKey: key,
                        rawQuery: query,
                        text: text,
                        title: text,
                        appName: "Safari"
                    )
                }
            }
            return n
        }

        var sink = 0
        for _ in 0..<2 { sink = once() }
        var samples: [Double] = []
        for _ in 0..<10 {
            let start = DispatchTime.now().uptimeNanoseconds
            sink = once()
            let end = DispatchTime.now().uptimeNanoseconds
            samples.append(Double(end - start) / 1_000_000.0)
        }
        print("sink=\(sink)")
        print("median_ms=\(percentile(samples, 0.5))")
        print("p95_ms=\(percentile(samples, 0.95))")
        print("samples_ms=\(samples.map { String(format: "%.3f", $0) }.joined(separator: ","))")
    }
}

/// Stand-in for the database manager the semantic service notifies.
final class DeckSQLManager: @unchecked Sendable {
    nonisolated static let shared = DeckSQLManager()
    nonisolated func resumeDeferredSemanticEmbeddings() {}
}
