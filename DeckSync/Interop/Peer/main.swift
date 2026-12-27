// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CryptoKit
import Foundation

@testable import DeckSync

// One device in a process of its own, which `check` tells what to do: a word a line, and one line of answer.

setvbuf(stdout, nil, _IOLBF, 0)
signal(SIGPIPE, SIG_IGN)
let arguments = CommandLine.arguments
let isMac = arguments[1] == "mac"
let device = isMac ? "1" : "2"
let folder = URL(filePath: arguments[2], directoryHint: .isDirectory)
let air = Air(folder, isMac: isMac)
let model: DeviceProfile.Model = isMac ? .mac : .phone

final class Box: SecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var items = ["paired-key": Data(repeating: 7, count: 32)]
    func read(_ name: String) throws -> Data? { lock.withLock { items[name] } }
    func write(_ name: String, _ data: Data?) throws { lock.withLock { items[name] = data } }
}

actor App {
    private(set) var peers: [String: NearbyWay] = [:]
    /// Copies that the keyboard of the phone has seen. Its app takes them when it is woken.
    private var kept: [String] = []
    private var isInFront = true

    static func picture(_ size: Int) -> Data { Data((0..<size).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 >> 8) }) }

    func take(_ event: NearbyLink.Event) async {
        guard case .peers(let peers) = event else { return }
        self.peers = peers
        if !peers.isEmpty { woke() }
    }

    func keep(_ text: String) { kept.append(text) }
    func leave() { isInFront = false }

    func woke() {
        guard !isMac, !isInFront, !kept.isEmpty else { return }
        let texts = kept
        kept = []
        Task.detached { for text in texts { try? await copy(text) } }
    }
}

let app = App()
let replica = try Replica(path: ":memory:", device: isMac ? 1 : 2)
let link = NearbyLink(
    replica: replica, device: device, model: model, ways: [.bluetooth], secrets: Box(),
    original: { id in Int(id.dropFirst(7)).map { .data(App.picture($0)) } }, partials: folder.appending(path: "partials \(device)"),
    profile: .standard,
    makeFinder: { _, link in
        BluetoothFinder(air, isHost: isMac, wake: { await app.woke() }) { [weak link] in await link?.serve($0, as: $1, met: $2) } report: { _ in }
    }, receive: { await app.take($0) })

func copy(_ text: String) async throws {
    let changes = try await replica.edit { editor in
        var content = Clip.Content(kind: .text, type: "public.utf8-plain-text", text: text, device: device)
        if let size = text.hasPrefix("picture") ? Int(text.dropFirst(7)) : nil {
            content.kind = .image
            content.blob = Clip.Blob(size: size, digest: Data(SHA256.hash(data: App.picture(size))))
        }
        try editor.write(Clip(id: text, content: content, used: Date()), copied: true)
    }
    await link.push(changes)
}

try await replica.edit { try $0.write(DeviceProfile(id: device, name: device, model: model, seen: Date())) }
while let line = readLine() {
    let words = line.split(separator: " ", maxSplits: 1).map(String.init)
    let word = words.count > 1 ? words[1] : ""
    switch words[0] {
    case "start":
        try await link.start()
        print("ok")
    case "copy":
        try await copy(word)
        print("ok")
    case "fill":
        let count = Int(word)!
        await link.push(
            try await replica.edit { editor in
                for index in 0..<count {
                    let text = "\(index) " + (0..<300).map { _ in String(UInt8.random(in: 0...9)) }.joined()
                    let content = Clip.Content(kind: .text, type: "public.utf8-plain-text", text: text, device: device)
                    try editor.write(Clip(id: "clip\(index)", content: content, used: Date()), copied: true)
                }
            })
        print("ok")
    case "keep":
        await app.keep(word)
        print("ok")
    case "delete":
        await link.push(try await replica.edit { try $0.delete(DocumentKey(.clip, word)) })
        print("ok")
    case "leave":
        await app.leave()
        // Not on the main actor, which waits for the next line.
        Task.detached { try? await link.rest() }
        print("ok")
    // The person opens the clips.
    case "look":
        await link.wakeOthers()
        print("ok")
    case "peers": print(await app.peers.count)
    case "rings": print(air.rings)
    case "clips": print(try await replica.documents(.clip).filter(\.1.isAlive).map(\.0.id).sorted().joined(separator: ","))
    // One try, as the history of the Mac does it.
    case "fetch":
        let file = try await link.blob(word, fromCloud: { nil })
        print(try file.map { try Data(contentsOf: $0) == App.picture(Int(word.dropFirst(7))!) } ?? false)
    default: exit(1)
    }
}
