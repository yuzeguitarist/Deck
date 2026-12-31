// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import AppKit
import UniformTypeIdentifiers

final class DataExportService {
    static let shared = DataExportService()
    
    /// Temp file URL of the export in progress (for cleanup).
    private var currentExportTempURL: URL?
    /// Record count of the last export (for display).
    private var lastExportedCount: Int = 0
    
    private init() {
        cleanupExportTempDirectory()
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.cleanupTempFile()
            }
        }
    }

    private func cleanupTempFile() {
        guard let url = currentExportTempURL else { return }
        try? FileManager.default.removeItem(at: url)
        currentExportTempURL = nil
        log.debug("Cleaned up export temp file")
    }

    /// Cleans up export temp directories left over from earlier runs, at launch.
    private func cleanupExportTempDirectory() {
        guard let containerURL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return
        }
        let privateTempDir = containerURL.appendingPathComponent("Deck/ExportTemp", isDirectory: true)
        guard FileManager.default.fileExists(atPath: privateTempDir.path) else { return }
        let contents = (try? FileManager.default.contentsOfDirectory(at: privateTempDir, includingPropertiesForKeys: nil)) ?? []
        for url in contents {
            try? FileManager.default.removeItem(at: url)
        }
    }
    
    /// Returns a secure temp directory (prefers the app-private one).
    private func getSecureTempDirectory() -> URL {
        if let containerURL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            let privateTempDir = containerURL.appendingPathComponent("Deck/ExportTemp", isDirectory: true)
            try? FileManager.default.createDirectory(at: privateTempDir, withIntermediateDirectories: true)
            return privateTempDir
        }
        return FileManager.default.temporaryDirectory
    }
    
    // MARK: - Export Format
    
    nonisolated struct Archive: Decodable {
        static let version = 1
        private enum CodingKeys: CodingKey { case version, exportDate, items }
        private enum ItemKeys: CodingKey { case uniqueId }

        struct Entry {
            let uniqueId: String
            let decoder: Decoder

            func read() throws -> ExportItem { try ExportItem(from: decoder) }
        }

        let entries: [Entry]

        init(from decoder: Decoder) throws {
            let root = try decoder.container(keyedBy: CodingKeys.self)
            guard try root.decode(Int.self, forKey: .version) == Self.version else { throw ExportError.invalidFormat }
            _ = try root.decode(Date.self, forKey: .exportDate)
            var items = try root.nestedUnkeyedContainer(forKey: .items)
            var index: [Entry] = []
            index.reserveCapacity(items.count ?? 0)
            while !items.isAtEnd {
                let row = try items.superDecoder()
                let id = try row.container(keyedBy: ItemKeys.self).decode(String.self, forKey: .uniqueId)
                index.append(Entry(uniqueId: id, decoder: row))
            }
            // Backups list the newest row first. SQLite assigns the larger row ID to the later insert.
            entries = index.reversed()
        }

        static func read(from url: URL) throws -> Archive {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return try decoder.decode(Archive.self, from: Data(contentsOf: url, options: .mappedIfSafe))
        }
    }

    nonisolated struct ExportItem: Codable, Sendable {
        let uniqueId: String
        let type: String
        let itemType: String
        let data: Data
        let previewData: Data?
        let representationData: Data?
        let timestamp: Int64
        let appPath: String
        let appName: String
        let customTitle: String?
        let sourceAnchor: SourceAnchor?
        let searchText: String
        let contentLength: Int
        let tagId: Int
        let isTemporary: Bool?
        /// Received via local LAN sharing (optional; treated as false when absent in older export files).
        let receivedFromLAN: Bool?
        // Marks a large image (used to rebuild the blob on import)
        let isLargeBlob: Bool?
    }
    
    // MARK: - Export
    
    func exportData(completion: @escaping (Result<URL, Error>) -> Void) {
        exportDataInternal(targetURL: nil, completion: completion)
    }

    func exportData(to targetURL: URL, completion: @escaping (Result<URL, Error>) -> Void) {
        exportDataInternal(targetURL: targetURL, completion: completion)
    }

    private static func makeStagingExportURL(for outputURL: URL) -> URL {
        let directory = outputURL.deletingLastPathComponent()
        let name = ".\(outputURL.lastPathComponent).\(UUID().uuidString).tmp"
        return directory.appendingPathComponent(name)
    }

    private static func promoteStagingExport(from stagingURL: URL, to outputURL: URL) throws {
        let fileManager = FileManager.default
        if fileManager.fileExists(atPath: outputURL.path) {
            _ = try fileManager.replaceItemAt(outputURL, withItemAt: stagingURL)
        } else {
            try fileManager.moveItem(at: stagingURL, to: outputURL)
        }
    }

    private nonisolated static let lineSeparatorLSEscaped = Data("\\u2028".utf8)
    private nonisolated static let lineSeparatorPSEscaped = Data("\\u2029".utf8)

    private nonisolated static func sanitizeEncodedJSONForIDE(_ data: Data) -> Data {
        guard data.count >= 3 else { return data }

        return data.withUnsafeBytes { rawBuffer in
            let bytes = rawBuffer.bindMemory(to: UInt8.self)
            guard let base = bytes.baseAddress else { return data }
            let count = bytes.count

            var index = 0
            while index <= count - 3 {
                if base[index] == 0xE2, base[index + 1] == 0x80 {
                    let marker = base[index + 2]
                    if marker == 0xA8 || marker == 0xA9 {
                        return sanitizeEncodedJSONForIDE(data, base: base, count: count, firstSeparatorIndex: index)
                    }
                }
                index += 1
            }

            return data
        }
    }

    private nonisolated static func sanitizeEncodedJSONForIDE(
        _ data: Data,
        base: UnsafePointer<UInt8>,
        count: Int,
        firstSeparatorIndex: Int
    ) -> Data {
        var sanitized = Data()
        sanitized.reserveCapacity(data.count + 32)
        if firstSeparatorIndex > 0 {
            sanitized.append(base, count: firstSeparatorIndex)
        }

        var index = firstSeparatorIndex
        while index < count {
            if index <= count - 3, base[index] == 0xE2, base[index + 1] == 0x80 {
                let marker = base[index + 2]
                if marker == 0xA8 {
                    sanitized.append(lineSeparatorLSEscaped)
                    index += 3
                    continue
                } else if marker == 0xA9 {
                    sanitized.append(lineSeparatorPSEscaped)
                    index += 3
                    continue
                }
            }

            sanitized.append(base[index])
            index += 1
        }

        return sanitized
    }

    private func exportDataInternal(targetURL: URL?, completion: @escaping (Result<URL, Error>) -> Void) {
        // An export goes on after its window closes.
        UnfinishedWork.begin()
        Task { @MainActor in
            defer { UnfinishedWork.end() }
            let isSecurityMode = DeckUserDefaults.securityModeEnabled
            if isSecurityMode {
                let authenticated = await SecurityService.shared.authenticate(reason: NSLocalizedString("验证身份以导出数据", comment: "Authenticate to export data"))
                guard authenticated else {
                    completion(.failure(ExportError.authenticationFailed))
                    return
                }
            }

            cleanupTempFile()

            var stagingURL: URL?
            do {
                let resolvedOutputURL: URL
                if let targetURL {
                    resolvedOutputURL = targetURL
                } else {
                    let tempDir = getSecureTempDirectory()
                    let fileName = "Deck_Export_\(formatDate(Date())).json"
                    let tempURL = tempDir.appendingPathComponent(fileName)
                    resolvedOutputURL = tempURL
                    currentExportTempURL = tempURL
                }

                let resolvedStagingURL = Self.makeStagingExportURL(for: resolvedOutputURL)
                stagingURL = resolvedStagingURL
                try? FileManager.default.removeItem(at: resolvedStagingURL)

                let exportedCount = try await Task.detached(priority: .utility) {
                    try await Self.exportLargeDataset(to: resolvedStagingURL)
                }.value

                try Self.promoteStagingExport(from: resolvedStagingURL, to: resolvedOutputURL)
                lastExportedCount = exportedCount
                completion(.success(resolvedOutputURL))
            } catch {
                if let stagingURL {
                    try? FileManager.default.removeItem(at: stagingURL)
                }
                if targetURL == nil, let tempURL = currentExportTempURL {
                    try? FileManager.default.removeItem(at: tempURL)
                    currentExportTempURL = nil
                } else if targetURL != nil {
                    // If exporting to the target file fails, keep the user's existing backup and only remove temp intermediates.
                    await log.warn("Export failed, keeping existing file", code: (error as NSError).code)
                }
                lastExportedCount = 0
                completion(.failure(error))
            }
        }
    }

    private nonisolated static func exportLargeDataset(to outputURL: URL) async throws -> Int {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601

        let dateString = Date().ISO8601Format()
        let header = #"{"version":\#(Archive.version),"exportDate":"\#(dateString)","items":["#
        guard let headerData = header.data(using: .utf8) else {
            throw ExportError.invalidFormat
        }
        try headerData.write(to: outputURL)

        try? FileManager.default.setAttributes(
            [.protectionKey: FileProtectionType.complete],
            ofItemAtPath: outputURL.path
        )

        let handle = try FileHandle(forWritingTo: outputURL)
        defer { try? handle.close() }
        try handle.seekToEnd()

        // Bounds per-batch memory on large exports so we do not load too many large images/texts at once.
        let batchSize = 200
        let commaData = Data([UInt8(ascii: ",")])
        let flushThreshold = 1 * 1024 * 1024
        var writeBuffer = Data()
        writeBuffer.reserveCapacity(flushThreshold + 64 * 1024)
        var isFirst = true
        var exportedCount = 0
        var cursorTimestamp: Int64?
        var cursorId: Int64?

        while true {
            let batch = try await DeckSQLManager.shared.fetchExportRowsBeforeCursor(
                limit: batchSize,
                beforeTimestamp: cursorTimestamp,
                beforeId: cursorId
            )
            if batch.rows.isEmpty { break }

            for row in batch.rows {
                let exportItem = ExportItem(
                    uniqueId: row.uniqueId,
                    type: row.pasteboardType,
                    itemType: row.itemType,
                    data: row.data,
                    previewData: row.previewData,
                    representationData: row.representationData,
                    timestamp: row.timestamp,
                    appPath: row.appPath,
                    appName: row.appName,
                    customTitle: row.customTitle,
                    sourceAnchor: row.sourceAnchor,
                    searchText: row.searchText,
                    contentLength: row.contentLength,
                    tagId: row.tagId,
                    isTemporary: row.isTemporary,
                    receivedFromLAN: row.receivedFromLAN,
                    isLargeBlob: row.blobPath != nil
                )
                let encodedData = try encoder.encode(exportItem)
                let data = Self.sanitizeEncodedJSONForIDE(encodedData)
                if !isFirst {
                    writeBuffer.append(commaData)
                }
                writeBuffer.append(data)
                if writeBuffer.count >= flushThreshold {
                    try handle.write(contentsOf: writeBuffer)
                    writeBuffer.removeAll(keepingCapacity: true)
                }
                isFirst = false
                exportedCount += 1
            }

            if batch.rawRowCount < batchSize { break }

            guard let last = batch.rows.last else { break }
            cursorTimestamp = last.timestamp
            cursorId = last.id
        }

        if !writeBuffer.isEmpty {
            try handle.write(contentsOf: writeBuffer)
        }
        try handle.write(contentsOf: Data([UInt8(ascii: "]"), UInt8(ascii: "}"), UInt8(ascii: "\n")]))
        return exportedCount
    }
    
    // MARK: - Import
    
    func importData(from url: URL, completion: @escaping (Result<Int, Error>) -> Void) {
        UnfinishedWork.begin()
        Task {
            defer { UnfinishedWork.end() }
            // Check if security mode is enabled - require authentication
            if DeckUserDefaults.securityModeEnabled {
                let authenticated = await SecurityService.shared.authenticate(reason: NSLocalizedString("验证身份以导入数据", comment: "Authenticate to import data"))
                guard authenticated else {
                    await MainActor.run {
                        completion(.failure(ExportError.authenticationFailed))
                    }
                    return
                }
            }

            do {
                let importedCount = try await DeckSQLManager.shared.importArchive(from: url)

                await DeckDataStore.shared.loadInitialData()

                await MainActor.run {
                    completion(.success(importedCount))
                }
            } catch {
                await MainActor.run {
                    completion(.failure(error))
                }
            }
        }
    }

    private func formatDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd_HHmmss"
        return formatter.string(from: date)
    }
    
    // MARK: - Errors
    
    enum ExportError: LocalizedError {
        case authenticationFailed
        case noData
        case invalidFormat
        
        var errorDescription: String? {
            switch self {
            case .authenticationFailed:
                return NSLocalizedString("身份验证失败", comment: "Authentication failed")
            case .noData:
                return NSLocalizedString("没有可导出的数据", comment: "No data to export")
            case .invalidFormat:
                return NSLocalizedString("文件格式无效", comment: "Invalid file format")
            }
        }
    }
}

