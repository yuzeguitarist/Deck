// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

public import Foundation

extension Clip.Content {
    public func encoded() -> Data {
        var writer = TaggedWriter()
        writer.put(1, kind.rawValue)
        writer.put(2, type)
        writer.put(3, text)
        writer.put(4, thumbnail)
        writer.put(5, width)
        writer.put(6, height)
        writer.put(7, length)
        if let blob {
            writer.put(8, blob.size)
            writer.put(9, blob.name)
            writer.put(13, blob.part)
            writer.put(14, blob.digest)
        }
        if let app {
            writer.put(10, app.name)
            writer.put(11, app.bundleID)
        }
        writer.put(12, device)
        return writer.data
    }

    public init(decoding data: Data) throws(WireError) {
        let reader = try TaggedReader(data)
        guard let kind = reader.string(1) else { throw .malformed }
        let size = try reader.int(8)
        let part = try reader.int(13)
        let digest = reader.data(14)
        guard digest == nil || digest?.count == Clip.Blob.digestLength else { throw .malformed }
        self.init(
            kind: Clip.Kind(rawValue: kind) ?? .other, type: reader.string(2) ?? "", text: reader.string(3) ?? "",
            thumbnail: reader.data(4), width: try reader.int(5), height: try reader.int(6), length: try reader.int(7),
            blob: size > 0 ? Clip.Blob(size: size, name: reader.string(9), part: part == 0 ? Clip.Blob.partSize : part, digest: digest) : nil,
            app: reader.string(10).map { Clip.App(name: $0, bundleID: reader.string(11) ?? "") },
            device: reader.string(12) ?? "")
    }
}
