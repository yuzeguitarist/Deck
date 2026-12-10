// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Pure archive entry parser and safety validator for LAN transfer ZIP archives (N10).
// Fails closed on truncated listings, unparseable entries, APFS case/Unicode collisions,
// symlink-prefix traversal, and zip bombs.

import Foundation

nonisolated enum LANArchivePolicy {
    static let maxEntryCount = 10_000
    static let maxTotalUncompressedBytes: Int64 = 2 * 1024 * 1024 * 1024 // 2 GiB
    static let maxZipInfoCaptureBytes = 16 * 1024 * 1024 // 16 MiB

    struct Entry: Equatable, Sendable {
        let rawPath: String
        let normalizedPath: String
        let canonicalAPFSPath: String
        let uncompressedBytes: Int64
        let isSymbolicLink: Bool
    }

    enum ValidationError: LocalizedError, Equatable {
        case truncatedListing
        case unparseableEntry(String)
        case unsupportedFileType(String)
        case emptyArchive
        case unsafePath(String)
        case pathTraversal(String)
        case duplicatePath(String)
        case symlinkTraversal(String)
        case tooManyEntries(Int)
        case archiveTooLarge(Int64)

        var errorDescription: String? {
            switch self {
            case .truncatedListing:
                return "Archive listing exceeded maximum inspection size"
            case .unparseableEntry(let line):
                return "Unparseable archive listing entry: \(line.prefix(120))"
            case .unsupportedFileType(let permissions):
                return "Unsupported archive entry type: \(permissions)"
            case .emptyArchive:
                return "Archive contains no entries"
            case .unsafePath(let path):
                return "Unsafe archive entry path: \(path)"
            case .pathTraversal(let path):
                return "Archive entry contains path traversal: \(path)"
            case .duplicatePath(let path):
                return "Archive contains colliding entry path: \(path)"
            case .symlinkTraversal(let path):
                return "Archive entry would be written through a symlink: \(path)"
            case .tooManyEntries(let count):
                return "Archive entry count \(count) exceeds limit (\(maxEntryCount))"
            case .archiveTooLarge(let bytes):
                return "Archive uncompressed size \(bytes) exceeds limit (\(maxTotalUncompressedBytes))"
            }
        }
    }

    private enum ParsePhase {
        case beforeEntries
        case inEntries
        case afterSummary
    }

    private static let summaryLinePattern = try? NSRegularExpression(
        pattern: #"^\d+\s+files?,\s+\d+\s+bytes uncompressed,\s+\d+\s+bytes compressed:\s+-?[0-9.]+%$"#
    )

    /// Parses `zipinfo -l` output strictly, failing closed on truncation, symlinks, or unparseable lines.
    static func parseZipInfoLongListing(_ output: String, wasTruncated: Bool) throws -> [Entry] {
        guard !wasTruncated else {
            throw ValidationError.truncatedListing
        }

        var entries: [Entry] = []
        var totalBytes: Int64 = 0
        var phase: ParsePhase = .beforeEntries

        for rawLine in output.split(whereSeparator: \.isNewline) {
            let line = String(rawLine)
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }

            switch phase {
            case .beforeEntries:
                if trimmed.hasPrefix("Archive:") || trimmed.hasPrefix("Zip file size:") {
                    continue
                }
                if trimmed == "Empty zipfile." {
                    phase = .afterSummary
                    continue
                }
                phase = .inEntries
            case .inEntries:
                if isStrictSummaryLine(trimmed) {
                    phase = .afterSummary
                    continue
                }
            case .afterSummary:
                throw ValidationError.unparseableEntry(trimmed)
            }

            let parts = line.split(separator: " ", maxSplits: 9, omittingEmptySubsequences: true)
            guard parts.count == 10 else {
                throw ValidationError.unparseableEntry(trimmed)
            }

            let permissions = String(parts[0])
            guard permissions.count == 10, let kind = permissions.first else {
                throw ValidationError.unparseableEntry(trimmed)
            }
            // Disallow symlinks and special device/FIFO entries completely in LAN archives to prevent
            // chained-symlink and extraction-time escapes (N10).
            guard kind == "-" || kind == "d" else {
                throw ValidationError.unsupportedFileType(permissions)
            }

            guard let uncompressedBytes = Int64(parts[3]), uncompressedBytes >= 0 else {
                throw ValidationError.unparseableEntry(trimmed)
            }

            let rawPath = String(parts[9])
            let normalizedPath = try normalizeArchiveEntryPath(rawPath)
            let canonicalAPFSPath = canonicalizeForAPFS(normalizedPath)

            entries.append(
                Entry(
                    rawPath: rawPath,
                    normalizedPath: normalizedPath,
                    canonicalAPFSPath: canonicalAPFSPath,
                    uncompressedBytes: uncompressedBytes,
                    isSymbolicLink: false
                )
            )

            guard entries.count <= maxEntryCount else {
                throw ValidationError.tooManyEntries(entries.count)
            }

            let (nextTotal, overflow) = totalBytes.addingReportingOverflow(uncompressedBytes)
            guard !overflow, nextTotal <= maxTotalUncompressedBytes else {
                throw ValidationError.archiveTooLarge(overflow ? Int64.max : nextTotal)
            }
            totalBytes = nextTotal
        }

        try validateEntries(entries)
        return entries
    }

    static func validateEntries(_ entries: [Entry]) throws {
        guard !entries.isEmpty else {
            throw ValidationError.emptyArchive
        }
        guard entries.count <= maxEntryCount else {
            throw ValidationError.tooManyEntries(entries.count)
        }

        var totalBytes: Int64 = 0
        var seenCanonicalPaths = Set<String>()
        seenCanonicalPaths.reserveCapacity(entries.count)

        for entry in entries {
            guard !entry.isSymbolicLink else {
                throw ValidationError.symlinkTraversal(entry.rawPath)
            }
            let (nextTotal, overflow) = totalBytes.addingReportingOverflow(entry.uncompressedBytes)
            guard !overflow, nextTotal <= maxTotalUncompressedBytes else {
                throw ValidationError.archiveTooLarge(overflow ? Int64.max : nextTotal)
            }
            totalBytes = nextTotal

            guard seenCanonicalPaths.insert(entry.canonicalAPFSPath).inserted else {
                throw ValidationError.duplicatePath(entry.rawPath)
            }
        }
    }

    static func normalizeArchiveEntryPath(_ rawPath: String) throws -> String {
        let normalized = rawPath
            .trimmingCharacters(in: CharacterSet(charactersIn: "\r\n"))
            .replacingOccurrences(of: "\\", with: "/")

        if normalized.isEmpty ||
            normalized.hasPrefix("/") ||
            normalized.hasPrefix("~") ||
            normalized.contains("\0") {
            throw ValidationError.unsafePath(rawPath)
        }

        let components = normalized.split(separator: "/", omittingEmptySubsequences: true)
        if components.isEmpty ||
            components.contains(".") ||
            components.contains("..") {
            throw ValidationError.pathTraversal(rawPath)
        }

        return components.joined(separator: "/")
    }

    /// Canonicalizes an archive path for macOS case-insensitive / Unicode-normalizing filesystems (APFS/HFS+).
    static func canonicalizeForAPFS(_ normalizedPath: String) -> String {
        normalizedPath.precomposedStringWithCanonicalMapping.lowercased()
    }

    private static func isStrictSummaryLine(_ trimmedLine: String) -> Bool {
        guard let first = trimmedLine.first, first.isASCII && first.isNumber else {
            return false
        }
        guard let regex = summaryLinePattern else { return false }
        let range = NSRange(trimmedLine.startIndex..<trimmedLine.endIndex, in: trimmedLine)
        return regex.firstMatch(in: trimmedLine, options: [], range: range) != nil
    }
}
