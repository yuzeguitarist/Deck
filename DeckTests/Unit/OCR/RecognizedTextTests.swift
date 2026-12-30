import CoreGraphics
import Foundation
import Testing

/// Where the characters of recognized text stand, and which of them a drag selects.
@Suite("Selecting recognized text")
struct RecognizedTextTests {
    /// Every character is a hundredth of the picture wide, as Vision tells for Chinese. What stands together in Latin
    /// letters shares one place, as Vision tells for words, and a space has none.
    private static func line(_ text: String, x: CGFloat = 0, y: CGFloat) -> RecognizedLine {
        RecognizedLine(text) { range in
            func isLatin(_ index: String.Index) -> Bool { text[index].isASCII && !text[index].isWhitespace }
            var (start, end) = (range.lowerBound, range.upperBound)
            if text[start].isWhitespace { return .zero }
            if isLatin(start) {
                while start > text.startIndex, isLatin(text.index(before: start)) { start = text.index(before: start) }
                while end < text.endIndex, isLatin(end) { end = text.index(after: end) }
            }
            let left = text.distance(from: text.startIndex, to: start)
            return CGRect(x: x + CGFloat(left) / 100, y: y, width: CGFloat(text.distance(from: start, to: end)) / 100, height: 0.02)
        }
    }

    private static let size = CGSize(width: 1000, height: 500)

    private static func select(_ page: RecognizedPage, _ start: CGPoint, _ end: CGPoint) -> String? {
        guard let first = page.nearestCharacter(to: start, in: size), let last = page.nearestCharacter(to: end, in: size) else { return nil }
        return page.parts(from: first, to: last).map(\.text).joined(separator: "\n")
    }

    @Test("Every character but a space has a place, and the letters of a word share theirs")
    func places() {
        let line = Self.line("See deckclip.app 会议", y: 0.1)
        #expect(line.text.count == line.boxes.count)
        #expect(line.boxes.enumerated().filter(\.element.isNull).map(\.offset) == [3, 16])
        #expect(line.sharing(1) == 0...2)
        #expect(line.sharing(8) == 4...15)
        #expect(line.sharing(17) == 17...17)
        #expect(Self.line("", y: 0).boxes.isEmpty)
    }

    @Test("English is selected by words, however little of them the drag touches")
    func englishWords() {
        let page = RecognizedPage([Self.line("The museum opens at nine", y: 0.1)])
        #expect(Self.select(page, CGPoint(x: 90, y: 55), CGPoint(x: 95, y: 55)) == "museum")
        #expect(Self.select(page, CGPoint(x: 95, y: 55), CGPoint(x: 115, y: 55)) == "museum opens")
        #expect(Self.select(page, CGPoint(x: 115, y: 55), CGPoint(x: 95, y: 55)) == "museum opens")
    }

    @Test("Chinese text is selected character by character, in both directions")
    func characters() {
        let text = "会议改到周五下午三点"
        let page = RecognizedPage([Self.line(text, y: 0.1)])
        for start in 0..<text.count {
            for end in (start + 1)...text.count {
                let (left, right) = (CGPoint(x: Double(start) * 10 + 4, y: 55), CGPoint(x: Double(end) * 10 - 4, y: 55))
                let expected = String(text.dropFirst(start).prefix(end - start))
                #expect(Self.select(page, left, right) == expected)
                #expect(Self.select(page, right, left) == expected)
            }
        }
    }

    @Test("A drag over several lines takes the rest of the first and the beginning of the last")
    func lines() {
        let page = RecognizedPage([Self.line("今天开会", y: 0.1), Self.line("地点不变", y: 0.14), Self.line("请准时到", y: 0.18)])
        #expect(Self.select(page, CGPoint(x: 22, y: 55), CGPoint(x: 18, y: 95)) == "开会\n地点不变\n请准")
        #expect(Self.select(page, CGPoint(x: 18, y: 95), CGPoint(x: 22, y: 55)) == "开会\n地点不变\n请准")
    }

    @Test("A drag beside text counts from the nearest character")
    func besideText() {
        let page = RecognizedPage([Self.line("一二三", x: 0.3, y: 0.1)])
        #expect(Self.select(page, CGPoint(x: 0, y: 0), CGPoint(x: 309, y: 60)) == "一")
        #expect(Self.select(page, CGPoint(x: 0, y: 400), CGPoint(x: 900, y: 0)) == "一二三")
        #expect(RecognizedPage([]).nearestCharacter(to: .zero, in: Self.size) == nil)
    }

    @Test("Lines of another column stay out of a selection")
    func columns() {
        let page = RecognizedPage([
            Self.line("左一", y: 0.1), Self.line("左二", y: 0.2), Self.line("左三", y: 0.3),
            Self.line("右一", x: 0.5, y: 0.1), Self.line("右二", x: 0.5, y: 0.2), Self.line("右三", x: 0.5, y: 0.3),
        ])
        #expect(Self.select(page, CGPoint(x: 500, y: 55), CGPoint(x: 520, y: 155)) == "右一\n右二\n右三")
        #expect(Self.select(page, CGPoint(x: 0, y: 55), CGPoint(x: 20, y: 155)) == "左一\n左二\n左三")
    }

    @Test("The word around a character is found")
    func words() {
        let page = RecognizedPage([Self.line("预订火车票 now", y: 0.1)])
        func word(_ character: Int) -> String {
            let (first, last) = page.word(at: .init(line: 0, character: character))
            return page.parts(from: first, to: last).map(\.text).joined()
        }
        #expect(word(0) == "预订")
        #expect(word(3) == "火车票")
        #expect(word(7) == "now")
        #expect(page.isText(at: CGPoint(x: 35, y: 55), in: Self.size) && !page.isText(at: CGPoint(x: 35, y: 200), in: Self.size))
    }
}
