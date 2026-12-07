// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import AppKit

extension IDEAnchorService {
    func captureSublimeSessionAnchor(
        bundleId: String,
        focusedWindow: AXUIElement?,
        mainWindow: AXUIElement?
    ) -> SourceAnchor? {
        let focusedWindowTitle = sublimeWindowTitle(from: focusedWindow)
            ?? sublimeWindowTitle(from: mainWindow)

        guard let location = Self.loadSublimeSelectedLocation(focusedWindowTitle: focusedWindowTitle),
              let filePath = filePathIfExists(location.filePath) else {
            return nil
        }

        let lineColumn = Self.sublimeLineColumn(filePath: filePath, textPoint: location.textPoint)

        return SourceAnchor(
            ide: .sublime,
            filePath: filePath,
            line: lineColumn?.line,
            column: lineColumn?.column,
            sourceBundleId: bundleId,
            captureMethod: location.windowTitleMatched ? "sublime_session_ax_title" : "sublime_session",
            capturedAt: Int64(Date().timeIntervalSince1970),
            openHint: nil
        )
    }

    // MARK: - Sublime Text session capture

    struct SublimeSessionLocation: Equatable {
        let filePath: String
        let textPoint: Int?
        let windowTitleMatched: Bool
    }

    private struct SublimeSession: Decodable {
        let windows: [SublimeSessionWindow]
    }

    private struct SublimeSessionWindow: Decodable {
        let selectedGroup: Int?
        let groups: [SublimeSessionGroup]

        private enum CodingKeys: String, CodingKey {
            case selectedGroup = "selected_group"
            case groups
        }
    }

    private struct SublimeSessionGroup: Decodable {
        let sheets: [SublimeSessionSheet]
    }

    private struct SublimeSessionSheet: Decodable {
        let file: String?
        let selected: Bool?
        let settings: SublimeSessionSheetSettings?
    }

    private struct SublimeSessionSheetSettings: Decodable {
        let selection: [[Int]]?
    }

    static func parseSublimeSessionLocation(
        data: Data,
        focusedWindowTitle: String?
    ) -> SublimeSessionLocation? {
        guard let session = try? JSONDecoder().decode(SublimeSession.self, from: data) else {
            return nil
        }

        var fallback: SublimeSessionLocation?

        for window in session.windows {
            let selectedGroupIndex = window.selectedGroup ?? 0
            guard window.groups.indices.contains(selectedGroupIndex) else {
                continue
            }

            let selectedGroup = window.groups[selectedGroupIndex]
            let selectedSheets = selectedGroup.sheets.filter { $0.selected == true }
            let sheets = selectedSheets.isEmpty ? selectedGroup.sheets : selectedSheets

            for sheet in sheets {
                guard let rawFile = sheet.file?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !rawFile.isEmpty else {
                    continue
                }

                let textPoint = Self.primarySublimeTextPoint(from: sheet.settings?.selection)
                let titleMatched = Self.sublimeWindowTitle(focusedWindowTitle, matches: rawFile)
                let location = SublimeSessionLocation(
                    filePath: rawFile,
                    textPoint: textPoint,
                    windowTitleMatched: titleMatched
                )

                if titleMatched {
                    return location
                }

                fallback = location
            }
        }

        return fallback
    }

    static func lineColumnForSublimeTextPoint(_ textPoint: Int, in contents: String) -> (line: Int, column: Int)? {
        guard textPoint >= 0 else { return nil }

        var line = 1
        var column = 1
        var consumed = 0
        var previousWasCarriageReturn = false

        for scalar in contents.unicodeScalars {
            guard consumed < textPoint else { break }
            consumed += 1

            if scalar == "\n" {
                if previousWasCarriageReturn {
                    previousWasCarriageReturn = false
                    continue
                }
                line += 1
                column = 1
            } else if scalar == "\r" {
                line += 1
                column = 1
                previousWasCarriageReturn = true
            } else {
                column += 1
                previousWasCarriageReturn = false
            }
        }

        guard consumed == textPoint else { return nil }
        return (line, column)
    }

    private static func primarySublimeTextPoint(from selection: [[Int]]?) -> Int? {
        guard let firstSelection = selection?.first,
              let anchor = firstSelection.first else {
            return nil
        }

        let active = firstSelection.count > 1 ? firstSelection[1] : anchor
        return max(0, min(anchor, active))
    }

    private static func sublimeWindowTitle(_ title: String?, matches filePath: String) -> Bool {
        guard let title = title?.trimmingCharacters(in: .whitespacesAndNewlines),
              !title.isEmpty else {
            return false
        }

        let fileURL = URL(fileURLWithPath: filePath)
        let fileName = fileURL.lastPathComponent
        guard !fileName.isEmpty else { return false }

        if title == fileName || title == filePath {
            return true
        }

        let lowerTitle = title.lowercased()
        return lowerTitle.contains(fileName.lowercased())
            || lowerTitle.contains(filePath.lowercased())
    }

    private func sublimeWindowTitle(from element: AXUIElement?) -> String? {
        guard let element else { return nil }
        return axCopyAttribute(element, kAXTitleAttribute as CFString) as? String
    }

    private static func loadSublimeSelectedLocation(focusedWindowTitle: String?) -> SublimeSessionLocation? {
        for url in sublimeSessionFileURLs() {
            guard let data = boundedDataContents(
                of: url,
                maxBytes: maxSublimeSessionBytes
            ) else {
                continue
            }
            if let location = parseSublimeSessionLocation(
                data: data,
                focusedWindowTitle: focusedWindowTitle
            ) {
                return location
            }
        }
        return nil
    }

    private static func sublimeSessionFileURLs() -> [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let roots = [
            home.appendingPathComponent("Library/Application Support/Sublime Text/Local"),
            home.appendingPathComponent("Library/Application Support/Sublime Text 3/Local")
        ]
        let fileNames = [
            "Auto Save Session.sublime_session",
            "Session.sublime_session"
        ]

        return roots.flatMap { root in
            fileNames.map { root.appendingPathComponent($0) }
        }
    }

    private static func sublimeLineColumn(filePath: String, textPoint: Int?) -> (line: Int, column: Int)? {
        guard let textPoint else { return nil }
        let fileURL = URL(fileURLWithPath: filePath)
        guard let data = boundedDataContents(of: fileURL, maxBytes: maxSublimeLineScanBytes),
              let contents = String(data: data, encoding: .utf8) else {
            return nil
        }
        return lineColumnForSublimeTextPoint(textPoint, in: contents)
    }

    private static func boundedDataContents(of url: URL, maxBytes: Int) -> Data? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let fileSize = attributes[.size] as? NSNumber,
              fileSize.intValue <= maxBytes else {
            return nil
        }
        return try? Data(contentsOf: url, options: [.mappedIfSafe])
    }
}
