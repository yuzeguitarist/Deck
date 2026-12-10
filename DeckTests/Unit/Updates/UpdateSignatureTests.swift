import Foundation
import Security
import Testing

/// An update is installed only with a Developer ID signature that matches its content. An accepted app cannot be made
/// here; scripts/release/package.sh signs one, and the check was run on the app of a published disk image.
@Suite("The signature of an update")
struct UpdateSignatureTests {
    @Test("An app without a signature is refused")
    func unsigned() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("deck-update-signature-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let app = folder.appendingPathComponent("Deck.app", isDirectory: true)
        let binary = app.appendingPathComponent("Contents/MacOS/Deck")
        try FileManager.default.createDirectory(at: binary.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: binary)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binary.path)
        let info: [String: Any] = ["CFBundleExecutable": "Deck", "CFBundleIdentifier": "com.yuzeguitar.Deck", "CFBundlePackageType": "APPL"]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: app.appendingPathComponent("Contents/Info.plist"))

        #expect(UpdateSignature.status(ofAppAt: app) == errSecCSUnsigned)
    }

    @Test("An app signed by someone else than a Developer ID holder is refused, Apple included")
    func notDeveloperID() {
        #expect(UpdateSignature.status(ofAppAt: URL(fileURLWithPath: "/System/Applications/Calculator.app")) == errSecCSReqFailed)
    }

    @Test("A folder that is no app is refused")
    func missing() {
        #expect(UpdateSignature.status(ofAppAt: URL(fileURLWithPath: "/nonexistent/Deck.app")) != errSecSuccess)
    }
}
