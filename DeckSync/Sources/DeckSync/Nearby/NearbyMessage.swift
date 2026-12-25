// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation

/// What two connected devices say to each other.
enum NearbyMessage: Sendable {
    /// Who this is. `run` is another number after every start of the app.
    ///
    /// - Parameter isResting: The app is in the background. iOS may suspend it at any moment, and wakes it
    ///   when the doorbell rings.
    case hello(device: String, run: UInt64, isResting: Bool)
    /// How far the changes of the other device are here. It sends what comes after that over this
    /// connection, and no longer over another one. The highest number counts.
    case seen(number: UInt64, place: Replica.Place?)
    /// Versions of documents that could be sent.
    case offer(number: UInt64, [UInt64])
    /// Which of them are not here, one bit for each.
    case want(number: UInt64, Data)
    /// - Parameter place: How far the changes of the sender are complete with these documents.
    case documents([(DocumentKey, Document)], place: Replica.Place?)
    /// Ask for receipts only while another route or a metered upload could use them.
    case requestReceipts(Bool)
    /// Committed versions. An independent checkpoint for the reverse exchange can ride along.
    case stored([UInt64], place: Replica.Place? = nil)
    /// Maximum bytes allowed in a single keyboard personalization payload.
    static let keyboardLimit = 256 * 1024

    /// A resting app has committed a whole prefix. Only cancels redundant wakeups.
    case caughtUp(Replica.Place)
    case relay(number: UInt64, RelayMessage)
    /// Keyboard personalization CRDT state payload; acknowledged with `.received(number:)`.
    case keyboard(number: UInt64, Data)
    case received(number: UInt64)
    /// A nonempty half-open range within this copy of the original.
    case askForBlob(number: UInt64, Replica.Blob, Range<Int>)
    /// The next part of it. An empty one says that it does not come.
    case blob(number: UInt64, Data)
    case dropBlob(number: UInt64)

    // After the whole agreement.

    /// Who this is, signed for this connection.
    ///
    /// - Parameter generation: For the first secret that both keep.
    case identity(device: String, IdentityCard, signatures: [Data], generation: Int)
    /// The other device remembers these keys of this one.
    case askForSuccession(IdentityFingerprint)
    case succession([IdentitySuccession])
    case met(generation: Int)

    // For the next connection.

    /// The secret with this mark is stored.
    case holds(Data)
    /// The key of the person's iCloud, in the mode in which it goes only from device to device, those before it,
    /// and who may have it.
    case vaultKey(VaultKey, former: [VaultKey], VaultGuests)
    case refresh(Data)
    case refreshed(Data)

    // While a device joins with a code.
    case join(guest: Data)
    case key(VaultKey, generation: Int)
    case refusal
    case thanks

    /// Parts of originals are mostly compressed already. Receipt digests do not compress.
    var isCompressible: Bool {
        switch self {
        case .blob, .stored, .caughtUp: false
        default: true
        }
    }

