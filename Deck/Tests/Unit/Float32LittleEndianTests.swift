import Testing

@Suite("Float32 vector blob encoding")
struct Float32LittleEndianTests {
    @Test("Vector bytes preserve every IEEE-754 bit, including NaN payloads", arguments: [0, 1, 0x7FC0, 0xF32] as [UInt64])
    func preservesBitPatterns(seed: UInt64) {
        let edgeBits: [UInt32] = [
            0, 0x8000_0000, 0x3F80_0000, 0xC020_0000,
            0x0000_0001, 0x007F_FFFF, 0x0080_0000, 0x7F7F_FFFF,
            0x7F80_0000, 0xFF80_0000, 0x7FC0_1234, 0x7F80_1234,
        ]
        var random = SplitMix64(state: seed)
        for count in [0, 1, edgeBits.count, 128, 511, 1_536] {
            var bits = Array(edgeBits.prefix(count))
            while bits.count < count {
                bits.append(UInt32(truncatingIfNeeded: random.next()))
            }
            let expected = bits.flatMap { word in
                [0, 8, 16, 24].map { UInt8(truncatingIfNeeded: word >> $0) }
            }
            #expect(Float32LittleEndian.bytes(bits.map(Float.init(bitPattern:))) == expected,
                    "seed \(seed), vector length \(count)")
        }
    }
}
