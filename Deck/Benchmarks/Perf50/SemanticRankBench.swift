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

struct AppLogger {
    func info(_ message: @autoclosure () -> String, file: StaticString = #fileID, function: StaticString = #function, line: UInt = #line) {}
    func warn(_ message: @autoclosure () -> String, file: StaticString = #fileID, function: StaticString = #function, line: UInt = #line) {}
    func debug(_ message: @autoclosure () -> String, file: StaticString = #fileID, function: StaticString = #function, line: UInt = #line) {}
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

@main
struct SemanticRankBenchMain {
    static func main() async {
        let service = SemanticSearchService.shared
        let query = SemanticSearchService.normalizedSemanticText("deck clipboard search")
        guard let queryVector = await service.queryVector(for: query) else {
            print("embedding_unavailable")
            exit(1)
        }
        let dim = queryVector.count
        var texts: [String] = []
        var precomputed: [Int64: [Float]] = [:]
        var textBytes = 0
        for i in 0..<800 {
            let text = "Deck clipboard semantic row \(i) " + String(repeating: "alpha beta ", count: 12)
            textBytes += text.utf8.count
            texts.append(text)
            var vector = queryVector
            vector[i % dim] += Float(800 - i) * 0.01
            precomputed[Int64(i + 1)] = vector
        }
        let cached = precomputed
        func once() async -> String {
            let candidates = texts.enumerated().map { index, text in
                SemanticSearchService.RankCandidate(
                    id: Int64(index + 1), timestamp: 0,
                    normalizedText: SemanticSearchService.normalizedSemanticText(text)
                )
            }
            let ranked = await service.rank(
                normalizedQuery: query, queryVector: queryVector, candidates: candidates, limit: 50,
                loadEmbeddings: { hashes in
                    precondition(hashes.count == cached.count)
                    return cached
                },
                isCurrent: { true },
                storeEmbedding: { _, _, _ in preconditionFailure("fixture embedding was not loaded") }
            )
            return ranked.map { "id-\($0 - 1)" }.joined(separator: ",")
        }
        var sink = ""
        for _ in 0..<2 { sink = await once() }
        var samples: [Double] = []
        for _ in 0..<10 {
            let start = DispatchTime.now().uptimeNanoseconds
            sink = await once()
            let end = DispatchTime.now().uptimeNanoseconds
            samples.append(Double(end - start) / 1_000_000)
        }
        let digest = SHA256.hash(data: Data(sink.utf8))
        let hash = digest.map { String(format: "%02x", $0) }.joined()
        print("dim=\(dim)")
        print("items=\(texts.count)")
        print("text_bytes=\(textBytes)")
        print("order_sha256=\(hash)")
        print("order=\(sink)")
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
