// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

/// Something in a text that is of use by itself, such as an address or the result of a calculation.
nonisolated struct RecognizedValue: Hashable, Sendable {
    enum Kind: Sendable {
        case result, email, phone, link, ipAddress
    }

    let kind: Kind
    let text: String

    /// Everything in the text once, in the order of its use.
    static func all(in analysis: SmartTextService.DetectionResult?, result: String?) -> [RecognizedValue] {
        var values = result.map { [RecognizedValue(kind: .result, text: $0)] } ?? []
        if let analysis {
            values += analysis.emails.map { .init(kind: .email, text: $0) }
            values += analysis.phones.map { .init(kind: .phone, text: $0) }
            // An address is found as a link as well.
            values += analysis.urls.filter { $0.scheme != "mailto" && $0.scheme != "tel" }.map { .init(kind: .link, text: $0.absoluteString) }
            values += analysis.ipAddresses.map { .init(kind: .ipAddress, text: $0) }
        }
        var known: Set<RecognizedValue> = []
        return values.filter { known.insert($0).inserted }
    }

    /// Whether the text is this and nothing else, so that showing both would say it twice. A result is only
    /// found for a text that is nothing but a calculation.
    func isAll(of text: String) -> Bool {
        kind == .result || text.trimmingCharacters(in: .whitespacesAndNewlines) == self.text
    }

    /// Opens it in the app for it: a new mail, a call or the page.
    var url: URL? {
        switch kind {
        case .email: URL(string: "mailto:\(text)")
        case .phone: URL(string: "tel:\(text.filter { $0.isNumber || $0 == "+" })")
        case .link: URL(string: text)
        case .result, .ipAddress: nil
        }
    }
}
