// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Darwin
public import Foundation

/// The data of a clip that is too large for its record. A file is read a slice at a time and never as a whole.
public enum Original: Sendable {
    case data(Data)
    case file(URL)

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
}

/// Reads slices of an original. A file stays open until the reader is gone.
final class OriginalReader {
    private let data: Data?
    private let handle: FileHandle?
    let size: Int

    init(_ original: Original) throws {
        switch original {
        case .data(let data):
            (self.data, handle, size) = (data, nil, data.count)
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

    /// Exactly the bytes of `range`. Throws when the file has become shorter.
    func read(_ range: Range<Int>) throws -> Data {
        guard range.lowerBound >= 0, range.upperBound <= size else { throw CocoaError(.fileReadCorruptFile) }
        if let data { return data.subdata(in: data.startIndex + range.lowerBound..<data.startIndex + range.upperBound) }
        guard let handle else { throw CocoaError(.fileReadUnknown) }
        try handle.seek(toOffset: UInt64(range.lowerBound))
        let slice = try handle.read(upToCount: range.count) ?? Data()
        guard slice.count == range.count else { throw CocoaError(.fileReadCorruptFile) }
        return slice
    }
}
