import Foundation

@_cdecl("LLVMFuzzerTestOneInput")
public func fuzzDeckCore(_ input: UnsafePointer<UInt8>, _ size: Int) -> CInt {
    let data = UnsafeBufferPointer(start: input, count: size)
    guard let selector = data.first else { return 0 }
    let bytes = Array(data.dropFirst())

    switch selector % 3 {
    case 0:
        checkMarkdownFence(bytes)
    case 1:
        // Text functions of Foundation on Darwin leave objects behind that only a pool takes away.
        #if canImport(ObjectiveC)
        autoreleasepool { checkMarkdownStream(bytes) }
        #else
        checkMarkdownStream(bytes)
        #endif
    default:
        checkFloatVector(bytes)
    }
    return 0
}

private func checkMarkdownFence(_ bytes: [UInt8]) {
    let text = String(decoding: bytes, as: UTF8.self)
    let lines = text.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
    let opening = String(lines.first ?? "")
    let candidate = String(lines.last ?? "")
    let parsed = MarkdownCodeFence(opening: opening)
    guard let marker = opening.first, marker == "`" || marker == "~" else {
        precondition(parsed == nil)
        return
    }

    let characters = Array(opening)
    let markerCount = characters.firstIndex { $0 != marker } ?? characters.count
    let info = characters[markerCount...]
    guard markerCount >= 3, marker == "~" || !info.contains("`") else {
        precondition(parsed == nil)
        return
    }

    guard let fence = parsed else { preconditionFailure("valid opening fence was rejected") }
    precondition(fence.info.utf8.elementsEqual(String(info).utf8))
    let required = String(repeating: marker, count: markerCount)
    precondition(fence.closes(on: required))
    precondition(!fence.closes(on: String(required.dropLast())))

    let trimmedEnd = candidate.reversed().drop(while: \.isWhitespace).reversed()
    let expectedClose = trimmedEnd.count >= markerCount && trimmedEnd.allSatisfy { $0 == marker }
    precondition(fence.closes(on: candidate) == expectedClose)
}

/// What an answer becomes does not depend on the pieces it arrives in, nor on being looked at in between.
private func checkMarkdownStream(_ bytes: [UInt8]) {
    let chunks = bytes.split(separator: 0).map { String(decoding: $0, as: UTF8.self) }
    var stream = MarkdownStream()
    for chunk in chunks {
        let finished = stream.blocks
        stream.append(chunk)
        _ = stream.tail(isUnfinished: true)
        precondition(stream.blocks.starts(with: finished))
    }
    precondition(stream.blocks + stream.tail(isUnfinished: false) == MarkdownStream.blocks(in: chunks.joined()))
}

private func checkFloatVector(_ bytes: [UInt8]) {
    let length = bytes.count / 4 * 4
    let vector = stride(from: 0, to: length, by: 4).map { offset -> Float in
        let word = bytes[offset..<(offset + 4)].enumerated().reduce(UInt32(0)) { bits, byte in
            bits | UInt32(byte.element) << (byte.offset * 8)
        }
        return Float(bitPattern: word)
    }
    precondition(Float32LittleEndian.bytes(vector).elementsEqual(bytes.prefix(length)))
}