// MARK: - Save Panel Helper

extension DataExportService {
    func showExportPanel() {
        let savePanel = NSSavePanel()
        savePanel.allowedContentTypes = [.json]
        savePanel.nameFieldStringValue = "Deck_Export_\(formatDate(Date())).json"
        savePanel.canCreateDirectories = true
        savePanel.title = NSLocalizedString("导出剪贴板历史", comment: "Export clipboard history title")
        savePanel.message = NSLocalizedString("选择保存位置", comment: "Choose export destination")
        
        savePanel.begin { [weak self] response in
            guard response == .OK, let targetURL = savePanel.url else { return }
            
            self?.exportData(to: targetURL) { [weak self] result in
                DispatchQueue.main.async {
                    switch result {
                    case .success(let url):
                        NSWorkspace.shared.selectFile(url.path, inFileViewerRootedAtPath: url.deletingLastPathComponent().path)
                        
                        let alert = NSAlert()
                        alert.messageText = NSLocalizedString("导出成功", comment: "Export success")
                        alert.informativeText = String(
                            format: NSLocalizedString("已导出 %@ 条记录", comment: "Exported record count"),
                            "\(self?.lastExportedCount ?? 0)"
                        )
                        alert.alertStyle = .informational
                        alert.runModal()
                        
                    case .failure(let error):
                        let alert = NSAlert()
                        alert.messageText = NSLocalizedString("导出失败", comment: "Export failed")
                        alert.informativeText = error.localizedDescription
                        alert.alertStyle = .warning
                        alert.runModal()
                    }
                }
            }
        }
    }
    
