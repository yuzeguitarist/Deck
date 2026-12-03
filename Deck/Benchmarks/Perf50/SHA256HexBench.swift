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

func sha256HexBaseline(_ data: Data) -> String {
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

func makeInputs() -> [Data] {
    var inputs: [Data] = [Data(), Data("abc".utf8)]
    inputs.reserveCapacity(2402)
    for size in [32, 128, 512, 4096] {
        var bytes = [UInt8](repeating: 0, count: size)
        for i in bytes.indices {
            bytes[i] = UInt8((i * 17 + size) & 0xFF)
        }
        let base = Data(bytes)
        for n in 0..<600 {
            var copy = base
            copy[n % copy.count] = UInt8(n & 0xFF)
            inputs.append(copy)
        }
    }
    return inputs
}

@main
struct SHA256HexBenchMain {
    static func main() {
        let inputs = makeInputs()
        var mismatches = 0
        var outputBytes = 0
        for data in inputs {
            let old = sha256HexBaseline(data)
            let new = data.sha256Hex
            outputBytes += new.utf8.count
            if old != new {
                mismatches += 1
                if mismatches < 5 {
                    print("MISMATCH old=\(old) new=\(new) in=\(data.count)")
                }
            }
        }
        print("inputs=\(inputs.count)")
        print("input_bytes=\(inputs.reduce(0) { $0 + $1.count })")
        print("output_bytes=\(outputBytes)")
        print("mismatches=\(mismatches)")
        if mismatches != 0 {
            exit(1)
        }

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
            for data in inputs { n += sha256HexBaseline(data).utf8.count }
            return n
        }
        let opt = time {
            var n = 0
            for data in inputs { n += data.sha256Hex.utf8.count }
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
