// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Prints a certificate of the keychain with its private key and the certificates that issued it, as a
// password-protected PKCS #12 file in Base64. macOS asks before it hands out the key.
//
//     swift scripts/release/identity.swift "<name of the certificate>" [keychain file] < password
//     swift scripts/release/identity.swift --fingerprint "<name of the certificate>" [keychain file]
//
// Apple renews the certificate every year under the same name, so an old one can still be in the keychain.
// The one that expires last is used. The second form prints its SHA-1 fingerprint, and macOS does not ask.
//
// Nothing is written to disk. scripts/release/setup.sh passes the output on to GitHub.

import CryptoKit
import Foundation
import Security

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

func check(_ status: OSStatus, _ what: String) {
    guard status != errSecSuccess else { return }
    fail("\(what): \(SecCopyErrorMessageString(status, nil) as String? ?? String(status))")
}

var arguments = CommandLine.arguments.dropFirst()
let wantsFingerprint = arguments.first == "--fingerprint"
if wantsFingerprint { arguments = arguments.dropFirst() }
let password = wantsFingerprint ? "" : readLine(strippingNewline: true) ?? ""
guard let name = arguments.first, arguments.count <= 2, wantsFingerprint || !password.isEmpty else {
    fail("usage: swift scripts/release/identity.swift [--fingerprint] \"<name of the certificate>\" [keychain file] < password")
}

var query: [CFString: Any] = [kSecClass: kSecClassIdentity, kSecMatchLimit: kSecMatchLimitAll, kSecReturnRef: true]
if let path = arguments.dropFirst().first {
    var keychain: SecKeychain?
    check(SecKeychainOpen(path, &keychain), path)
    query[kSecMatchSearchList] = [keychain!]
}
var found: CFTypeRef?
check(SecItemCopyMatching(query as CFDictionary, &found), "certificates in the keychain")

func certificate(of identity: SecIdentity) -> SecCertificate {
    var certificate: SecCertificate?
    check(SecIdentityCopyCertificate(identity, &certificate), "certificate")
    return certificate!
}

func expiry(of identity: SecIdentity) -> Date {
    SecCertificateCopyNotValidAfterDate(certificate(of: identity)) as Date? ?? .distantPast
}

let matches = (found as! [SecIdentity]).filter { SecCertificateCopySubjectSummary(certificate(of: $0)) as String? == name }
guard let identity = matches.max(by: { expiry(of: $0) < expiry(of: $1) }) else {
    fail("no certificate with a private key is named \(name)")
}
if wantsFingerprint {
    let digest = Insecure.SHA1.hash(data: SecCertificateCopyData(certificate(of: identity)) as Data)
    print(digest.map { String(format: "%02X", $0) }.joined())
    exit(0)
}

// The issuers, without the root, which every Mac has.
var trust: SecTrust?
check(SecTrustCreateWithCertificates(certificate(of: identity), SecPolicyCreateBasicX509(), &trust), "certificate chain")
_ = SecTrustEvaluateWithError(trust!, nil)
let chain = (SecTrustCopyCertificateChain(trust!) as? [SecCertificate]) ?? []
let issuers = chain.dropFirst().dropLast().map { SecCertificateCopyData($0) as Data }

// The export only takes certificates that come from a keychain, which those of the chain do not.
query[kSecClass] = kSecClassCertificate
var stored: CFTypeRef?
check(SecItemCopyMatching(query as CFDictionary, &stored), "issuers in the keychain")
let storedIssuers = issuers.compactMap { issuer in (stored as! [SecCertificate]).first { SecCertificateCopyData($0) as Data == issuer } }
guard storedIssuers.count == issuers.count else { fail("the keychain lacks a certificate that issued \(name)") }

var parameters = SecItemImportExportKeyParameters()
parameters.version = UInt32(SEC_KEY_IMPORT_EXPORT_PARAMS_VERSION)
parameters.passphrase = Unmanaged.passRetained(password as CFString)
var exported: CFData?
check(SecItemExport([identity] + storedIssuers as CFArray, .formatPKCS12, [], &parameters, &exported), "export")
print((exported! as Data).base64EncodedString())
