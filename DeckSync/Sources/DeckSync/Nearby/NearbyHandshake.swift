// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CryptoKit
import Foundation

enum HandshakeError: Error, Equatable {
    case malformed
    /// Not from a device that has the shared secret, or changed on the way.
    case rejected
    /// The devices have no suite in common that both still use.
    case noCommonSuite
    /// Another connection to the same device was faster. A new attempt finds what it has left.
    case overtaken
}

/// The beginning of a connection between two devices that share a secret. The README of the package
/// has the messages as a table.
///
/// The caller says which suites it has, shows tags of the secrets that it keeps for known devices, and
/// both prove with codes that they have the shared secret. A host that recognizes a tag goes on with
/// that secret. Otherwise the two run all key agreements of the suite. No algorithm is named here.
enum NearbyHandshake {
    static let version: UInt8 = 4
    static let tagLength = 16
    private static let randomLength = 32
    private static let mostTags = 32
    /// A call or an answer.
    static let lengthLimit = 1024
    static let startLength = 3

    /// A secret for the next connection to a known device.
    struct Known: Sendable, Equatable {
        let device: String
        let secret: ChainSecret
    }

    /// The result.
    struct Opened: Sendable {
        let key: VaultKey
        let suite: Suite
        let session: NearbySession
        /// The secret that was used, or nil after the whole agreement.
        let resumed: Known?
        /// Gives the secret for the next connection.
        let root: SymmetricKey
    }

    /// How many bytes follow the first three of a call or an answer.
    static func length(_ start: Data) throws(HandshakeError) -> Int {
        guard start.count == startLength, start.first == version else { throw .malformed }
        let length = Int(start[start.startIndex + 1]) << 8 | Int(start[start.startIndex + 2])
        guard length <= lengthLimit else { throw .malformed }
        return length
    }

    private static func framed(_ body: Data, adding codes: Int) throws(HandshakeError) -> Data {
        guard body.count + codes <= lengthLimit else { throw .malformed }
        var message = Data([version])
        message.append(UInt16(body.count + codes))
        return message + body
    }

    // MARK: Caller

    struct Caller: Sendable {
        let call: Data
        private let key: VaultKey
        private let profile: CryptoProfile
        /// In the order of their tags. Nil for a tag that only fills up.
        private let shown: [Known?]

        init(key: VaultKey, profile: CryptoProfile, known: [Known] = []) throws {
            self.key = key
            self.profile = profile
            let random = try Data.random(randomLength)
            var shown: [Known?] = Array(known.filter { profile[$0.secret.suite] != nil }.prefix(mostTags))
            // Nobody has to know how many devices there are.
            while shown.isEmpty || !shown.count.isMultiple(of: 4) { shown.append(nil) }
            shown.shuffle()
            self.shown = shown

            var writer = ByteWriter()
            writer.suites(profile.connections.all)
            writer.raw(random)
            writer.byte(UInt8(shown.count))
            for item in shown {
                let tag = try item.flatMap { item in profile[item.secret.suite].map { item.secret.tag(for: random, $0) } } ?? Data.random(tagLength)
                writer.raw(tag)
            }
            // One code for each hash function that could be chosen.
            let derivations = Dictionary(profile.connections.all.compactMap { profile[$0]?.derivation }.map { ($0.id, $0) }) { first, _ in first }
                .values.sorted { $0.id < $1.id }
            writer.byte(UInt8(derivations.count))
            var message = try framed(writer.data, adding: derivations.reduce(0) { $0 + 2 + $1.length })
            let content = message
            for derivation in derivations {
                message.append(contentsOf: [derivation.id, UInt8(derivation.length)])
                message.append(derivation.code(for: content, with: key.derive(callLabel, with: derivation)))
            }
            call = message
        }

        enum Step: Sendable {
            case opened(Opened)
            case agree(Agreeing)
        }

