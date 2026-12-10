// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// The folder a Cursor chat runs in, and the configuration Deck writes there.

import Foundation

/// The folder a Cursor chat runs in: its MCP configuration names only Deck's server, its policy
/// allows that server and denies Cursor's shell, file and web tools, and its own configuration
/// folder keeps out the MCP servers and saved grants of the user's Cursor.
nonisolated enum CursorWorkspace {
    /// The folder of the Cursor chat `id`, or of a request outside any chat.
    static func folder(_ id: UUID) -> URL {
        AgentCLI.workspace.appendingPathComponent("Cursor", isDirectory: true).appendingPathComponent(id.uuidString, isDirectory: true)
    }

    /// Removes the folder of a chat that was deleted, or of a request that is over.
    static func remove(_ id: UUID) {
        try? FileManager.default.removeItem(at: folder(id))
    }

    static func prepare(_ launch: AgentLaunch) async throws -> (workspace: URL, environment: [String: String]) {
        let folder = launch.workspace
        let settings = folder.appendingPathComponent(".cursor", isDirectory: true)
        let configuration = folder.appendingPathComponent(".cursor-user", isDirectory: true)
        try FileManager.default.createDirectory(at: settings, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: configuration, withIntermediateDirectories: true)
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: settings.path)
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: configuration.path)

        var servers: [String: Any] = [:]
        if let server = launch.tools?.server {
            servers[server.name] = ["command": server.command, "args": server.arguments, "env": server.environment]
        }
        let denied = ["Shell(*)", "Read(**)", "Write(**)", "WebFetch(*)"]
        let allowed = launch.tools.map { ["Mcp(\($0.server.name):*)"] } ?? []
        try writePrivate(["mcpServers": servers], to: settings.appendingPathComponent("mcp.json"))
        try writePrivate(["permissions": ["allow": allowed, "deny": denied]], to: settings.appendingPathComponent("cli.json"))

        var environment = launch.environment
        environment["CURSOR_CONFIG_DIR"] = configuration.path
        if let server = launch.tools?.server {
            // Cursor starts a workspace's MCP server only once it is approved.
            _ = await AgentCLI.run(launch.executable, ["mcp", "enable", server.name], environment: environment, directory: folder, timeout: 30)
        }
        return (folder, environment)
    }

    /// Writes configuration files (which include the session key) with mode 0600 from creation (CLI-08).
    private static func writePrivate(_ object: [String: Any], to file: URL) throws {
        let data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        let tmp = file.appendingPathExtension("tmp.\(UUID().uuidString)")
        let fd = Darwin.open(tmp.path, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        var closed = false
        defer { if !closed { Darwin.close(fd) } }
        do {
            try data.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                var written = 0
                while written < raw.count {
                    let n = Darwin.write(fd, base.advanced(by: written), raw.count - written)
                    if n < 0 {
                        if errno == EINTR { continue }
                        throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
                    }
                    written += n
                }
            }
            Darwin.close(fd)
            closed = true
            guard Darwin.rename(tmp.path, file.path) == 0 else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        } catch {
            try? FileManager.default.removeItem(at: tmp)
            throw error
        }
    }
}
