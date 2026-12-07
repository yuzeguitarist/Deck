import AppKit
import CryptoKit
import Foundation

final class ClipboardItem {
    var searchableText: String = ""
    var uniqueId: String = ""
    var timestamp: Int64 = 0
    var id: Int64?
}

enum DeckUserDefaults {
    static var securityModeEnabled: Bool { false }
}

final class RegexCache {
    static let shared = RegexCache()
    func regex(for pattern: String) -> NSRegularExpression? {
        try? NSRegularExpression(pattern: pattern)
    }
}

func makeCorpus(count: Int) -> [String] {
    var items: [String] = []
    items.reserveCapacity(count)
    for i in 0..<count {
        if i % 17 == 0 {
            items.append("剪贴板性能 第\(i)条 Deck benchmark unicode café")
        } else if i % 11 == 0 {
            items.append(String(repeating: "Long clipboard payload \(i) sqlite history. ", count: 40))
        } else {
            items.append("Deck benchmark alpha clipboard note \(i) from Safari. SQLite search panel history func insert row.")
        }
    }
    return items
}

func percentile(_ values: [Double], _ p: Double) -> Double {
    let ordered = values.sorted()
    let rank = Double(ordered.count - 1) * p
    let low = Int(rank)
    let high = min(low + 1, ordered.count - 1)
    let weight = rank - Double(low)
    return ordered[low] * (1 - weight) + ordered[high] * weight
}

func canonicalHash(fuse: FuseSearch, corpus: [String], queries: [String]) -> String {
    var lines: [String] = []
    lines.reserveCapacity(corpus.count * queries.count)
    for query in queries {
        let pattern = FuseSearch.Pattern(lowercased: query.lowercased())
        for (index, text) in corpus.enumerated() {
            if let result = fuse.searchLowercased(pattern, in: text) {
                let ranges = result.ranges.map { "\($0.lowerBound):\($0.upperBound)" }.joined(separator: ",")
                lines.append("\(query)\t\(index)\t\(result.score.bitPattern)\t\(ranges)")
            } else {
                lines.append("\(query)\t\(index)\tnil")
            }
        }
    }
    let digest = SHA256.hash(data: Data(lines.joined(separator: "\n").utf8))
    return digest.map { String(format: "%02x", $0) }.joined()
}

@main
struct FuseSearchBenchMain {
    static func main() {
        let queries = ["zzbenchmark", "clpbrd", "sqlitee", "insrt", "剪贴板性能", "cafe", "zzzz"]
        let fuse = FuseSearch()
        precondition(fuse.search("cd", in: "ab\r\ncd")?.ranges == [3..<5])
        precondition(fuse.search("\r\n", in: "ab\r\ncd")?.ranges == [2..<3])
        precondition(fuse.search("\r", in: "ab\r\ncd") == nil)
        precondition(fuse.search("cd", in: "ab\u{0301}cd")?.ranges == [2..<4])
        let longText = String(repeating: "x", count: 5_123) + "needle"
        precondition(fuse.search("needle", in: longText)?.ranges == [5_123..<5_129])
        let mode = CommandLine.arguments.dropFirst().first ?? "search"
        if mode == "prepare" {
            let raw = makeCorpus(count: 8000)
            let prepared = raw.map { fuse.prepareLowercasedText($0) }
            var hasher = SHA256()
            for text in prepared {
                hasher.update(data: Data(text.utf8))
                hasher.update(data: Data([0]))
            }
            let digest = hasher.finalize()
            let prepareHash = digest.map { String(format: "%02x", $0) }.joined()
            print("prepare_sha256=\(prepareHash)")
            print("prepare_items=\(prepared.count)")
            print("prepare_utf8_bytes=\(prepared.reduce(0) { $0 + $1.utf8.count })")
            func oncePrepare() {
                for text in raw {
                    _ = fuse.prepareLowercasedText(text)
                }
            }
            for _ in 0..<2 { oncePrepare() }
            var durations: [Double] = []
            for _ in 0..<10 {
                let start = DispatchTime.now().uptimeNanoseconds
                oncePrepare()
                let end = DispatchTime.now().uptimeNanoseconds
                durations.append(Double(end - start) / 1_000_000.0)
            }
            print("median_ms=\(percentile(durations, 0.5))")
            print("p95_ms=\(percentile(durations, 0.95))")
            print("samples_ms=\(durations.map { String(format: "%.3f", $0) }.joined(separator: ","))")
            return
        }
        let corpus = makeCorpus(count: 8000).map { fuse.prepareLowercasedText($0) }
        let hash = canonicalHash(fuse: fuse, corpus: corpus, queries: queries)
        let expected = "916d4ad05a2386805f81b226714d1e9d9725288d66da78b9ef1510b69ba9ede0"
        print("golden_sha256=\(hash)")
        print("corpus_items=\(corpus.count)")
        print("corpus_utf8_bytes=\(corpus.reduce(0) { $0 + $1.utf8.count })")
        if hash != expected {
            fputs("GOLDEN MISMATCH expected=\(expected) actual=\(hash)\n", stderr)
            exit(1)
        }

        func once() -> Int {
            var hits = 0
            for query in queries {
                let pattern = FuseSearch.Pattern(lowercased: query.lowercased())
                for text in corpus {
                    if fuse.searchLowercased(pattern, in: text) != nil {
                        hits += 1
                    }
                }
            }
            return hits
        }

        var durations: [Double] = []
        var hits = 0
        for _ in 0..<2 { hits = once() }
        for _ in 0..<10 {
            let start = DispatchTime.now().uptimeNanoseconds
            hits = once()
            let end = DispatchTime.now().uptimeNanoseconds
            durations.append(Double(end - start) / 1_000_000.0)
        }
        print("hits=\(hits)")
        print("median_ms=\(percentile(durations, 0.5))")
        print("p95_ms=\(percentile(durations, 0.95))")
        print("samples_ms=\(durations.map { String(format: "%.3f", $0) }.joined(separator: ","))")
    }
}
