// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Writes large template item data / previewData to disk (not into UserDefaults)

import Foundation

/// Writes template item payloads to Application Support; encrypted in secure mode.
final class TemplatePayloadStore {
    static let shared = TemplatePayloadStore()

    private let fileManager = FileManager.default
    private let ioLock = NSLock()

    private init() {}

    private var rootDirectory: URL {
        let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport.appendingPathComponent("Deck", isDirectory: true)
            .appendingPathComponent("TemplateItems", isDirectory: true)
    }

    private func dataURL(for id: UUID) -> URL {
        rootDirectory.appendingPathComponent("\(id.uuidString).data", isDirectory: false)
    }

    private func previewURL(for id: UUID) -> URL {
        rootDirectory.appendingPathComponent("\(id.uuidString).preview", isDirectory: false)
    }

    private func ensureDirectory() throws {
        try fileManager.createDirectory(at: rootDirectory, withIntermediateDirectories: true)
        try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: rootDirectory.path)
    }

    func savePayload(for id: UUID, data: Data, previewData: Data?) throws {
        ioLock.lock()
        defer { ioLock.unlock() }

        try ensureDirectory()

        let toWriteData: Data
        if DeckUserDefaults.securityModeEnabled {
            guard let enc = SecurityService.shared.encrypt(data) else {
                throw TemplatePayloadStoreError.encryptionFailed
            }
            toWriteData = enc
        } else {
            toWriteData = data
        }

        let dataURL = dataURL(for: id)
        let tmp = dataURL.appendingPathExtension("tmp")
        try toWriteData.write(to: tmp, options: .atomic)
        if fileManager.fileExists(atPath: dataURL.path) {
            try fileManager.removeItem(at: dataURL)
        }
        try fileManager.moveItem(at: tmp, to: dataURL)
        try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: dataURL.path)

        let previewURL = previewURL(for: id)
        if let previewData, !previewData.isEmpty {
            let prevWrite: Data
            if DeckUserDefaults.securityModeEnabled {
                guard let enc = SecurityService.shared.encrypt(previewData) else {
                    throw TemplatePayloadStoreError.encryptionFailed
                }
                prevWrite = enc
            } else {
                prevWrite = previewData
            }
            let ptmp = previewURL.appendingPathExtension("tmp")
            try prevWrite.write(to: ptmp, options: .atomic)
            if fileManager.fileExists(atPath: previewURL.path) {
                try fileManager.removeItem(at: previewURL)
            }
            try fileManager.moveItem(at: ptmp, to: previewURL)
            try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: previewURL.path)
        } else if fileManager.fileExists(atPath: previewURL.path) {
            try fileManager.removeItem(at: previewURL)
        }
    }

    /// Reads a payload; if decryption fails, falls back to plaintext (compat with files written when secure mode was off)
    func loadPayload(for id: UUID) -> (data: Data, previewData: Data?)? {
        ioLock.lock()
        defer { ioLock.unlock() }

        let dataURL = dataURL(for: id)
        guard fileManager.fileExists(atPath: dataURL.path),
              let rawData = try? Data(contentsOf: dataURL),
              !rawData.isEmpty else {
            return nil
        }

        let data: Data
        if DeckUserDefaults.securityModeEnabled {
            if let dec = SecurityService.shared.decryptSilently(rawData) {
                data = dec
            } else {
                data = rawData
            }
        } else {
            data = rawData
        }

        let previewURL = previewURL(for: id)
        var preview: Data?
        if fileManager.fileExists(atPath: previewURL.path),
           let rawPrev = try? Data(contentsOf: previewURL),
           !rawPrev.isEmpty {
            if DeckUserDefaults.securityModeEnabled {
                preview = SecurityService.shared.decryptSilently(rawPrev) ?? rawPrev
            } else {
                preview = rawPrev
            }
        }

        return (data, preview)
    }

    func deletePayload(for id: UUID) {
        ioLock.lock()
        defer { ioLock.unlock() }

        let d = dataURL(for: id)
        let p = previewURL(for: id)
        try? fileManager.removeItem(at: d)
        try? fileManager.removeItem(at: p)
    }
}

enum TemplatePayloadStoreError: Error {
    case encryptionFailed
}
