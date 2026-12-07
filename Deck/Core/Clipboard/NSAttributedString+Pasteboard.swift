// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

extension NSAttributedString {
    nonisolated convenience init?(with data: Data?, type: NSPasteboard.PasteboardType) {
        guard let data = data else { return nil }

        do {
            switch type {
            case .rtf:
                let value = try NSAttributedString(
                    data: data,
                    options: [.documentType: NSAttributedString.DocumentType.rtf],
                    documentAttributes: nil
                )
                self.init(attributedString: value)
            case .rtfd, .flatRTFD:
                let value = try NSAttributedString(
                    data: data,
                    options: [.documentType: NSAttributedString.DocumentType.rtfd],
                    documentAttributes: nil
                )
                self.init(attributedString: value)
            case .string:
                guard let str = String(data: data, encoding: .utf8) else {
                    return nil
                }
                self.init(string: str)
            default:
                return nil
            }
        } catch {
            return nil
        }
    }
    
    nonisolated func toData(with type: NSPasteboard.PasteboardType) -> Data? {
        switch type {
        case .rtf:
            return try? data(from: NSRange(location: 0, length: length),
                            documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
        case .rtfd, .flatRTFD:
            return try? data(from: NSRange(location: 0, length: length),
                            documentAttributes: [.documentType: NSAttributedString.DocumentType.rtfd])
        default:
            return string.data(using: .utf8)
        }
    }
}
