// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import CoreFoundation
import Foundation
import Testing

@Suite("Files that are read as text")
struct TextFileTests {
    private func file(_ data: Data, named name: String = UUID().uuidString, limit: Int = 1_000) throws -> TextFile? {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: name)
        try data.write(to: url)
        return TextFile(path: url.path, limit: limit)
    }

    @Test("The name does not matter", arguments: ["Proof.lean", "main.zig", "Makefile", "clip.ts", "a.b.nobody-knows"])
    func anyName(name: String) throws {
        #expect(try file(Data("theorem a : 1 = 1 := rfl\n".utf8), named: name)?.text == "theorem a : 1 = 1 := rfl\n")
    }

    @Test("Bytes that are no text", arguments: [
        Data([0x7F, 0x45, 0x4C, 0x46, 0x02, 0x01, 0x01, 0x00]), Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]),
        Data("bplist00".utf8) + [0xD1, 0x01, 0x02], Data([0xFF, 0xFE, 0x00, 0x00, 0x01, 0x00]), Data(),
    ])
    func noText(data: Data) throws {
        #expect(try file(data) == nil)
    }

    @Test("Folders, missing files and pipes are not read")
    func noRegularFile() throws {
        let pipe = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString).path
        try #require(mkfifo(pipe, 0o600) == 0)
        defer { unlink(pipe) }
        #expect(TextFile(path: pipe) == nil)
        #expect(TextFile(path: NSTemporaryDirectory()) == nil)
        #expect(TextFile(path: pipe + "-missing") == nil)
    }

    @Test("Older encodings and UTF-16")
    func encodings() throws {
        let text = "歌词：第一行\n第二行，你好世界"
        let gb18030 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        for encoding in [.utf8, .utf16, gb18030] {
            let data = try #require(text.data(using: encoding))
            #expect(try file(data)?.text == text)
        }
    }

    @Test("Terminal colors and form feeds belong to text")
    func terminalOutput() throws {
        #expect(try file(Data("\u{1B}[31mred\u{1B}[0m\u{0C}\r\n".utf8)) != nil)
    }

    @Test("A part ends before the character that it cuts", arguments: 10...16)
    func partOfAText(limit: Int) throws {
        for encoding in [String.Encoding.utf8, .utf16] {
            let whole = String(repeating: "证明🧮", count: 40)
            let data = try #require(whole.data(using: encoding))
            let part = try #require(try file(data, limit: limit))
            #expect(part.isCut)
            #expect(!part.text.isEmpty && whole.hasPrefix(part.text))
        }
        #expect(try file(Data("short".utf8), limit: limit)?.isCut == false)
    }

    @Test("The name says the language", arguments: [
        ("Package.swift", .swift), ("a.h", .cpp), ("clip.ts", .typescript), ("Info.plist", .xml), ("route.gpx", .xml), ("ci.YML", .yaml),
        ("Proof.lean", .unknown), ("main.zig", .unknown), ("Cargo.toml", .unknown),
        ("notes.txt", nil), ("system.log", nil), ("LICENSE", nil), (".gitignore", nil),
    ] as [(String, SmartTextService.CodeLanguage?)])
    func language(name: String, language: SmartTextService.CodeLanguage?) {
        #expect(TextFile.language(ofFileNamed: name) == language)
    }
}
