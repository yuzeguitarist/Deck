import Foundation
import Testing

/// Byte streams split into lines.
@Suite("Agent line buffer")
struct AgentLineBufferTests {
    @Test("Lines split across reads, even inside a character, come out whole")
    func splitReads() {
        let whole = Data("中文 👩‍💻\r\nsecond\n\nthird".utf8)
        var buffer = AgentLineBuffer()
        var lines: [Data] = []
        var index = whole.startIndex
        while index < whole.endIndex {
            let end = whole.index(index, offsetBy: 3, limitedBy: whole.endIndex) ?? whole.endIndex
            lines += buffer.append(whole[index..<end])
            index = end
        }
        #expect(lines.map { String(decoding: $0, as: UTF8.self) } == ["中文 👩‍💻", "second"])
        #expect(buffer.finish().map { String(decoding: $0, as: UTF8.self) } == "third")
        #expect(buffer.finish() == nil)
    }
}
