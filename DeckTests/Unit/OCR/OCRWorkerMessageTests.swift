import Foundation
import Testing

/// The messages between Deck and its text recognition worker.
@Suite("Text recognition worker messages")
struct OCRWorkerMessageTests {
    private static let settings = OCRWorkerMessage.Settings(
        isFast: false, usesLanguageCorrection: true, languages: ["zh-Hans", "en-US", "ja-JP"], maxImageDimension: 4096
    )

    @Test("A request comes back as it was sent", arguments: [
        OCRWorkerMessage.Source.data(Data([0x89, 0x50, 0x4E, 0x47, 0, 1, 2, 3])),
        .data(Data()),
        .file("/Users/username/Desktop/截图 2026-12-09.png"),
    ])
    func requestRoundTrip(source: OCRWorkerMessage.Source) throws {
        let request = OCRWorkerMessage.Request(id: 42, settings: Self.settings, source: source)
        var frames = OCRWorkerMessage.Frames()
        frames.append(OCRWorkerMessage.encode(request))
        let next = frames.next()
        let frame = try #require(next)
        #expect(OCRWorkerMessage.decodeRequest(frame) == request)
        #expect(frames.next() == nil)
    }

    @Test("Every combination of settings survives")
    func settingsRoundTrip() throws {
        for isFast in [false, true] {
            for correction in [false, true] {
                for languages in [[], ["en-US"], ["zh-Hant", "ko-KR", "de-DE"]] {
                    let settings = OCRWorkerMessage.Settings(isFast: isFast, usesLanguageCorrection: correction, languages: languages, maxImageDimension: 2048)
                    let request = OCRWorkerMessage.Request(id: 7, settings: settings, source: .data(Data([1])))
                    var frames = OCRWorkerMessage.Frames()
                    frames.append(OCRWorkerMessage.encode(request))
                    let next = frames.next()
                    let frame = try #require(next)
                    #expect(OCRWorkerMessage.decodeRequest(frame) == request)
                }
            }
        }
    }

    @Test("An answer keeps text, absence and the problem apart", arguments: [
        OCRWorkerMessage.Outcome(text: "第一行\nSecond line", problem: nil),
        OCRWorkerMessage.Outcome(text: nil, problem: nil),
        OCRWorkerMessage.Outcome(text: nil, problem: "could not read the picture"),
        OCRWorkerMessage.Outcome(text: "", problem: nil),
    ])
    func responseRoundTrip(outcome: OCRWorkerMessage.Outcome) throws {
        let response = OCRWorkerMessage.Response(id: .max, outcome: outcome)
        var frames = OCRWorkerMessage.Frames()
        frames.append(OCRWorkerMessage.encode(response))
        let next = frames.next()
        let frame = try #require(next)
        #expect(OCRWorkerMessage.decodeResponse(frame) == response)
    }

    @Test("Messages that arrive in pieces of any size are put together in order")
    func splitStream() throws {
        var generator = SystemRandomNumberGenerator()
        let responses = (0..<40).map { index in
            OCRWorkerMessage.Response(id: UInt32(index), outcome: .init(text: String(repeating: "字", count: index * 37), problem: index % 5 == 0 ? "p\(index)" : nil))
        }
        let stream = responses.reduce(into: Data()) { $0.append(OCRWorkerMessage.encode($1)) }
        for _ in 0..<50 {
            var frames = OCRWorkerMessage.Frames()
            var received: [OCRWorkerMessage.Response] = []
            var offset = 0
            while offset < stream.count {
                let length = min(stream.count - offset, Int.random(in: 1...300, using: &generator))
                frames.append(stream.subdata(in: offset..<offset + length))
                offset += length
                while let frame = frames.next() { received.append(try #require(OCRWorkerMessage.decodeResponse(frame))) }
            }
            #expect(received == responses)
        }
    }

    @Test("A broken message is refused, not misread")
    func brokenMessages() {
        let request = OCRWorkerMessage.encode(OCRWorkerMessage.Request(id: 1, settings: Self.settings, source: .file("/tmp/a.png")))
        let body = request.dropFirst(4)
        for cut in [0, 1, 4, 5, 9, body.count - 1] {
            #expect(OCRWorkerMessage.decodeRequest(Data(body.prefix(cut))) == nil)
        }
        #expect(OCRWorkerMessage.decodeResponse(Data([1, 0, 0, 0, 9, 0, 0, 0])) == nil)
        // Invalid UTF-8 in text or problem must be refused rather than decoded as nil.
        #expect(OCRWorkerMessage.decodeResponse(Data([
            1, 0, 0, 0,
            2, 0, 0, 0, 0xFF, 0xFE,
            0xFF, 0xFF, 0xFF, 0xFF,
        ])) == nil)
        #expect(OCRWorkerMessage.decodeResponse(Data([
            1, 0, 0, 0,
            0xFF, 0xFF, 0xFF, 0xFF,
            2, 0, 0, 0, 0xFF, 0xFE,
        ])) == nil)
    }
}