        func take(_ answer: Data) throws -> Step {
            guard try answer.count == startLength + length(answer.prefix(startLength)) else { throw HandshakeError.malformed }
            var reader = ByteReader(Data(answer.dropFirst(startLength)))
            let offered = try reader.suites()
            let chosen = SuiteID(rawValue: try reader.uint16())
            _ = try reader.raw(randomLength)
            let place = Int(try reader.byte())
            // Both work out the choice. A host that gets another result is not followed.
            guard let suite = profile[chosen], suite.id == profile.choice(caller: profile.connections.all, host: offered)?.id else {
                throw offered.contains(where: profile.connections.allows) ? HandshakeError.rejected : .noCommonSuite
            }
            let content = answer.dropLast(suite.derivation.length)
            guard suite.derivation.isValid(Data(answer.suffix(suite.derivation.length)), for: call + content, with: key.derive("answer", with: suite)) else {
                throw HandshakeError.rejected
            }
            guard place > 0 else { return .agree(try Agreeing(key: key, suite: suite, before: call + answer)) }
            guard place <= shown.count, let known = shown[place - 1], known.secret.suite == suite.id else { throw HandshakeError.rejected }
            return .opened(resume(known, key, suite, transcript: call + answer, isCaller: true))
        }

        /// What follows when the host knows none of the secrets.
        struct Agreeing: Sendable {
            let offer: Data
            private let key: VaultKey
            let suite: Suite
            private let before: Data
            private let keys: [AgreementKey]

            fileprivate init(key: VaultKey, suite: Suite, before: Data) throws {
                self.key = key
                self.suite = suite
                keys = try suite.agreements.map { try $0.makeKey() }
                let publicKeys = keys.reduce(Data()) { $0 + $1.publicKey }
                offer = publicKeys + suite.derivation.code(for: before + publicKeys, with: key.derive("offer", with: suite))
                self.before = before + offer
            }

            /// - Parameter accepted: Of the length `acceptedLength`.
            func finish(_ accepted: Data) throws -> Opened {
                guard accepted.count == suite.acceptedLength else { throw HandshakeError.malformed }
                let ciphertexts = Data(accepted.dropLast(suite.derivation.length))
                guard suite.derivation.isValid(Data(accepted.suffix(suite.derivation.length)), for: before + ciphertexts, with: key.derive("accepted", with: suite))
                else { throw HandshakeError.rejected }
                let shared = try zip(zip(suite.agreements, keys), ciphertexts.split(into: suite.agreements.map(\.ciphertextLength)))
                    .map { try $0.1.open($1) }
                return agreed(shared, key, suite, transcript: before + accepted, isCaller: true)
            }
        }
    }

    // MARK: Host

    struct Host: Sendable {
        let answer: Data
        /// Nil when an offer has to follow.
        let opened: Opened?
        let suite: Suite
        let key: VaultKey
        private let before: Data

        /// - Parameters:
        ///   - keys: The secrets that this device shares with others. One of them has to be the one that the
        ///     caller used.
        ///   - known: Of which the caller may have shown a tag.
        init(_ call: Data, keys: [VaultKey], profile: CryptoProfile, known: [Known] = []) throws {
            guard try call.count == startLength + length(call.prefix(startLength)) else { throw HandshakeError.malformed }
            var reader = ByteReader(Data(call.dropFirst(startLength)))
            let offered = try reader.suites()
            let random = try reader.raw(randomLength)
            let count = Int(try reader.byte())
            guard count <= mostTags else { throw HandshakeError.malformed }
            let tags = try (0..<count).map { _ in try reader.raw(tagLength) }
            guard let suite = profile.choice(caller: offered, host: profile.connections.all) else { throw HandshakeError.noCommonSuite }

            let derivations = Int(try reader.byte())
            let content = call.dropLast(reader.left)
            var code: Data?
            for _ in 0..<derivations {
                let id = try reader.byte()
                let value = try reader.raw(Int(reader.byte()))
                if id == suite.derivation.id { code = value }
            }
            guard let code, reader.isAtEnd else { throw HandshakeError.malformed }
            guard let key = keys.first(where: { suite.derivation.isValid(code, for: content, with: $0.derive(callLabel, with: suite.derivation)) }) else {
                throw HandshakeError.rejected
            }

            // The newest secret that both have. One of another suite is not used: the devices can do better now.
            let shown = Dictionary(tags.enumerated().map { ($1, $0) }) { first, _ in first }
            let match = known.filter { $0.secret.suite == suite.id }
                .compactMap { known in shown[known.secret.tag(for: random, suite)].map { (known, place: $0 + 1) } }
                .max { $0.0.secret.isOlder(than: $1.0.secret, suite) }

            var writer = ByteWriter()
            writer.suites(profile.connections.all)
            writer.uint16(suite.id.rawValue)
            writer.raw(try Data.random(randomLength))
            writer.byte(UInt8(match?.place ?? 0))
            var message = try framed(writer.data, adding: suite.derivation.length)
            message.append(suite.derivation.code(for: call + message, with: key.derive("answer", with: suite)))
            answer = message
            before = call + message
            self.suite = suite
            self.key = key
            opened = match.map { resume($0.0, key, suite, transcript: call + message, isCaller: false) }
        }

