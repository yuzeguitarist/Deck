// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import Security

/// Verifies that a downloaded Deck.app carries a valid Apple Developer ID signature issued to
/// Deck's pinned Team ID(s) and signed with Deck's official Bundle ID (REL-01 / D01).
enum UpdateSignature {
    static let expectedBundleID = "com.yuzeguitar.Deck"
    static let allowedTeamIDs = ["9A3Z3BZGG8"]

    /// Designated requirement pinned to Apple Developer ID + Deck's bundle identifier + Deck's Team ID allowlist.
    static var requirement: String {
        let teamClauses = allowedTeamIDs
            .map { "certificate leaf[subject.OU] = \"\($0)\"" }
            .joined(separator: " or ")
        return "anchor apple generic and identifier \"\(expectedBundleID)\" "
            + "and certificate 1[field.1.2.840.113635.100.6.2.6] exists "
            + "and certificate leaf[field.1.2.840.113635.100.6.1.13] exists "
            + "and (\(teamClauses))"
    }

    /// Requirement string formatted for `codesign --verify --deep --strict -R "<codesignRequirement>"`.
    /// Note: macOS `codesign -R` requires an inline requirement prefixed with `=` (without `designated =>`).
    static var codesignRequirement: String {
        "=\(requirement)"
    }

    /// `errSecSuccess`, or why the app is not accepted.
    static func status(ofAppAt url: URL) -> OSStatus {
        var code: SecStaticCode?
        let created = SecStaticCodeCreateWithPath(url as CFURL, [], &code)
        guard created == errSecSuccess, let code else { return created == errSecSuccess ? errSecCSStaticCodeNotFound : created }

        var wanted: SecRequirement?
        let made = SecRequirementCreateWithString(requirement as CFString, [], &wanted)
        guard made == errSecSuccess, let wanted else { return made == errSecSuccess ? errSecCSReqInvalid : made }

        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate)
        return SecStaticCodeCheckValidity(code, flags, wanted)
    }

    /// Reads the signed bundle identifier (`kSecCodeInfoIdentifier`) from the code signature.
    static func signedBundleIdentifier(ofAppAt url: URL) -> String? {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code else {
            return nil
        }
        var info: CFDictionary?
        let flags = SecCSFlags(rawValue: kSecCSSigningInformation)
        guard SecCodeCopySigningInformation(code, flags, &info) == errSecSuccess,
              let dict = info as? [CFString: Any] else {
            return nil
        }
        return dict[kSecCodeInfoIdentifier] as? String
    }
}
