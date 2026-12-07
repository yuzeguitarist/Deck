import AppKit
import CryptoKit
import Foundation

final class ClipboardItem {
    var searchableText = ""
    var uniqueId = ""
    var timestamp: Int64 = 0
    var id: Int64?
}

enum DeckUserDefaults {
    static var securityModeEnabled: Bool { false }
}

final class RegexCache {
    static let shared = RegexCache()
    func regex(for pattern: String) -> NSRegularExpression? { try? NSRegularExpression(pattern: pattern) }
}

func legacy(_ query: String, _ text: String) -> Bool {
    guard !text.isEmpty else { return false }
    let options: NSString.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
    return (text as NSString).range(of: query, options: options).location != NSNotFound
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
struct ExactAsciiBenchMain {
    static func main() {
        precondition(SearchService.asciiCaseInsensitiveContains("cd", in: "ab\r\ncd") == nil)
        precondition(SearchService.asciiCaseInsensitiveContains("a", in: "a\u{0301}") == nil)
        var texts = ["café", "Café", "straße", "SS", "III"]
        for n in 0..<3000 {
            var generator = UInt32(n) &* 1664525 &+ 1013904223
            var bytes: [UInt8] = []
            let length = 30 + Int(generator % 400)
            for _ in 0..<length {
                generator = generator &* 1664525 &+ 1013904223
                bytes.append(UInt8(32 + (generator % 95)))
            }
            texts.append(String(bytes: bytes, encoding: .utf8)!)
        }
        let queries = ["abc", "XYZ", "deck", "zzz", "history", "Café", "ß"]
        var mismatches = 0
        var bytes = 0
        for query in queries {
            for text in texts {
                bytes += text.utf8.count
                let old = legacy(query, text)
                let viaReal: Bool
                if let ascii = SearchService.asciiCaseInsensitiveContains(query, in: text) {
                    viaReal = ascii
                } else {
                    viaReal = old
                }
                if viaReal != old { mismatches += 1 }
            }
        }
        print("texts=\(texts.count) query_passes_bytes=\(bytes) mismatches=\(mismatches)")
        if mismatches != 0 { exit(1) }
        let long = texts.filter { $0.utf8.allSatisfy { $0 < 128 } }
        let asciiQueries = ["abc", "XYZ", "deck", "zzz", "history"]
        func time(_ body: () -> Int) -> [Double] {
            for _ in 0..<2 { _ = body() }
            var samples: [Double] = []
            for _ in 0..<10 {
                let s = DispatchTime.now().uptimeNanoseconds
                _ = body()
                let e = DispatchTime.now().uptimeNanoseconds
                samples.append(Double(e - s) / 1_000_000)
            }
            return samples
        }
        let base = time {
            var n = 0
            for query in asciiQueries { for text in long where legacy(query, text) { n += 1 } }
            return n
        }
        let opt = time {
            var n = 0
            for query in asciiQueries {
                for text in long {
                    if SearchService.asciiCaseInsensitiveContains(query, in: text) == true { n += 1 }
                }
            }
            return n
        }
        print("long=\(long.count) long_bytes=\(long.reduce(0) { $0 + $1.utf8.count })")
        print("baseline_median_ms=\(percentile(base, 0.5))")
        print("baseline_p95_ms=\(percentile(base, 0.95))")
        print("baseline_samples_ms=\(base.map { String(format: "%.3f", $0) }.joined(separator: ","))")
        print("optimized_median_ms=\(percentile(opt, 0.5))")
        print("optimized_p95_ms=\(percentile(opt, 0.95))")
        print("optimized_samples_ms=\(opt.map { String(format: "%.3f", $0) }.joined(separator: ","))")
        guard CommandLine.arguments.dropFirst().first == "ids" else { return }
        let service = SearchService.shared
        let unicode = SearchSnapshot(uniqueId: "unicode", rowId: 1, timestamp: 1, title: "", text: "CAFE\u{0301}", appName: "")
        precondition(service.searchUniqueIds(query: "cafe", within: [unicode], mode: .exact) == ["unicode"])
        var snapshots: [SearchSnapshot] = []
        for (index, text) in long.enumerated() {
            snapshots.append(SearchSnapshot(uniqueId: "u\(index)", rowId: Int64(index + 1), timestamp: Int64(1_000_000 - index), title: "Title \(index % 50)", text: text, appName: "Safari"))
        }
        let idQueries = ["abc", "XYZ", "deck", "zzz", "history"]
        func idOrder() -> String {
            idQueries.map { service.searchUniqueIds(query: $0, within: snapshots, mode: .exact).joined(separator: ",") }.joined(separator: "|")
        }
        let order = idOrder()
        let digest = SHA256.hash(data: Data(order.utf8))
        print("ids_sha256=\(digest.map { String(format: "%02x", $0) }.joined())")
        print("snapshots=\(snapshots.count)")
        func timeIDs() -> [Double] {
            for _ in 0..<2 { _ = idOrder() }
            var samples: [Double] = []
            for _ in 0..<10 {
                let s = DispatchTime.now().uptimeNanoseconds
                _ = idOrder()
                let e = DispatchTime.now().uptimeNanoseconds
                samples.append(Double(e - s) / 1_000_000)
            }
            return samples
        }
        let idSamples = timeIDs()
        print("ids_median_ms=\(percentile(idSamples, 0.5))")
        print("ids_p95_ms=\(percentile(idSamples, 0.95))")
        print("ids_samples_ms=\(idSamples.map { String(format: "%.3f", $0) }.joined(separator: ","))")
    }
}
