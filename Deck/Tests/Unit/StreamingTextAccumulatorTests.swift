import Testing

/// Text of an AI reply as it streams in, chunk by chunk.
@Suite("Streaming reply accumulator")
struct StreamingTextAccumulatorTests {
    @Test("Finished lines are committed and the unfinished line stays in the tail")
    func newlineSplitsCommittedAndTail() {
        var accumulator = AIStreamingTextAccumulator()
        accumulator.append("first\nsec")
        #expect(accumulator.committedSegments == ["first\n"])
        #expect(accumulator.tail == "sec")

        accumulator.append("ond\nthird")
        #expect(accumulator.committedSegments == ["first\n", "second\n"])
        #expect(accumulator.tail == "third")
        #expect(accumulator.fullText == "first\nsecond\nthird")
    }

    @Test("A chunk ending with a newline leaves an empty tail")
    func trailingNewlineEmptiesTail() {
        var accumulator = AIStreamingTextAccumulator()
        accumulator.append("line\n")
        #expect(accumulator.tail == "")
        #expect(accumulator.committedSegments == ["line\n"])
    }

    @Test("Counts include multi-byte characters and line breaks")
    func counters() {
        var accumulator = AIStreamingTextAccumulator()
        accumulator.append("你好\n")
        accumulator.append("world\n\n")
        #expect(accumulator.characterCount == 10)
        #expect(accumulator.lineBreakCount == 3)
        #expect(accumulator.hasContent)
    }

    @Test("Empty chunks change nothing")
    func emptyAppendIsNoOp() {
        var accumulator = AIStreamingTextAccumulator()
        accumulator.append("")
        #expect(!accumulator.hasContent)
        #expect(accumulator.committedSegments.isEmpty)
        #expect(accumulator.tail == "")
        #expect(accumulator == AIStreamingTextAccumulator())
    }

    @Test("Old segments are merged once the limit is exceeded, without losing text")
    func compactionKeepsAllText() {
        var accumulator = AIStreamingTextAccumulator(maxCommittedSegments: 3)
        accumulator.append("1\n2\n3\n4\n5\n")
        #expect(accumulator.committedSegments == ["1\n2\n3\n", "4\n", "5\n"])
        #expect(accumulator.committedSegments.joined() == accumulator.fullText)
    }

    @Test("A non-positive segment limit is treated as one")
    func limitIsClamped() {
        var accumulator = AIStreamingTextAccumulator(maxCommittedSegments: 0)
        accumulator.append("a\nb\n")
        #expect(accumulator.committedSegments == ["a\nb\n"])
    }

    @Test("Clear resets text and counters")
    func clearResets() {
        var accumulator = AIStreamingTextAccumulator()
        accumulator.append("hello\nworld")
        accumulator.clear()
        #expect(accumulator.fullText == "")
        #expect(accumulator.characterCount == 0)
        #expect(accumulator.lineBreakCount == 0)
        #expect(!accumulator.hasContent)
    }

    @Test("Streaming operations preserve text and keep each finished line in order", arguments: [0, 7, 42, 0xC0FFEE] as [UInt64], [-2, 0, 1, 2, 7, 64])
    func operationSequences(seed: UInt64, limit: Int) {
        let chunks = ["", "你好", "👩‍💻", "\n", "\r", "\u{301}", "\n\n", "prefix\nsuffix", "abc", "\r\n"]
        var random = SplitMix64(state: seed)
        var accumulator = AIStreamingTextAccumulator(maxCommittedSegments: limit)
        var input: [String] = []
        for step in 0..<96 {
            if Int.random(in: 0..<20, using: &random) == 0 {
                accumulator.clear()
                input.removeAll()
            } else {
                let chunk = chunks[Int.random(in: chunks.indices, using: &random)]
                accumulator.append(chunk)
                input.append(chunk)
            }

            let context: Comment = "seed \(seed), segment limit \(limit), step \(step)"
            let expected = input.joined()
            let lines = expected.split(separator: "\n", omittingEmptySubsequences: false)
            let completed = lines.dropLast().map { String($0) + "\n" }
            let segments = accumulator.committedSegments
            let cap = max(1, limit)

            #expect(accumulator.fullText.utf8.elementsEqual(expected.utf8), context)
            #expect(accumulator.hasContent == !expected.isEmpty, context)
            #expect(accumulator.characterCount == input.reduce(0) { $0 + $1.count }, context)
            #expect(accumulator.lineBreakCount == input.flatMap { Array($0) }.filter { $0 == "\n" }.count, context)
            #expect(segments.count == min(cap, completed.count), context)
            #expect(segments.joined().utf8.elementsEqual(completed.joined().utf8), context)
            #expect(segments.dropFirst().elementsEqual(completed.suffix(max(0, segments.count - 1))), context)
            #expect(accumulator.tail.utf8.elementsEqual((lines.last ?? "").utf8), context)
        }
    }
}
