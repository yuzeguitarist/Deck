// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// AES-GCM + LSB/Zero-width steganography

import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

final class SteganographyService: @unchecked Sendable {
    static let shared = SteganographyService()

    private init() {}

    nonisolated private static let maxCarrierFileBytes = 25 * 1024 * 1024

    nonisolated private static func loadCarrierImageData(from firstPath: String) -> Data? {
        let url: URL

        if firstPath.hasPrefix("file://") {
            guard let parsed = URL(string: firstPath), parsed.isFileURL else {
                return nil
            }

            if let host = parsed.host, !host.isEmpty {
                return nil
            }

            url = parsed
        } else {
            url = URL(fileURLWithPath: firstPath)
        }

        do {
            let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
            if let fileType = attrs[.type] as? FileAttributeType, fileType != .typeRegular {
                return nil
            }
            let fileSize = (attrs[.size] as? NSNumber)?.intValue ?? 0
            guard fileSize > 0, fileSize <= maxCarrierFileBytes else {
                return nil
            }
            return try Data(contentsOf: url, options: [.mappedIfSafe])
        } catch {
            return nil
        }
    }

    enum Carrier: UInt8 {
        case image = 1
        case text = 2
    }

    nonisolated static let magic = "DECKSTG1"
    nonisolated static let version: UInt8 = 1
    nonisolated static let headerSize = 14
    private static let defaultCoverText = "Got it."
    nonisolated static let zeroWidthAlphabet: [UnicodeScalar] = [
        UnicodeScalar(0x200B)!,
        UnicodeScalar(0x200C)!,
        UnicodeScalar(0x200D)!,
        UnicodeScalar(0xFEFF)!
    ]

    /// Whether a text has a scalar of the zero-width alphabet.
    nonisolated static func hasZeroWidthScalar(in text: String) -> Bool {
        CharacterIndexedText.containsScalar(from: zeroWidthAlphabet, in: text)
    }

    nonisolated static let zeroWidthIndexMap: [UnicodeScalar: Int] = {
        var map: [UnicodeScalar: Int] = [:]
        for (index, scalar) in zeroWidthAlphabet.enumerated() {
            map[scalar] = index
        }
        return map
    }()
    nonisolated static let alphaThreshold: UInt8 = 1

    // MARK: - Public API

    func encode(text: String, into imageData: Data) -> Data? {
        guard let payload = buildPayload(from: text, carrier: .image) else { return nil }
        return embedPayload(payload, into: imageData)
    }

    func encode(text: String, asZeroWidthWithCover cover: String? = nil) -> String? {
        guard let payload = buildPayload(from: text, carrier: .text) else { return nil }
        let trimmedCover = cover?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let coverText = trimmedCover.isEmpty ? Self.defaultCoverText : trimmedCover
        return coverText + encodeZeroWidth(payload)
    }

    func decodeFromImage(_ imageData: Data) -> String? {
        let sharedKey = SteganographyKeyStore.shared.loadSharedKey()
        let deviceKey = SecurityService.shared.getOrCreateEncryptionKey()
        return Self.decodeFromImage(imageData, sharedKey: sharedKey, deviceKey: deviceKey)
    }

    func decodeFromText(_ text: String) -> String? {
        let sharedKey = SteganographyKeyStore.shared.loadSharedKey()
        let deviceKey = SecurityService.shared.getOrCreateEncryptionKey()
        return Self.decodeFromText(text, sharedKey: sharedKey, deviceKey: deviceKey)
    }

    func decodeIfPossible(from item: ClipboardItem) -> String? {
        let data = item.resolvedData() ?? item.data
        let sharedKey = SteganographyKeyStore.shared.loadSharedKey()
        let deviceKey = SecurityService.shared.getOrCreateEncryptionKey()
        return Self.decodeIfPossible(
            itemType: item.itemType,
            text: item.searchText,
            data: data,
            filePaths: nil,
            sharedKey: sharedKey,
            deviceKey: deviceKey
        )
    }

    func decodeIfPossible(
        itemType: ClipItemType,
        text: String,
        data: Data,
        filePaths: [String]?
    ) -> String? {
        let sharedKey = SteganographyKeyStore.shared.loadSharedKey()
        let deviceKey = SecurityService.shared.getOrCreateEncryptionKey()
        return Self.decodeIfPossible(
            itemType: itemType,
            text: text,
            data: data,
            filePaths: filePaths,
            sharedKey: sharedKey,
            deviceKey: deviceKey
        )
    }

