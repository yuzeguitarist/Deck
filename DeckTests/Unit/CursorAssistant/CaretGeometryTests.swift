// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CoreGraphics
import Testing

struct CaretGeometryTests {
    private let field = CGRect(x: 100, y: 200, width: 400, height: 120)
    private let letter = CGRect(x: 160, y: 210, width: 8, height: 17)

    @Test func takesThePlaceFromTheCaretAndTheLineFromTheLetterBeforeIt() {
        let answers = CaretGeometry.Answers(caret: CGRect(x: 168, y: 212, width: 0, height: 12), previous: letter, field: field)
        #expect(CaretGeometry.caret(from: answers) == CGRect(x: 168, y: 210, width: 0, height: 17))
    }

    @Test(arguments: [
        nil,
        CGRect.zero,
        // The lower left corner of the display, as some browsers answer.
        CGRect(x: 0, y: 982, width: 0, height: 0),
        // A line too high, and outside of the field.
        CGRect(x: 168, y: 190, width: 0, height: 17),
        CGRect(x: 168, y: 900, width: 0, height: 17)
    ] as [CGRect?])
    func standsAfterTheLetterWhenTheAnswerForTheCaretMakesNoSense(caret: CGRect?) {
        let answers = CaretGeometry.Answers(caret: caret, previous: letter, field: field)
        #expect(CaretGeometry.caret(from: answers) == CGRect(x: 168, y: 210, width: 0, height: 17))
    }

    @Test func ignoresTheWidthOfTheNextLetter() {
        let answers = CaretGeometry.Answers(caret: CGRect(x: 168, y: 210, width: 9, height: 17), previous: letter, field: field)
        #expect(CaretGeometry.caret(from: answers)?.width == 0)
    }

    @Test func findsANewLine() {
        let below = CGRect(x: 105, y: 227, width: 0, height: 17)
        var answers = CaretGeometry.Answers(caret: below, previous: letter, isAfterLineBreak: true, field: field)
        #expect(CaretGeometry.caret(from: answers) == below)
        answers.caret = nil
        #expect(CaretGeometry.caret(from: answers) == CGRect(x: field.minX, y: 227, width: 0, height: 17))
        answers.first = CGRect(x: 105, y: 210, width: 8, height: 17)
        #expect(CaretGeometry.caret(from: answers) == below)
        answers.next = CGRect(x: 105, y: 227, width: 8, height: 17)
        #expect(CaretGeometry.caret(from: answers) == below)
    }

    @Test func keepsTheCaretOfAnEmptyTextInsideTheField() {
        let caret = CGRect(x: 105, y: field.minY - 17, width: 0, height: 17)
        #expect(CaretGeometry.caret(from: .init(caret: caret, field: field)) == CGRect(x: 105, y: field.minY, width: 0, height: 17))
    }

    @Test func usesTheNextLetterAtTheStartAndNothingInAnEmptyField() {
        #expect(CaretGeometry.caret(from: .init(next: letter, field: field)) == CGRect(x: 160, y: 210, width: 0, height: 17))
        #expect(CaretGeometry.caret(from: .init(caret: .zero, field: field)) == nil)
        #expect(field.contains(CaretGeometry.guess(in: field).origin))
    }

    @Test func turnsAroundTheMainDisplayWhateverIsBesideIt() {
        // A second display that is higher than the main one does not count.
        let rect = CaretGeometry.flipped(CGRect(x: 10, y: 100, width: 0, height: 20), mainDisplayHeight: 982)
        #expect(rect == CGRect(x: 10, y: 862, width: 0, height: 20))
        #expect(CaretGeometry.flipped(rect, mainDisplayHeight: 982) == CGRect(x: 10, y: 100, width: 0, height: 20))
    }

    // MARK: - The list

    private let screens = [CGRect(x: 0, y: 0, width: 1512, height: 949), CGRect(x: -1920, y: -39, width: 1920, height: 1080)]
    private let size = CGSize(width: 380, height: 212)

    private func list(at caret: CGRect) -> CGRect {
        CGRect(origin: CaretGeometry.listOrigin(size: size, textInset: 17, caret: caret, screens: screens), size: size)
    }

    @Test func standsRightBelowTheCaret() {
        let caret = CGRect(x: 600, y: 500, width: 0, height: 17)
        #expect(list(at: caret) == CGRect(x: 583, y: 500 - 6 - 212, width: 380, height: 212))
    }

    @Test func standsAboveTheLineAtTheBottom() {
        let caret = CGRect(x: 600, y: 60, width: 0, height: 17)
        #expect(list(at: caret).minY == caret.maxY + CaretGeometry.gap)
    }

    @Test func staysOnTheDisplayOfTheCaret() {
        for x in stride(from: -1920.0, through: 1512, by: 48) {
            for y in stride(from: 0.0, through: 900, by: 60) {
                let caret = CGRect(x: x, y: y, width: 0, height: 17)
                let frame = list(at: caret)
                #expect(screens.contains { $0.contains(frame) })
                #expect(!frame.intersects(CGRect(x: caret.minX, y: caret.minY, width: 1, height: caret.height)))
            }
        }
    }
}
