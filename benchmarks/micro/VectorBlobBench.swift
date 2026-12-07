import Foundation

func legacyFloat32Blob(_ vector: [Float]) -> [UInt8] {
    var data = Data(capacity: vector.count * MemoryLayout<Float>.size)
    for value in vector {
        var bits = value.bitPattern.littleEndian
        withUnsafeBytes(of: &bits) { data.append(contentsOf: $0) }
    }
    return [UInt8](data)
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
struct VectorBlobBenchMain {
    static func main() {
        var vectors: [[Float]] = [[], [0], [-0.0], [.nan, .infinity, -.infinity, .leastNonzeroMagnitude, .greatestFiniteMagnitude]]
        for n in 0..<2000 {
            var v = [Float](repeating: 0, count: 512)
            for i in v.indices {
                v[i] = Float(n - 1000) * 0.001 + Float(i) * 0.0001
            }
            if n % 17 == 0 { v[3] = .nan }
            if n % 19 == 0 { v[4] = -0.0 }
            vectors.append(v)
        }
        var mismatches = 0
        var bytes = 0
        for vector in vectors {
            let old = legacyFloat32Blob(vector)
            let new = Float32LittleEndian.bytes(vector)
            bytes += new.count
            if old != new { mismatches += 1 }
        }
        print("vectors=\(vectors.count)")
        print("bytes=\(bytes)")
        print("mismatches=\(mismatches)")
        if mismatches != 0 { exit(1) }

        func time(_ body: () -> Void) -> [Double] {
            for _ in 0..<2 { body() }
            var samples: [Double] = []
            for _ in 0..<10 {
                let start = DispatchTime.now().uptimeNanoseconds
                body()
                let end = DispatchTime.now().uptimeNanoseconds
                samples.append(Double(end - start) / 1_000_000.0)
            }
            return samples
        }
        let base = time { for vector in vectors { _ = legacyFloat32Blob(vector) } }
        let opt = time { for vector in vectors { _ = Float32LittleEndian.bytes(vector) } }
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