    nonisolated static func decodeIfPossible(
        itemType: ClipItemType,
        text: String,
        data: Data,
        filePaths: [String]?,
        sharedKey: SymmetricKey?,
        deviceKey: SymmetricKey?
    ) -> String? {
        switch itemType {
        case .image:
            if let firstPath = filePaths?.first,
               let fileData = loadCarrierImageData(from: firstPath) {
                return decodeFromImage(fileData, sharedKey: sharedKey, deviceKey: deviceKey)
            }
            return decodeFromImage(data, sharedKey: sharedKey, deviceKey: deviceKey)
        case .text, .code, .richText:
            return decodeFromText(text, sharedKey: sharedKey, deviceKey: deviceKey)
        default:
            return nil
        }
    }

    nonisolated private static func decodeFromImage(
        _ imageData: Data,
        sharedKey: SymmetricKey?,
        deviceKey: SymmetricKey?
    ) -> String? {
        guard let payload = extractPayload(from: imageData) else { return nil }
        return decryptPayload(payload, sharedKey: sharedKey, deviceKey: deviceKey)
    }

    nonisolated private static func decodeFromText(
        _ text: String,
        sharedKey: SymmetricKey?,
        deviceKey: SymmetricKey?
    ) -> String? {
        guard let payload = decodeZeroWidthPayload(from: text) else { return nil }
        return decryptPayload(payload, sharedKey: sharedKey, deviceKey: deviceKey)
    }

    nonisolated private static func decryptPayload(
        _ data: Data,
        sharedKey: SymmetricKey?,
        deviceKey: SymmetricKey?
    ) -> String? {
        if let sharedKey,
           let plain = decryptData(data, using: sharedKey),
           let text = String(data: plain, encoding: .utf8) {
            return text
        }
        if let deviceKey,
           let plain = decryptData(data, using: deviceKey),
           let text = String(data: plain, encoding: .utf8) {
            return text
        }
        return nil
    }

    nonisolated private static func decryptData(_ encryptedData: Data, using key: SymmetricKey) -> Data? {
        do {
            let sealedBox = try AES.GCM.SealedBox(combined: encryptedData)
            return try AES.GCM.open(sealedBox, using: key)
        } catch {
            return nil
        }
    }

    // MARK: - Payload

    private func buildPayload(from text: String, carrier: Carrier) -> Data? {
        guard let raw = text.data(using: .utf8) else { return nil }
        guard let encrypted = encryptPayload(raw) else { return nil }
        guard encrypted.count <= Int(UInt32.max) else { return nil }

        var header = Data()
        header.append(Data(Self.magic.utf8))
        header.append(Self.version)
        header.append(carrier.rawValue)

        var length = UInt32(encrypted.count).bigEndian
        header.append(Data(bytes: &length, count: MemoryLayout<UInt32>.size))
        return header + encrypted
    }

