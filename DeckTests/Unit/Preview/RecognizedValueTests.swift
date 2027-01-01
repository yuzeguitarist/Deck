// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import Testing

@Suite("Values recognized in a text")
struct RecognizedValueTests {
    private func analysis(emails: [String] = [], urls: [String] = [], phones: [String] = [], addresses: [String] = []) -> SmartTextService.DetectionResult {
        .init(
            emails: emails, urls: urls.compactMap(URL.init(string:)), phones: phones, codeLanguage: nil, ipAddresses: addresses, hashtags: [],
            mentions: [], jwt: nil
        )
    }

    @Test("Every value appears once, the result first")
    func eachOnce() {
        let found = analysis(emails: ["a@b.co", "a@b.co"], urls: ["mailto:a@b.co", "https://b.co"], phones: ["+86 138 0013 8000"], addresses: ["10.0.0.1"])
        #expect(RecognizedValue.all(in: found, result: "42").map(\.text) == ["42", "a@b.co", "+86 138 0013 8000", "https://b.co", "10.0.0.1"])
        #expect(RecognizedValue.all(in: nil, result: nil).isEmpty)
    }

    @Test("A text that is only the value is told from one that contains it")
    func onlyTheValue() {
        let value = RecognizedValue(kind: .email, text: "a@b.co")
        #expect(value.isAll(of: " a@b.co\n"))
        #expect(!value.isAll(of: "Write to a@b.co"))
        #expect(RecognizedValue(kind: .result, text: "42").isAll(of: "6 * 7"))
    }

    @Test("A value opens in the app for it")
    func opens() {
        #expect(RecognizedValue(kind: .phone, text: "+86 138-0013 8000").url?.absoluteString == "tel:+8613800138000")
        #expect(RecognizedValue(kind: .email, text: "a@b.co").url?.absoluteString == "mailto:a@b.co")
        #expect(RecognizedValue(kind: .ipAddress, text: "10.0.0.1").url == nil)
    }
}
