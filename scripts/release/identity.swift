// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// Prints a certificate of the keychain with its private key and the certificates that issued it, as a
// password-protected PKCS #12 file in Base64. macOS asks before it hands out the key.
//
//     swift scripts/release/identity.swift "<name of the certificate>" [keychain file] < password
//
// Nothing is written to disk. scripts/release/setup.sh passes the output on to GitHub.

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

let arguments = CommandLine.arguments.dropFirst()
guard let name = arguments.first, arguments.count <= 2, let password = readLine(strippingNewline: true), !password.isEmpty else {
    fail("usage: swift scripts/release/identity.swift \"<name of the certificate>\" [keychain file] < password")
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

let matches = (found as! [SecIdentity]).filter { SecCertificateCopySubjectSummary(certificate(of: $0)) as String? == name }
guard matches.count == 1, let identity = matches.first else {
    fail("\(matches.count) certificates with a private key are named \(name)")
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