    func showImportPanel() {
        let openPanel = NSOpenPanel()
        openPanel.allowedContentTypes = [.json]
        openPanel.canChooseFiles = true
        openPanel.canChooseDirectories = false
        openPanel.title = NSLocalizedString("导入剪贴板历史", comment: "Import clipboard history title")
        openPanel.message = NSLocalizedString("选择要导入的 JSON 文件", comment: "Choose JSON file to import")
        
        openPanel.begin { [weak self] response in
            guard response == .OK, let url = openPanel.url else { return }
            
            self?.importData(from: url) { result in
                DispatchQueue.main.async {
                    switch result {
                    case .success(let count):
                        let alert = NSAlert()
                        alert.messageText = NSLocalizedString("导入成功", comment: "Import success")
                        alert.informativeText = String(
                            format: NSLocalizedString("已导入 %@ 条剪贴板记录", comment: "Imported clipboard record count"),
                            "\(count)"
                        )
                        alert.alertStyle = .informational
                        alert.runModal()
                        
                    case .failure(let error):
                        let alert = NSAlert()
                        alert.messageText = NSLocalizedString("导入失败", comment: "Import failed")
                        alert.informativeText = error.localizedDescription
                        alert.alertStyle = .warning
                        alert.runModal()
                    }
                }
            }
        }
    }
}
