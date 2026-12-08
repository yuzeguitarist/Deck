// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
@preconcurrency import Security

/// The process at the other end of a connection, known by its audit token: unlike a process id, that
/// is never given to another process.
nonisolated struct DeckClipPeer {
    private static let localPeerToken: Int32 = 0x006

    /// The deckclip in this app and what another process must satisfy to be it.
    private nonisolated(unsafe) static let bundled: (path: String, requirement: SecRequirement?)? = {
        guard let url = Bundle.main.url(forResource: "deckclip", withExtension: nil)?.resolvingSymlinksInPath() else { return nil }
        var code: SecStaticCode?
        var requirement: SecRequirement?
        if SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code {
            SecCodeCopyDesignatedRequirement(code, [], &requirement)
        }
        return (url.path, requirement)
    }()

    private let token: audit_token_t

    var pid: pid_t { pid_t(token.val.5) }

    /// nil when the process is another user's.
    init?(socket: Int32) {
        var user = uid_t()
        var group = gid_t()
        guard getpeereid(socket, &user, &group) == 0, user == getuid() else { return nil }
        var token = audit_token_t()
        var size = socklen_t(MemoryLayout<audit_token_t>.size)
        guard getsockopt(socket, SOL_LOCAL, Self.localPeerToken, &token, &size) == 0,
              size == MemoryLayout<audit_token_t>.size else { return nil }
        self.token = token
    }

    /// Whether it is the deckclip of this copy of Deck. A development build has none and accepts any.
    var isDeckclip: Bool {
        guard let bundled = Self.bundled else {
            #if DEBUG
            return true
            #else
            return false
            #endif
        }
        guard executablePath == bundled.path else { return false }
        guard let requirement = bundled.requirement else { return true }
        var token = token
        let attributes = [kSecGuestAttributeAudit: Data(bytes: &token, count: MemoryLayout<audit_token_t>.size)]
        var code: SecCode?
        guard SecCodeCopyGuestWithAttributes(nil, attributes as CFDictionary, [], &code) == errSecSuccess, let code else { return false }
        return SecCodeCheckValidity(code, [], requirement) == errSecSuccess
    }

    private var executablePath: String? {
        var token = token
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath_audittoken(&token, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        let path = buffer.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
        return URL(fileURLWithPath: path).resolvingSymlinksInPath().path
    }
}