    nonisolated private static func parseHeader(from data: Data) -> (carrier: Carrier, length: Int)? {
        guard data.count >= Self.headerSize else { return nil }
        let magicData = Data(Self.magic.utf8)
        guard data.prefix(magicData.count) == magicData else { return nil }
        let ver = data[magicData.count]
        guard ver == Self.version else { return nil }
        let carrierRaw = data[magicData.count + 1]
        guard let carrier = Carrier(rawValue: carrierRaw) else { return nil }
        let lengthRange = (magicData.count + 2)..<(magicData.count + 6)
        let lengthData = data.subdata(in: lengthRange)
        let length = lengthData.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }.bigEndian
        return (carrier, Int(length))
    }

    private func encryptPayload(_ data: Data) -> Data? {
        if let sharedKey = SteganographyKeyStore.shared.loadSharedKey() {
            return SecurityService.shared.encrypt(data, using: sharedKey)
        }
        return SecurityService.shared.encrypt(data)
    }

    private func decryptPayload(_ data: Data) -> String? {
        var decrypted: Data?
        if let sharedKey = SteganographyKeyStore.shared.loadSharedKey() {
            decrypted = SecurityService.shared.decrypt(data, using: sharedKey)
        }
        if decrypted == nil, let deviceKey = SecurityService.shared.getOrCreateEncryptionKey() {
            decrypted = SecurityService.shared.decrypt(data, using: deviceKey)
        }
        guard let plain = decrypted else { return nil }
        return String(data: plain, encoding: .utf8)
    }

    // MARK: - Image Steganography (LSB)

    private func embedPayload(_ payload: Data, into imageData: Data) -> Data? {
        guard var decoded = Self.decodeImage(imageData) else { return nil }

        let capacityBits = availableCapacityBits(in: decoded.pixels)
        let requiredBits = payload.count * 8
        guard requiredBits <= capacityBits else {
            log.warn("Stego image capacity insufficient: need \(requiredBits) bits, have \(capacityBits) bits")
            return nil
        }

        let bits = bitsFromData(payload)
        var bitIndex = 0

        embedLoop: for i in stride(from: 0, to: decoded.pixels.count, by: 4) {
            if decoded.pixels[i + 3] < Self.alphaThreshold {
                continue
            }
            for channel in 0..<3 {
                if bitIndex >= bits.count { break embedLoop }
                let bit = bits[bitIndex]
                decoded.pixels[i + channel] = (decoded.pixels[i + channel] & 0xFE) | bit
                bitIndex += 1
            }
        }

        return encodePNG(from: decoded)
    }

    nonisolated private static func extractPayload(from imageData: Data) -> Data? {
        guard let decoded = decodeImage(imageData) else { return nil }

        guard let headerData = extractBytes(from: decoded.pixels, byteCount: Self.headerSize) else { return nil }
        guard let header = parseHeader(from: headerData), header.carrier == .image else { return nil }

        let totalBytes = Self.headerSize + header.length
        guard let payloadData = extractBytes(from: decoded.pixels, byteCount: totalBytes) else { return nil }
        guard payloadData.count >= totalBytes else { return nil }

        return payloadData.subdata(in: Self.headerSize..<totalBytes)
    }

    nonisolated private static func decodeImage(_ data: Data) -> (pixels: [UInt8], width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return nil
        }

        let width = image.width
        let height = image.height
        let bytesPerRow = width * 4
        var pixels = [UInt8](repeating: 0, count: height * bytesPerRow)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue

        guard let ctx = CGContext(
            data: &pixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }

        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return (pixels, width, height)
    }

    private func encodePNG(from decoded: (pixels: [UInt8], width: Int, height: Int)) -> Data? {
        var pixels = decoded.pixels
        let bytesPerRow = decoded.width * 4
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue

        guard let ctx = CGContext(
            data: &pixels,
            width: decoded.width,
            height: decoded.height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ),
        let image = ctx.makeImage() else {
            return nil
        }

        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            output,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }

    nonisolated private static func extractBytes(from pixels: [UInt8], byteCount: Int) -> Data? {
        guard byteCount > 0 else { return nil }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(byteCount)
        var current: UInt8 = 0
        var bitCount = 0

        for i in stride(from: 0, to: pixels.count, by: 4) {
            if pixels[i + 3] < Self.alphaThreshold {
                continue
            }
            for channel in 0..<3 {
                let bit = pixels[i + channel] & 0x1
                current = (current << 1) | bit
                bitCount += 1
                if bitCount == 8 {
                    bytes.append(current)
                    if bytes.count == byteCount {
                        return Data(bytes)
                    }
                    current = 0
                    bitCount = 0
                }
            }
        }

        return nil
    }

    private func availableCapacityBits(in pixels: [UInt8]) -> Int {
        var count = 0
        for i in stride(from: 0, to: pixels.count, by: 4) {
            if pixels[i + 3] < Self.alphaThreshold {
                continue
            }
            count += 3
        }
        return count
    }

    // MARK: - Zero-width Text

    private func encodeZeroWidth(_ payload: Data) -> String {
        let bits = bitsFromData(payload)
        var encoded = String()
        encoded.reserveCapacity(bits.count / 2)

        var index = 0
        while index < bits.count {
            let first = bits[index]
            let second = (index + 1 < bits.count) ? bits[index + 1] : 0
            let value = Int((first << 1) | second)
            encoded.append(Character(Self.zeroWidthAlphabet[value]))
            index += 2
        }
        return encoded
    }

    nonisolated private static func decodeZeroWidthPayload(from text: String) -> Data? {
        let mapped = text.unicodeScalars.compactMap { Self.zeroWidthIndexMap[$0] }
        guard !mapped.isEmpty else { return nil }

        var bits: [UInt8] = []
        bits.reserveCapacity(mapped.count * 2)
        for value in mapped {
            bits.append(UInt8((value >> 1) & 1))
            bits.append(UInt8(value & 1))
        }

        let data = dataFromBits(bits)
        guard let header = parseHeader(from: data), header.carrier == .text else { return nil }

        let totalBytes = Self.headerSize + header.length
        guard data.count >= totalBytes else { return nil }
        return data.subdata(in: Self.headerSize..<totalBytes)
    }

    // MARK: - Bit Helpers

    private func bitsFromData(_ data: Data) -> [UInt8] {
        var bits: [UInt8] = []
        bits.reserveCapacity(data.count * 8)
        for byte in data {
            for shift in stride(from: 7, through: 0, by: -1) {
                bits.append((byte >> shift) & 1)
            }
        }
        return bits
    }

    nonisolated private static func dataFromBits(_ bits: [UInt8]) -> Data {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(bits.count / 8)
        var current: UInt8 = 0
        var bitCount = 0

        for bit in bits {
            current = (current << 1) | bit
            bitCount += 1
            if bitCount == 8 {
                bytes.append(current)
                current = 0
                bitCount = 0
            }
        }

        return Data(bytes)
    }
}
