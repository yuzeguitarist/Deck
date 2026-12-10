// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import Security

/// Whether an app may replace Deck as an update: it has to carry a Developer ID signature that still matches its
/// content. Which team signed it is not compared: a release signed by another certificate or team must still be able
/// to replace an older Deck.
enum UpdateSignature {
    /// An intermediate and a leaf certificate that Apple issues for Developer ID.
    static let requirement =
        "anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"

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
}
