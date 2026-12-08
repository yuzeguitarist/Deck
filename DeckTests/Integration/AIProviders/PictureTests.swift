// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Pictures in messages: in which form and size they are sent, and what models that cannot see get.

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum PictureTests {
    private static func image(_ width: Int, _ height: Int, as type: UTType, properties: [CFString: Any]? = nil) throws -> Data {
        let data = NSMutableData()
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else { throw TestFailure.failed("No picture") }
        context.setFillColor(CGColor(red: 0.9, green: 0.2, blue: 0.1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width / 2, height: height))
        guard let image = context.makeImage(), let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else {
            throw TestFailure.failed("No picture")
        }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary?)
        guard CGImageDestinationFinalize(destination) else { throw TestFailure.failed("No picture") }
        return data as Data
    }

    private static func pixels(of data: Data?) -> Data? {
        let source = data.flatMap { CGImageSourceCreateWithData($0 as CFData, nil) }
        return source.flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }?.dataProvider?.data as Data?
    }

    /// Everything a picture says about itself.
    private static func properties(of data: Data) -> String {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return "" }
        return "\(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any] ?? [:])"
    }

    private static func attachment(_ picture: AIPicture?, text: String? = nil) -> AIMessageAttachment {
        AIMessageAttachment(type: .picture, displayText: "Bill.png", fullContent: text ?? "", ocrText: text, sourceItemId: nil, picture: picture)
    }

    static func run(_ expect: (Bool, String) throws -> Void) throws {
        try checkForms(expect)
        try checkPayloads(expect)
        try checkText(expect)
        try checkSaving(expect)
        try checkErrors(expect)
    }

    private static func checkForms(_ expect: (Bool, String) throws -> Void) throws {
        let small = try image(300, 200, as: .png)
        guard let kept = AIPicture(small) else { throw TestFailure.failed("A PNG is not read") }
        try expect(kept.type == "image/png" && kept.width == 300 && pixels(of: kept.data) == pixels(of: small), "A picture every service takes keeps its form")
        let place: [CFString: Any] = [
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 48.1, kCGImagePropertyGPSLatitudeRef: "N", kCGImagePropertyGPSLongitude: 11.5, kCGImagePropertyGPSLongitudeRef: "E"],
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFModel: "Camera 12"], kCGImagePropertyExifDictionary: [kCGImagePropertyExifUserComment: "secret"]
        ]
        for type in [UTType.jpeg, .png] {
            let photo = try image(300, 200, as: type, properties: place)
            try expect(properties(of: photo).contains("Camera 12"), "The test photo says what took it")
            guard let sent = AIPicture(photo), let data = sent.data else { throw TestFailure.failed("A photo is not read") }
            let left = properties(of: data)
            try expect(sent.type == type.preferredMIMEType && sent.width == 300, "A small photo keeps its form")
            try expect(!["GPS", "Camera 12", "secret", "48.1"].contains(where: left.contains), "It does not say where it was taken: \(left)")
            try expect(left.contains("sRGB"), "And keeps its colours: \(left)")
        }
        guard let large = AIPicture(try image(5_120, 2_880, as: .png)), let data = large.data, let read = AIPicture(data) else { throw TestFailure.failed("A large picture is not read") }
        try expect(large.type == "image/jpeg" && large.width == 2_000 && large.height == 1_125 && read.width == 2_000, "A large one is made smaller: \(large.width) × \(large.height)")
        try expect(AIPicture(try image(40, 30, as: .tiff))?.type == "image/jpeg", "Other kinds are converted")
        try expect(AIPicture(Data("no picture".utf8)) == nil && AIPicture(Data()) == nil, "Anything else is none")
        try expect(large.tokens > 2_500 && large.tokens < 4_801 && kept.tokens < 100, "Its size says what it costs")
    }

    private static func checkPayloads(_ expect: (Bool, String) throws -> Void) throws {
        guard let picture = AIPicture(try image(30, 20, as: .png)), let data = picture.data else { throw TestFailure.failed("No picture") }
        let message = AIMessage.user(text: "What is this?", attachments: [attachment(picture, text: "Total 12")])
        let base64 = data.base64EncodedString()

        let anthropic = message.anthropicMessagePayload()?["content"] as? [[String: Any]] ?? []
        let source = anthropic.first?["source"] as? [String: Any]
        try expect(anthropic.count == 2 && source?["media_type"] as? String == "image/png" && source?["data"] as? String == base64, "Anthropic gets the picture, then the question")
        try expect(anthropic.last?["text"] as? String == "What is this?", "And no text from it")

        let openAI = message.openAIMessagePayload()["content"] as? [[String: Any]] ?? []
        let address = (openAI.last?["image_url"] as? [String: Any])?["url"] as? String
        try expect(openAI.count == 2 && address == "data:image/png;base64,\(base64)", "OpenAI gets it as an address")

        let responses = ChatGPTProvider.shared.buildResponsesInput(from: [message]).inputItems.first?["content"] as? [[String: Any]] ?? []
        try expect(responses.map { $0["type"] as? String } == ["input_text", "input_image"], "So does ChatGPT")

        let alone = AIMessage.user(text: "", attachments: [attachment(picture)])
        try expect((alone.anthropicMessagePayload()?["content"] as? [[String: Any]])?.count == 1, "A picture can go without a word")
        try expect(AITokenEstimator.estimateTokenCount(for: alone) >= picture.tokens, "And counts")
        var history: [[String: Any]] = [message.openAIMessagePayload(), ["role": "tool", "content": "found"]]
        let long = AIMessage.user(text: "", attachments: [attachment(AIPicture(try image(1_900, 1_900, as: .png)))])
        history.append(long.openAIMessagePayload())
        try expect(!AIToolHistoryTrimmer.trim(&history, toFit: 8_000), "The letters of a picture are not counted as text")
    }

    private static func checkText(_ expect: (Bool, String) throws -> Void) throws {
        guard let picture = AIPicture(try image(30, 20, as: .png)) else { throw TestFailure.failed("No picture") }
        let blind = AIMessage.user(text: "What is this?", attachments: [attachment(nil, text: "Total 12")])
        let text = blind.openAIMessagePayload()["content"] as? String ?? ""
        try expect(text.hasPrefix("What is this?") && text.hasSuffix("Total 12"), "A model that cannot see gets the text in it: \(text)")
        let empty = AIMessage.user(text: "Look", attachments: [attachment(nil)]).serializedTextForProvider()
        try expect(empty.contains("Bill.png") && empty.contains("cannot be shown"), "And is told when there is none")

        let note = AIMessageAttachment(type: .text, displayText: "Note", fullContent: "A note", ocrText: nil, sourceItemId: nil)
        var chat = AIConversation(provider: .anthropic, model: "test", messages: [.user(text: "Both", attachments: [note, attachment(picture), attachment(picture)])])
        chat.messages[0].content.context = "Monday"
        let sent = AICompactService.messages(for: chat, instructions: "Help.")
        let content = sent[1].anthropicMessagePayload()?["content"] as? [[String: Any]] ?? []
        let written = content.last?["text"] as? String ?? ""
        try expect(content.count == 3 && written.contains("A note") && written.contains("Monday"), "Pictures stay when Deck adds something to the message")
        try expect(written.components(separatedBy: "A note").count == 2, "And nothing is sent twice")
    }

    private static func checkSaving(_ expect: (Bool, String) throws -> Void) throws {
        guard let picture = AIPicture(try image(30, 20, as: .png)) else { throw TestFailure.failed("No picture") }
        var chat = AIConversation(provider: .anthropic, model: "test", messages: [.user(text: "", attachments: [attachment(picture)]), .assistant(text: "A red bill.\nMore")])
        let file = try JSONEncoder().encode(chat)
        try expect(!String(decoding: file, as: UTF8.self).contains(picture.base64), "The chat's file does not hold the picture")
        let read = try JSONDecoder().decode(AIConversation.self, from: file).messages[0].content.attachments[0]
        try expect(read.picture == picture && read.picture?.data == nil && !read.isSeen, "But says what it is")
        try expect(chat.title == "A red bill.", "A chat that begins with a picture is named by the answer: \(chat.title)")
        chat.releasePictures()
        try expect(chat.messages[0].seenPictures.isEmpty, "A saved picture can be let go")
    }

    private static func checkErrors(_ expect: (Bool, String) throws -> Void) throws {
        let refusals = [
            AIProviderError.httpStatus(400, #"{"error":{"message":"unknown variant `image_url`, expected `text`"}}"#),
            .httpStatus(404, #"{"error":{"message":"No endpoints found that support image input"}}"#),
            .httpStatus(400, #"{"error":"this model is missing data required for image input"}"#)
        ]
        try expect(refusals.allSatisfy(\.isAboutPictures), "A model that cannot see is recognized")
        try expect(!AIProviderError.httpStatus(400, "context length").isAboutPictures && !AIProviderError.httpStatus(401, "image").isAboutPictures, "Other errors are not that")
    }
}
