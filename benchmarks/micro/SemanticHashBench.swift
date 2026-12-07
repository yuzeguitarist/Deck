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
    var searchText = ""
    var displayTitle: String?
    var appName = ""
    var id: Int64?
    var uniqueId = ""
}

struct AppLogger {
    func info(_ message: @autoclosure () -> String, file: StaticString = #fileID, function: StaticString = #function, line: UInt = #line) {}
    func warn(_ message: @autoclosure () -> String, file: StaticString = #fileID, function: StaticString = #function, line: UInt = #line) {}
}

let log = AppLogger()

func legacySemanticHash(_ text: String) -> String {
    let data = Data("\(SemanticSearchService.embeddingModelVersion):\(text)".utf8)
    let hash = SHA256.hash(data: data)
    return hash.compactMap { String(format: "%02x", $0) }.joined()
}

func percentile(_ values: [Double], _ p: Double) -> Double {
    let ordered = values.sorted()
    let rank = Double(ordered.count - 1) * p
    let low = Int(rank)
    let high = min(low + 1, ordered.count - 1)
    let weight = rank - Double(low)
    return ordered[low] * (1 - weight) + ordered[high] * weight
}

@main
struct SemanticHashBenchMain {
    static func main() {
        var texts = ["", "a", "剪贴板", "Deck semantic hash"]
        for i in 0..<1500 {
            texts.append(String(repeating: "semantic clipboard \(i) 语义 ", count: 8))
        }
        var mismatches = 0
        var outputBytes = 0
        for text in texts {
            let old = legacySemanticHash(text)
            let new = SemanticSearchService.semanticTextHash(normalizedText: text)
            outputBytes += new.utf8.count
            if old != new { mismatches += 1 }
        }
        print("texts=\(texts.count)")
        print("text_bytes=\(texts.reduce(0) { $0 + $1.utf8.count })")
        print("output_bytes=\(outputBytes)")
        print("mismatches=\(mismatches)")
        if mismatches != 0 { exit(1) }

        func time(_ body: () -> Int) -> [Double] {
            for _ in 0..<2 { _ = body() }
            var samples: [Double] = []
            for _ in 0..<10 {
                let start = DispatchTime.now().uptimeNanoseconds
                _ = body()
                let end = DispatchTime.now().uptimeNanoseconds
                samples.append(Double(end - start) / 1_000_000.0)
            }
            return samples
        }
        let base = time {
            var n = 0
            for text in texts { n += legacySemanticHash(text).utf8.count }
            return n
        }
        let opt = time {
            var n = 0
            for text in texts { n += SemanticSearchService.semanticTextHash(normalizedText: text).utf8.count }
            return n
        }
        print("baseline_median_ms=\(percentile(base, 0.5))")
        print("baseline_p95_ms=\(percentile(base, 0.95))")
        print("baseline_samples_ms=\(base.map { String(format: "%.3f", $0) }.joined(separator: ","))")
        print("optimized_median_ms=\(percentile(opt, 0.5))")
        print("optimized_p95_ms=\(percentile(opt, 0.95))")
        print("optimized_samples_ms=\(opt.map { String(format: "%.3f", $0) }.joined(separator: ","))")
        print("baseline_cpu_ms=\(base.reduce(0, +))")
        print("optimized_cpu_ms=\(opt.reduce(0, +))")
    }
}

/// Stand-in for the database manager the semantic service notifies.
final class DeckSQLManager: @unchecked Sendable {
    nonisolated static let shared = DeckSQLManager()
    nonisolated func resumeDeferredSemanticEmbeddings() {}
}
