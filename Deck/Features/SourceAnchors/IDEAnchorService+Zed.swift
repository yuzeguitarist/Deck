// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

extension IDEAnchorService {
    func captureZedPasteboardAnchor(pasteboard: NSPasteboard, bundleId: String) -> SourceAnchor? {
        guard let metadata = zedMetadataString(from: pasteboard),
              let location = Self.parseZedClipboardLocation(metadataString: metadata),
              let filePath = filePathIfExists(location.filePath) else {
            return nil
        }

        return SourceAnchor(
            ide: .zed,
            filePath: filePath,
            line: location.line,
            column: nil,
            sourceBundleId: bundleId,
            captureMethod: "zed_metadata",
            capturedAt: Int64(Date().timeIntervalSince1970),
            openHint: nil
        )
    }

    // MARK: - Zed clipboard metadata capture

    struct ZedClipboardLocation: Equatable {
        let filePath: String
        let line: Int?
    }

    private struct ZedClipboardSelection: Decodable {
        let filePath: String?
        let lineRange: ZedLineRange?

        private enum CodingKeys: String, CodingKey {
            case filePath = "file_path"
            case lineRange = "line_range"
        }
    }

    private struct ZedLineRange: Decodable {
        let start: Int
        let end: Int?

        private enum CodingKeys: String, CodingKey {
            case start
            case end
        }

        init(from decoder: Decoder) throws {
            if let keyed = try? decoder.container(keyedBy: CodingKeys.self) {
                start = try keyed.decode(Int.self, forKey: .start)
                end = try keyed.decodeIfPresent(Int.self, forKey: .end)
                return
            }

            var unkeyed = try decoder.unkeyedContainer()
            start = try unkeyed.decode(Int.self)
            end = try? unkeyed.decode(Int.self)
        }
    }

    static func parseZedClipboardLocation(metadataString: String?) -> ZedClipboardLocation? {
        guard let metadataString,
              let data = metadataString.data(using: .utf8) else {
            return nil
        }

        let decoder = JSONDecoder()
        let selections: [ZedClipboardSelection]
        if let decoded = try? decoder.decode([ZedClipboardSelection].self, from: data) {
            selections = decoded
        } else if let decoded = try? decoder.decode(ZedClipboardSelection.self, from: data) {
            selections = [decoded]
        } else {
            return nil
        }

        for selection in selections {
            guard let filePath = selection.filePath?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !filePath.isEmpty else {
                continue
            }

            let line = selection.lineRange.flatMap { range -> Int? in
                guard range.start >= 0 else { return nil }
                let (line1, overflow) = range.start.addingReportingOverflow(1)
                guard !overflow, line1 > 0 else { return nil }
                return line1
            }

            return ZedClipboardLocation(filePath: filePath, line: line)
        }

        return nil
    }

    private func zedMetadataString(from pasteboard: NSPasteboard) -> String? {
        guard let items = pasteboard.pasteboardItems else { return nil }

        for item in items {
            if let metadata = item.string(forType: zedMetadataType),
               metadata.utf8.count <= Self.maxZedMetadataBytes {
                return metadata
            }

            guard let data = item.data(forType: zedMetadataType),
                  data.count <= Self.maxZedMetadataBytes else {
                continue
            }

            if let metadata = String(data: data, encoding: .utf8) {
                return metadata
            }
        }

        return nil
    }
}
