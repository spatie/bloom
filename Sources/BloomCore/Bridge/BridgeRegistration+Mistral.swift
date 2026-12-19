import Foundation

/// Bloom's bridge in Mistral Vibe's own configuration, for the owner's own terminal.
///
/// A Bloom chat on Vibe is given its bridge on `session/new` instead, by `mistralServers`.
extension BridgeRegistration {
    /// What goes into ACP `session/new` and `session/resume` as `mcpServers`: a stdio server with
    /// `env` as an array of `{name, value}` objects, which is ACP's shape. Measured against
    /// vibe-acp 3.2.7: the entry passes Vibe's validation and the session opens with it. The list is
    /// added to the servers in the user's own `~/.vibe/config.toml`. Nil attachment means no
    /// bridge, which is every test that did not ask for one.
    public static func mistralServers(_ attachment: BridgeAttachment?) -> [JSONValue] {
        guard let attachment else { return [] }
        let environment = attachment.environment
            .sorted { $0.key < $1.key }
            .map { JSONValue.object(["name": .string($0.key), "value": .string($0.value)]) }
        return [.object([
            "name": .string(serverName),
            "command": .string(attachment.shimPath),
            "args": .array([]),
            "env": .array(environment),
        ])]
    }

    /// Read off `vibe mcp add --help` at 3.2.7: a stdio server takes `--transport stdio`,
    /// `--command`, and `--env NAME=VALUE` repeated, and is written to the user configuration
    /// (`~/.vibe/config.toml`). There is no project scope to get wrong. The shim takes no
    /// arguments, so there is no `--arg`.
    public static func ownerMistralAddCommand(_ attachment: BridgeAttachment) -> String {
        let environment = attachment.environment
            .sorted { $0.key < $1.key }
            .map { "--env \(shellQuoted("\($0.key)=\($0.value)"))" }
            .joined(separator: " ")
        return "vibe mcp add \(ownerServerName) --transport stdio --command "
            + "\(shellQuoted(attachment.shimPath)) \(environment)"
    }
}
