// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CryptoKit
import Darwin
public import Foundation

/// The data of a clip that is too large for its record. A file is read a slice at a time and never as a whole.
public enum Original: Sendable {
    case data(Data)
    case file(URL)

    /// Kernel metadata of an open file, used to detect in-place modifications (including same-length edits).
    struct FileStamp: Hashable, Sendable {
        let device: dev_t
        let inode: ino_t
        let size: Int64
        let modifiedSeconds: Int
        let modifiedNanoseconds: Int

        init(_ st: stat) {
            device = st.st_dev
            inode = st.st_ino
            size = Int64(st.st_size)
            modifiedSeconds = st.st_mtimespec.tv_sec
            modifiedNanoseconds = st.st_mtimespec.tv_nsec
        }
    }

    /// In bytes. For a file it comes from the file system, and nothing of the file is read.
    public func size() throws -> Int {
        switch self {
        case .data(let data): return data.count
        case .file(let url):
            guard let size = (try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue else {
                throw CocoaError(.fileReadUnknown)
            }
            return size
        }
    }

    /// Whole-content SHA-256 digest of the original, streamed in fixed-size slices for files.
    public func digest() throws -> Data {
        try OriginalReader(self).digest()
    }

    /// Measures and hashes the original from one open file descriptor, returning nil if it exceeds `maxSize`.
    public func measureAndDigest(maxSize: Int) throws -> (size: Int, digest: Data)? {
        let reader = try OriginalReader(self)
        guard reader.size <= maxSize else { return nil }
        return (reader.size, try reader.digest())
    }

    /// Result of verifying an original's size and whole-content SHA-256 off an actor.
    enum DigestCheck: Sendable {
        case mismatch
        case matched(FileStamp?)
    }

    /// Verifies a file's exact size and SHA-256 off the caller's actor.
    /// Returns `true` if valid, `false` if corrupt/mismatched/unreadable, or `nil` if cancelled.
    @concurrent static func verifyDigest(ofFile url: URL, size: Int, expected: Data) async -> Bool? {
        do {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            return try digest(of: handle, size: size, checkCancellation: true) == expected
        } catch is CancellationError {
            return nil
        } catch {
            return false
        }
    }

    /// Verifies an original's exact size and SHA-256 off the caller's actor, returning its file stamp on success.
    @concurrent static func verifyDigest(of original: Original, expectedSize: Int, expected: Data) async throws -> DigestCheck {
        let reader = try OriginalReader(original)
        guard reader.size == expectedSize else { return .mismatch }
        guard try reader.digest(checkCancellation: true) == expected else { return .mismatch }
        return .matched(reader.fileStamp)
    }

    /// Streams SHA-256 of an open file handle from byte 0, ensuring exact expected length.
    static func digest(of handle: FileHandle, size: Int, checkCancellation: Bool = false) throws -> Data {
        try handle.seek(toOffset: 0)
        var hash = SHA256()
        var total = 0
        while true {
            if checkCancellation { try Task.checkCancellation() }
            let slice: Data? = try autoreleasepool { try handle.read(upToCount: 1 << 20) }
            guard let slice, !slice.isEmpty else { break }
            hash.update(data: slice)
            total += slice.count
            if total > size { throw CocoaError(.fileReadCorruptFile) }
        }
        guard total == size else { throw CocoaError(.fileReadCorruptFile) }
        return Data(hash.finalize())
    }
}

/// Reads slices of an original. A file stays open until the reader is gone.
final class OriginalReader {
    private let data: Data?
    private let handle: FileHandle?
    let size: Int
    /// Metadata recorded when the file was opened; nil for in-memory originals.
    let fileStamp: Original.FileStamp?

    init(_ original: Original) throws {
        switch original {
        case .data(let data):
            (self.data, handle, size, fileStamp) = (data, nil, data.count, nil)
        case .file(let url):
            let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW)
            guard fd >= 0 else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
            var st = stat()
            var pathBuf = [CChar](repeating: 0, count: Int(MAXPATHLEN))
            guard fstat(fd, &st) == 0,
                  (st.st_mode & S_IFMT) == S_IFREG,
                  fcntl(fd, F_GETPATH, &pathBuf) == 0 else {
                Darwin.close(fd)
                throw CocoaError(.fileReadNoPermission)
            }
            let length = pathBuf.firstIndex(of: 0) ?? pathBuf.count
            let openedPath = String(decoding: pathBuf[..<length].map { UInt8(bitPattern: $0) }, as: UTF8.self)
            let expectedPath = Self.expectedCanonicalPath(for: url)
            guard openedPath == expectedPath else {
                Darwin.close(fd)
                throw CocoaError(.fileReadNoPermission)
            }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
            (data, self.handle) = (nil, handle)
            size = Int(st.st_size)
            fileStamp = Original.FileStamp(st)
        }
    }

    private static func expectedCanonicalPath(for url: URL) -> String {
        let standardized = url.standardizedFileURL.path
        if standardized.hasPrefix("/var/") || standardized.hasPrefix("/tmp/") || standardized.hasPrefix("/etc/") {
            return "/private" + standardized
        }
        return standardized
    }

    deinit { try? handle?.close() }

    /// Exactly the bytes of `range`. Throws when the file was truncated or modified in place.
    func read(_ range: Range<Int>) throws -> Data {
        guard range.lowerBound >= 0, range.upperBound <= size else { throw CocoaError(.fileReadCorruptFile) }
        if let data { return data.subdata(in: data.startIndex + range.lowerBound..<data.startIndex + range.upperBound) }
        guard let handle else { throw CocoaError(.fileReadUnknown) }
        try handle.seek(toOffset: UInt64(range.lowerBound))
        let slice = try handle.read(upToCount: range.count) ?? Data()
        guard slice.count == range.count else { throw CocoaError(.fileReadCorruptFile) }
        try verifyUnchanged(handle)
        return slice
    }

    /// Streams SHA-256 over the whole reader while checking that a file is not modified during the read.
    func digest(checkCancellation: Bool = false) throws -> Data {
        if checkCancellation { try Task.checkCancellation() }
        if let data { return Data(SHA256.hash(data: data)) }
        guard let handle else { throw CocoaError(.fileReadUnknown) }
        let digest = try Original.digest(of: handle, size: size, checkCancellation: checkCancellation)
        try verifyUnchanged(handle)
        return digest
    }

    func matches(digest expected: Data?) throws -> Bool {
        guard let expected else { return true }
        return try digest() == expected
    }

    private func verifyUnchanged(_ handle: FileHandle) throws {
        guard let fileStamp else { return }
        var st = stat()
        guard fstat(handle.fileDescriptor, &st) == 0, Original.FileStamp(st) == fileStamp else {
            throw CocoaError(.fileReadCorruptFile)
        }
    }
}
