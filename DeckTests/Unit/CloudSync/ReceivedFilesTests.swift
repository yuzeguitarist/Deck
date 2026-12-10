import Foundation
import Testing

@Suite("Files of clips from other devices beside the history")
struct ReceivedFilesTests {
    private let storage = FileManager.default.temporaryDirectory.appendingPathComponent("received-\(UUID().uuidString)")

    private func make() throws -> ReceivedFiles {
        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
        return ReceivedFiles(storage: storage.path)
    }

    private func download(_ text: String) throws -> URL {
        let file = storage.appendingPathComponent(UUID().uuidString)
        try Data(text.utf8).write(to: file)
        return file
    }

    @Test("A folder is named after the clip, or after a hash of an id that is no safe name")
    func folders() {
        let hash = String(repeating: "ab", count: 32)
        #expect(ReceivedFiles.folderName(of: hash) == hash)
        for id in ["../up", "", "a/b", String(repeating: "x", count: 129), "é"] {
            let name = ReceivedFiles.folderName(of: id)
            #expect(name.count == 64 && name.allSatisfy(\.isHexDigit), "\(id) gives \(name)")
        }
        #expect(ReceivedFiles.folderName(of: "../up") != ReceivedFiles.folderName(of: "a/b"))
    }

    @Test("A name is one the file system takes, and never hides the file")
    func names() {
        #expect(ReceivedFiles.fileName("IMG_0001.MOV", clipID: "id", type: "com.apple.quicktime-movie") == "IMG_0001.MOV")
        #expect(ReceivedFiles.fileName("报告 2026.pdf", clipID: "id", type: "com.adobe.pdf") == "报告 2026.pdf")
        #expect(ReceivedFiles.fileName("a/b:c.txt", clipID: "id", type: "public.plain-text") == "a-b-c.txt")
        #expect(ReceivedFiles.fileName("../../.ssh", clipID: "id", type: "public.data") == "-..-.ssh")
        #expect(ReceivedFiles.fileName("..hidden", clipID: "id", type: "public.data") == "hidden")
        #expect(ReceivedFiles.fileName("line\nbreak\u{0}.txt", clipID: "id", type: "public.plain-text") == "linebreak.txt")
        #expect(ReceivedFiles.fileName(nil, clipID: "0123456789abcdef", type: "com.adobe.pdf") == "0123456789ab.pdf")
        #expect(ReceivedFiles.fileName("  ", clipID: "0123456789abcdef", type: "unknown.type") == "0123456789ab")
        let long = ReceivedFiles.fileName(String(repeating: "长", count: 200) + ".mp4", clipID: "id", type: "public.mpeg-4")
        #expect(long.utf8.count <= 255 && long.hasSuffix("长.mp4"))
    }

    @Test("A download moves into the folder of its clip and takes the place of what was there")
    func placing() throws {
        let received = try make()
        defer { try? FileManager.default.removeItem(at: storage) }
        let first = try received.place(try download("first"), for: "clip", named: "a.txt")
        #expect(first.deletingLastPathComponent().path == received.folder(of: "clip").path)
        let second = try received.place(try download("second"), for: "clip", named: "b.txt")
        #expect(try String(contentsOf: second, encoding: .utf8) == "second")
        #expect(!FileManager.default.fileExists(atPath: first.path))
        #expect(received.file(of: "clip", named: "b.txt", size: 6) == second)
        #expect(received.file(of: "clip", named: "b.txt", size: 7) == nil)
        #expect(received.file(of: "other", named: "b.txt", size: 6) == nil)
        let written = try received.place(Data("data".utf8), for: "other", named: "c.bin")
        #expect(received.file(of: "other", named: "c.bin", size: 4) == written)
    }

    @Test("Only a file in the folder of its own clip counts as received")
    func belonging() throws {
        let received = try make()
        let folder = received.folder(of: "clip").path
        #expect(received.isFile(folder + "/a.mov", of: "clip"))
        #expect(!received.isFile(folder + "/a.mov", of: "other"))
        #expect(!received.isFile(folder, of: "clip"))
        #expect(!received.isFile(folder + "/inner/a.mov", of: "clip"))
        #expect(!received.isFile(folder + "/../other/a.mov", of: "clip"))
        #expect(!received.isFile("/Users/example/Received/clip/a.mov", of: "clip"))

        // Reject a symlinked clip directory redirecting into an external folder.
        let outside = storage.appendingPathComponent("Outside", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: received.root, withIntermediateDirectories: true)
        let outsideFile = outside.appendingPathComponent("secret.txt")
        try Data("secret".utf8).write(to: outsideFile)
        let symlinkedClipFolder = received.folder(of: "symlinkclip")
        try FileManager.default.createSymbolicLink(at: symlinkedClipFolder, withDestinationURL: outside)
        #expect(!received.isFile(symlinkedClipFolder.appendingPathComponent("secret.txt").path, of: "symlinkclip"))
    }

    @Test("Folders go with their clips, and old ones that no clip has go in a sweep")
    func removing() throws {
        let received = try make()
        defer { try? FileManager.default.removeItem(at: storage) }
        for id in ["gone", "kept", "new", "old"] { _ = try received.place(Data(id.utf8), for: id, named: "f") }
        received.remove(["gone", "missing"])
        #expect(!FileManager.default.fileExists(atPath: received.folder(of: "gone").path))
        #expect(FileManager.default.fileExists(atPath: received.folder(of: "kept").path))

        let later = Date().addingTimeInterval(ReceivedFiles.unclaimedAge + 60)
        try FileManager.default.setAttributes([.modificationDate: later], ofItemAtPath: received.folder(of: "new").path)
        received.sweep(keeping: ["kept"], now: later)
        #expect(FileManager.default.fileExists(atPath: received.folder(of: "kept").path))
        #expect(FileManager.default.fileExists(atPath: received.folder(of: "new").path))
        #expect(!FileManager.default.fileExists(atPath: received.folder(of: "old").path))
    }

    @Test("A file from another device moves with the storage folder, and nothing else does")
    func moves() {
        let (old, new) = ("/Library/Application Support/Deck", "/Volumes/Disk/Deck")
        #expect(ReceivedFiles.moved(old + "/Received/abc/Trip.mov", from: old, to: new) == new + "/Received/abc/Trip.mov")
        #expect(ReceivedFiles.moved(old + "/LANReceived/t1/Notes.pdf", from: old + "/", to: new) == new + "/LANReceived/t1/Notes.pdf")
        #expect(ReceivedFiles.moved(old + "/Blobs/abc", from: old, to: new) == nil)
        #expect(ReceivedFiles.moved("/Volumes/Disk/Received/abc/x", from: old, to: new) == nil)
        #expect(ReceivedFiles.moved(old + "/Received", from: old, to: new) == nil)
    }
}
