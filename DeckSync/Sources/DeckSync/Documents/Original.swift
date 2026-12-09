// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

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
            let handle = try FileHandle(forReadingFrom: url)
            (data, self.handle) = (nil, handle)
            size = Int(try handle.seekToEnd())
        }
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