    func encoded() throws -> Data {
        var writer = ByteWriter()
        switch self {
        case .hello(let device, let run, let isResting):
            writer.byte(1)
            writer.string(device)
            writer.uint64(run)
            writer.byte(isResting ? 1 : 0)
        case .seen(let number, let place):
            writer.byte(2)
            writer.varint(number)
            writer.put(place)
        case .offer(let number, let digests):
            writer.byte(3)
            writer.varint(number)
            writer.varint(UInt64(digests.count))
            for digest in digests { writer.uint64(digest) }
        case .want(let number, let bits):
            writer.byte(4)
            writer.varint(number)
            writer.bytes(bits)
        case .documents(let documents, let place):
            writer.byte(5)
            writer.put(place)
            writer.varint(UInt64(documents.count))
            for (key, document) in documents {
                writer.byte(key.kind.rawValue)
                writer.string(key.id)
                writer.bytes(document.encoded())
            }
        case .relay(let number, let message):
            writer.byte(6)
            writer.varint(number)
            writer.bytes(try JSONEncoder().encode(message))
        case .received(let number):
            writer.byte(7)
            writer.varint(number)
        case .askForBlob(let number, let blob, let range):
            guard !range.isEmpty, range.lowerBound >= 0, range.upperBound <= CloudBlobs.sizeLimit else { throw WireError.malformed }
            writer.byte(8)
            writer.varint(number)
            writer.string(blob.id)
            writer.stamp(blob.stamp)
            writer.varint(UInt64(range.lowerBound))
            writer.varint(UInt64(range.upperBound))
        case .blob(let number, let part):
            writer.byte(9)
            writer.varint(number)
            writer.bytes(part)
        case .dropBlob(let number):
            writer.byte(15)
            writer.varint(number)
        case .identity(let device, let card, let signatures, let generation):
            writer.byte(10)
            writer.string(device)
            writer.bytes(card.encoded)
            writer.varint(UInt64(generation))
            writer.byte(UInt8(signatures.count))
            for signature in signatures { writer.bytes(signature) }
        case .join(let guest):
            writer.byte(11)
            writer.bytes(guest)
        case .key(let key, let generation):
            writer.byte(12)
            writer.bytes(key.bytes)
            writer.varint(UInt64(generation))
        case .askForSuccession(let fingerprint):
            writer.byte(16)
            writer.byte(fingerprint.derivation)
            writer.bytes(fingerprint.hash)
        case .succession(let successions):
            writer.byte(17)
            writer.byte(UInt8(successions.count))
            for succession in successions {
                writer.bytes(succession.old.encoded)
                writer.bytes(succession.new.encoded)
                writer.byte(UInt8(succession.signatures.count))
                for signature in succession.signatures { writer.bytes(signature) }
            }
        case .met(let generation):
            writer.byte(18)
            writer.varint(UInt64(generation))
        case .holds(let mark):
            writer.byte(19)
            writer.bytes(mark)
        case .vaultKey(let key, let former, let guests):
            writer.byte(22)
            writer.bytes(key.bytes)
            writer.bytes(former.reduce(Data()) { $0 + $1.bytes })
            writer.varint(UInt64(guests.devices.count))
            for (device, identity) in guests.devices.sorted(by: { $0.key < $1.key }) {
                writer.string(device)
                writer.byte(identity.derivation)
                writer.bytes(identity.hash)
            }
        case .refresh(let publicKeys):
            writer.byte(20)
            writer.bytes(publicKeys)
        case .refreshed(let ciphertexts):
            writer.byte(21)
            writer.bytes(ciphertexts)
        case .requestReceipts(let wanted):
            writer.byte(23)
            writer.byte(wanted ? 1 : 0)
        case .stored(let versions, let place):
            guard (1...LiveCopies.limit).contains(versions.count) else { throw WireError.malformed }
            writer.byte(24)
            writer.byte(UInt8(versions.count) | (place == nil ? 0 : 0x80))
            for version in versions { writer.uint64(version) }
            place?.write(to: &writer)
        case .caughtUp(let place):
            guard place.last == place.upTo else { throw WireError.malformed }
            writer.byte(25)
            place.write(to: &writer)
        case .keyboard(let number, let payload):
            guard payload.count <= Self.keyboardLimit else { throw WireError.malformed }
            writer.byte(26)
            writer.varint(number)
            writer.bytes(payload)
        case .refusal: writer.byte(13)
        case .thanks: writer.byte(14)
        }
        return writer.data
    }

