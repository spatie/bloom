import Foundation

/// Bloom's bridge in Mistral Vibe's own configuration, for the owner's own terminal.
///
/// A Bloom chat on Vibe needs none of this: its bridge goes on `session/new` as ACP `mcpServers`,
/// the same entry Grok is sent (`BridgeRegistration.grokServers`), because that list is ACP's and
/// not Grok's.
extension BridgeRegistration {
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
