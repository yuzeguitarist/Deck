// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

public import Foundation

/// The data of a text beside its record. Pictures and files are sent as they are.
///
/// Without an archive of other representations the blob is the data itself. With one it is
/// `FF 01`, the length of the data in four bytes, highest first, the data, and the archive. No text
/// starts with `FF 01`.
public struct ClipPayload: Sendable, Equatable {
    private static let mark: [UInt8] = [0xFF, 0x01]

    public var data: Data
    public var archive: Data?

    public init(data: Data, archive: Data? = nil) {
        self.data = data
        self.archive = archive
    }

    /// Nil when the blob was cut short.
    public init?(blob: Data) {
        guard blob.starts(with: Self.mark) else {
            self.init(data: blob)
            return
        }
        let body = blob.dropFirst(Self.mark.count)
        guard body.count >= 4 else { return nil }
        let length = body.prefix(4).reduce(0) { $0 << 8 | Int($1) }
        let rest = body.dropFirst(4)
        guard rest.count >= length else { return nil }
        self.init(data: Data(rest.prefix(length)), archive: Data(rest.dropFirst(length)))
    }

    public var blob: Data {
        guard let archive else { return data }
        var blob = Data(capacity: Self.mark.count + 4 + data.count + archive.count)
        blob.append(contentsOf: Self.mark)
        withUnsafeBytes(of: UInt32(data.count).bigEndian) { blob.append(contentsOf: $0) }
        blob.append(data)
        blob.append(archive)
        return blob
    }
}