    /// Nil for something that a newer Deck sent.
    init?(decoding data: Data) throws {
        var reader = ByteReader(data)
        switch try reader.byte() {
        case 1: self = .hello(device: try reader.string(), run: try reader.uint64(), isResting: try reader.byte() == 1)
        case 2: self = .seen(number: try reader.varint(), place: try reader.place())
        case 3:
            let number = try reader.varint()
            let count = try reader.varint()
            guard count <= UInt64(data.count / 8) else { throw WireError.malformed }
            self = .offer(number: number, try (0..<count).map { _ in try reader.uint64() })
        case 4: self = .want(number: try reader.varint(), try reader.bytes())
        case 5:
            let place = try reader.place()
            var documents: [(DocumentKey, Document)] = []
            for _ in 0..<(try reader.varint()) {
                let kind = DocumentKey.Kind(rawValue: try reader.byte())
                let id = try reader.string()
                let document = try Document(decoding: try reader.bytes())
                if let kind { documents.append((DocumentKey(kind, id), document)) }
            }
            self = .documents(documents, place: place)
        case 6: self = .relay(number: try reader.varint(), try JSONDecoder().decode(RelayMessage.self, from: try reader.bytes()))
        case 7: self = .received(number: try reader.varint())
        case 8:
            let number = try reader.varint()
            let blob = Replica.Blob(id: try reader.string(), stamp: try reader.stamp())
            let (start, end) = (try reader.varint(), try reader.varint())
            guard start < end, end <= UInt64(CloudBlobs.sizeLimit), reader.isAtEnd else { throw WireError.malformed }
            self = .askForBlob(number: number, blob, Int(start)..<Int(end))
        case 9: self = .blob(number: try reader.varint(), try reader.bytes())
        case 10:
            let device = try reader.string()
            let card = try reader.card()
            let generation = try reader.generation()
            self = .identity(device: device, card, signatures: try reader.list { try $0.bytes() }, generation: generation)
        case 11: self = .join(guest: try reader.bytes())
        case 12:
            guard let key = VaultKey(bytes: try reader.bytes()) else { throw WireError.malformed }
            self = .key(key, generation: try reader.generation())
        case 16: self = .askForSuccession(IdentityFingerprint(derivation: try reader.byte(), hash: try reader.bytes()))
        case 17:
            self = .succession(try reader.list { reader in
                IdentitySuccession(old: try reader.card(), new: try reader.card(), signatures: try reader.list { try $0.bytes() })
            })
        case 18: self = .met(generation: try reader.generation())
        case 19: self = .holds(try reader.bytes())
        case 20: self = .refresh(try reader.bytes())
        case 21: self = .refreshed(try reader.bytes())
        case 22:
            guard let key = VaultKey(bytes: try reader.bytes()) else { throw WireError.malformed }
            let former = try reader.bytes()
            var guests = VaultGuests()
            for _ in 0..<(try reader.varint()) {
                let device = try reader.string()
                guests.devices[device] = IdentityFingerprint(derivation: try reader.byte(), hash: try reader.bytes())
            }
            self = .vaultKey(key, former: VaultKey.list(former), guests)
        case 23:
            let flag = try reader.byte()
            guard flag <= 1, reader.isAtEnd else { throw WireError.malformed }
            self = .requestReceipts(flag == 1)
        case 24:
            let header = try reader.byte()
            let count = Int(header & 0x7f)
            guard (1...LiveCopies.limit).contains(count) else { throw WireError.malformed }
            let versions = try (0..<count).map { _ in try reader.uint64() }
            let place = header & 0x80 == 0 ? nil : try Replica.Place(from: &reader)
            self = .stored(versions, place: place)
            guard reader.isAtEnd else { throw WireError.malformed }
        case 25:
            let place = try Replica.Place(from: &reader)
            guard place.upTo == place.last, reader.isAtEnd else { throw WireError.malformed }
            self = .caughtUp(place)
        case 26:
            let number = try reader.varint()
            let payload = try reader.bytes()
            guard payload.count <= Self.keyboardLimit, reader.isAtEnd else { throw WireError.malformed }
            self = .keyboard(number: number, payload)
        case 13: self = .refusal
        case 14: self = .thanks
        case 15: self = .dropBlob(number: try reader.varint())
        default: return nil
        }
    }
}

extension ByteWriter {
    fileprivate mutating func put(_ place: Replica.Place?) {
        byte(place == nil ? 0 : 1)
        place?.write(to: &self)
    }
}

extension ByteReader {
    /// A card in bytes of its own.
    fileprivate mutating func card() throws -> IdentityCard {
        var inner = ByteReader(try bytes())
        let card = try IdentityCard(from: &inner)
        guard inner.isAtEnd else { throw WireError.malformed }
        return card
    }

    fileprivate mutating func list<T>(_ item: (inout ByteReader) throws -> T) throws -> [T] {
        var items: [T] = []
        for _ in 0..<(try byte()) { items.append(try item(&self)) }
        return items
    }

    /// Each connection adds one, so a larger number is not an honest one.
    fileprivate mutating func generation() throws(WireError) -> Int {
        let value = try varint()
        guard value <= UInt64(ChainSecret.lastGeneration) else { throw .malformed }
        return Int(value)
    }

    fileprivate mutating func place() throws(WireError) -> Replica.Place? {
        try byte() == 0 ? nil : try Replica.Place(from: &self)
    }
}
