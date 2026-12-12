// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit
import CryptoKit

extension Data {
    nonisolated var sha256Hex: String {
        SHA256HexDigits.encode(SHA256.hash(data: self))
    }
}

nonisolated enum SHA256HexDigits {
    @inline(__always)
    private static func nibblesToASCII(_ nibbles: SIMD16<UInt8>) -> SIMD16<UInt8> {
        // Branchless ARM64 NEON hex conversion:
        // 0..9 -> +48 ('0'..'9'); 10..15 -> +48 + 39 = +87 ('a'..'f').
        let base = nibbles &+ SIMD16<UInt8>(repeating: 48)
        let isAlpha = nibbles .> SIMD16<UInt8>(repeating: 9)
        return base.replacing(with: base &+ SIMD16<UInt8>(repeating: 39), where: isAlpha)
    }

    @inline(__always)
    private static func writeInterleaved16(
        hi: SIMD16<UInt8>,
        lo: SIMD16<UInt8>,
        to dst: UnsafeMutablePointer<UInt8>
    ) {
        #if _endian(little)
        // Little-endian SIMD8<UInt16> zip: low byte = hi nibble, high byte = lo nibble.
        let hiLo8 = SIMD8<UInt16>(truncatingIfNeeded: hi.lowHalf)
        let loLo8 = SIMD8<UInt16>(truncatingIfNeeded: lo.lowHalf)
        let out0 = hiLo8 | (loLo8 &<< 8)
        UnsafeMutableRawPointer(dst).storeBytes(of: out0, as: SIMD8<UInt16>.self)

        let hiHi8 = SIMD8<UInt16>(truncatingIfNeeded: hi.highHalf)
        let loHi8 = SIMD8<UInt16>(truncatingIfNeeded: lo.highHalf)
        let out1 = hiHi8 | (loHi8 &<< 8)
        UnsafeMutableRawPointer(dst + 16).storeBytes(of: out1, as: SIMD8<UInt16>.self)
        #else
        for i in 0..<16 {
            dst[i * 2] = hi[i]
            dst[i * 2 + 1] = lo[i]
        }
        #endif
    }

    static func encode(_ digest: SHA256.Digest) -> String {
        String(unsafeUninitializedCapacity: SHA256.byteCount * 2) { out in
            guard let dst = out.baseAddress else { return 0 }
            digest.withUnsafeBytes { raw in
                guard let src = raw.baseAddress else { return }
                #if DECK_NEON_KERNELS
                deck_sha256_hex_32_neon(src.assumingMemoryBound(to: UInt8.self), dst)
                #else
                let maskLo = SIMD16<UInt8>(repeating: 0x0F)

                let v0 = src.loadUnaligned(as: SIMD16<UInt8>.self)
                let v1 = src.loadUnaligned(fromByteOffset: 16, as: SIMD16<UInt8>.self)

                let hi0 = nibblesToASCII(v0 &>> 4)
                let lo0 = nibblesToASCII(v0 & maskLo)
                let hi1 = nibblesToASCII(v1 &>> 4)
                let lo1 = nibblesToASCII(v1 & maskLo)

                writeInterleaved16(hi: hi0, lo: lo0, to: dst)
                writeInterleaved16(hi: hi1, lo: lo1, to: dst + 32)
                #endif
            }
            return SHA256.byteCount * 2
        }
    }
}
