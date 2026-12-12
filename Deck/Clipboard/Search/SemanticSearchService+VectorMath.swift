// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import Accelerate

extension SemanticSearchService {
    @inline(__always)
    nonisolated static func fusedDotAndNormSquared(_ a: [Float], _ b: [Float], count: Int) -> (dot: Float, normSq: Float) {
        a.withUnsafeBufferPointer { aBuf in
            b.withUnsafeBufferPointer { bBuf in
                guard let pa = aBuf.baseAddress, let pb = bBuf.baseAddress else { return (0, 0) }
                let ra = UnsafeRawPointer(pa), rb = UnsafeRawPointer(pb)
                var d0 = SIMD4<Float>.zero, d1 = SIMD4<Float>.zero, d2 = SIMD4<Float>.zero, d3 = SIMD4<Float>.zero
                var n0 = SIMD4<Float>.zero, n1 = SIMD4<Float>.zero, n2 = SIMD4<Float>.zero, n3 = SIMD4<Float>.zero
                var i = 0
                let n16 = count & ~15
                while i < n16 {
                    let o = i &* 4
                    let a0 = ra.loadUnaligned(fromByteOffset: o, as: SIMD4<Float>.self), b0 = rb.loadUnaligned(fromByteOffset: o, as: SIMD4<Float>.self)
                    d0.addProduct(a0, b0); n0.addProduct(a0, a0)
                    let a1 = ra.loadUnaligned(fromByteOffset: o &+ 16, as: SIMD4<Float>.self), b1 = rb.loadUnaligned(fromByteOffset: o &+ 16, as: SIMD4<Float>.self)
                    d1.addProduct(a1, b1); n1.addProduct(a1, a1)
                    let a2 = ra.loadUnaligned(fromByteOffset: o &+ 32, as: SIMD4<Float>.self), b2 = rb.loadUnaligned(fromByteOffset: o &+ 32, as: SIMD4<Float>.self)
                    d2.addProduct(a2, b2); n2.addProduct(a2, a2)
                    let a3 = ra.loadUnaligned(fromByteOffset: o &+ 48, as: SIMD4<Float>.self), b3 = rb.loadUnaligned(fromByteOffset: o &+ 48, as: SIMD4<Float>.self)
                    d3.addProduct(a3, b3); n3.addProduct(a3, a3)
                    i &+= 16
                }
                let ds = (d0 + d1) + (d2 + d3), ns = (n0 + n1) + (n2 + n3)
                var dot = (ds[0] + ds[1]) + (ds[2] + ds[3]), normSq = (ns[0] + ns[1]) + (ns[2] + ns[3])
                while i < count { let va = pa[i]; dot += va * pb[i]; normSq += va * va; i &+= 1 }
                return (dot, normSq)
            }
        }
    }
}