        /// - Parameter offer: Of the length `offerLength`.
        func accept(_ offer: Data) throws -> (accepted: Data, opened: Opened) {
            guard offer.count == suite.offerLength else { throw HandshakeError.malformed }
            let publicKeys = Data(offer.dropLast(suite.derivation.length))
            guard suite.derivation.isValid(Data(offer.suffix(suite.derivation.length)), for: before + publicKeys, with: key.derive("offer", with: suite)) else {
                throw HandshakeError.rejected
            }
            let results = try zip(suite.agreements, publicKeys.split(into: suite.agreements.map(\.publicKeyLength))).map { try $0.encapsulate(to: $1) }
            let ciphertexts = results.reduce(Data()) { $0 + $1.ciphertext }
            let accepted = ciphertexts + suite.derivation.code(for: before + offer + ciphertexts, with: key.derive("accepted", with: suite))
            return (accepted, agreed(results.map(\.shared), key, suite, transcript: before + offer + accepted, isCaller: false))
        }
    }

    // MARK: Keys

    private static let callLabel = Data("deck.call".utf8)

    /// The secrets of all key agreements, one after the other, go into HKDF, with the shared secret as its
    /// salt. Whoever wants the result needs the shared secret and every single one of them. The hash of
    /// everything that was said, with all public keys and ciphertexts, is in every key that comes out.
    private static func agreed(_ secrets: [SymmetricKey], _ key: VaultKey, _ suite: Suite, transcript: Data, isCaller: Bool) -> Opened {
        let root = combined(secrets, salt: key.derive("session", with: suite), suite)
        let session = NearbySession(suite, root: root, transcript: suite.derivation.hash(transcript), isCaller: isCaller)
        return Opened(key: key, suite: suite, session: session, resumed: nil, root: root)
    }

    static func combined(_ secrets: [SymmetricKey], salt: SymmetricKey, _ suite: Suite) -> SymmetricKey {
        suite.derivation.extract(SymmetricKey(data: secrets.reduce(into: Data()) { $0 += $1.withUnsafeBytes { Data($0) } }), salt: salt)
    }

    private static func resume(_ known: Known, _ key: VaultKey, _ suite: Suite, transcript: Data, isCaller: Bool) -> Opened {
        let root = known.secret.root(suite, shared: key)
        let session = NearbySession(suite, root: root, transcript: suite.derivation.hash(transcript), isCaller: isCaller)
        return Opened(key: key, suite: suite, session: session, resumed: known, root: root)
    }
}

extension Suite {
    var offerLength: Int { publicKeyLength + derivation.length }
    var acceptedLength: Int { ciphertextLength + derivation.length }
}

extension ChainSecret {
    /// Both devices have the same order, also when they got two secrets in different ones.
    func isOlder(than other: ChainSecret, _ suite: Suite) -> Bool {
        generation != other.generation ? generation < other.generation : mark(suite).lexicographicallyPrecedes(other.mark(suite))
    }
}

extension Data {
    /// In parts of these lengths. There have to be enough bytes.
    func split(into lengths: [Int]) -> [Data] {
        var rest = self[...]
        return lengths.map { length in
            defer { rest = rest.dropFirst(length) }
            return Data(rest.prefix(length))
        }
    }
}

extension ByteWriter {
    mutating func uint16(_ value: UInt16) {
        byte(UInt8(value >> 8))
        byte(UInt8(truncatingIfNeeded: value))
    }

    mutating func suites(_ suites: [SuiteID]) {
        byte(UInt8(suites.count))
        for suite in suites { uint16(suite.rawValue) }
    }
}

extension ByteReader {
    mutating func uint16() throws(WireError) -> UInt16 { UInt16(try byte()) << 8 | UInt16(try byte()) }

    mutating func suites() throws(WireError) -> [SuiteID] {
        var suites: [SuiteID] = []
        for _ in 0..<(try byte()) { suites.append(SuiteID(rawValue: try uint16())) }
        return suites
    }
}
